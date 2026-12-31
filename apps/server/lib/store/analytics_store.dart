import 'dart:convert';

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';

import '../db/scout_db.dart';
import '../patterns/journey_runner.dart';
import '../util/dates.dart';
import '../util/event_filters.dart';
import '../util/event_trend.dart';
import '../util/redaction.dart';
import '../util/rollup_reads.dart';
import '../util/session_list_filter.dart';
import '../util/user_identity.dart';
import 'screen_store.dart';
import 'scout_store.dart' show sqlKnownIssue, sqlSignalIssue;

/// Product analytics queries — funnels, retention, releases, session timelines.
class AnalyticsStore {
  AnalyticsStore(this.db,
      {this.rollupReads = true,
      this.payloadSplit = true,
      this.patternsEnabled = false});

  final ScoutDb db;
  final bool rollupReads;
  final bool payloadSplit;
  final bool patternsEnabled;
  final _frictionRollupCache = <String,
      ({
    DateTime at,
    Map<String, EndpointLatencyBaseline> baselines,
    Set<String> hubs
  })>{};

  String get _payload => sqlFullPayload(details: payloadSplit);
  String _payloadAs(String alias) =>
      sqlFullPayload(alias: alias, details: payloadSplit);

  Future<List<String>> distinctRoutes(String projectId,
      {int days = 30, TimeWindow? window}) async {
    final conn = await db.connect();
    final w = window ?? TimeWindow.lastDays(days);
    // Prefer last_route from identity rollups — jsonb_array_elements on events was multi-second.
    final rows = await conn.execute(
      Sql.named('''
        SELECT DISTINCT last_route AS route
        FROM user_stats
        WHERE project_id = @pid
          AND last_route IS NOT NULL AND last_route <> ''
          AND (@since::timestamptz IS NULL OR last_seen_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR last_seen_at < @until::timestamptz)
        ORDER BY route
        LIMIT 200
      '''),
      parameters: {'pid': projectId, ...timeParams(w)},
    );
    final routes = [
      for (final r in rows)
        if (!_unnamedRoute(r[0] as String)) r[0] as String,
    ];
    if (routes.isNotEmpty) return routes;

    final fallback = await conn.execute(
      Sql.named('''
        SELECT DISTINCT step->>'route' AS route
        FROM events, jsonb_array_elements($_payload->'screenTrail') AS step
        WHERE project_id = @pid
          AND $sqlHideSessionHeartbeat
          AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
          AND step->>'route' IS NOT NULL AND step->>'route' != ''
        ORDER BY route
        LIMIT 200
      '''),
      parameters: {
        'pid': projectId,
        ...timeParams(TimeWindow.lastDays(w.approximateDays.clamp(1, 7)))
      },
    );
    return [
      for (final r in fallback)
        if (!_unnamedRoute(r[0] as String)) r[0] as String,
    ];
  }

  bool _unnamedRoute(String raw) => isUnnamedScreenRoute(raw) || isUnnamedScreenRoute(normalizeScreenKey(raw));


  Future<Map<String, dynamic>> funnel(String projectId, List<String> steps,
      {int days = 30, TimeWindow? window}) async {
    if (steps.isEmpty) return {'steps': [], 'totalSessions': 0};

    return db.timed('5s', (conn) async {
      final w = window ?? TimeWindow.lastDays(days);
      // Prefer stored app_sessions.route_trail (migration 066); fall back to event trails.
      Result rows;
      await conn.execute('SAVEPOINT funnel_route_trail');
      try {
        rows = await conn.execute(
          Sql.named('''
            SELECT id, route_trail
            FROM app_sessions
            WHERE project_id = @pid
              AND route_trail IS NOT NULL
              AND cardinality(route_trail) > 0
              AND (@since::timestamptz IS NULL OR started_at >= @since::timestamptz)
              AND (@until::timestamptz IS NULL OR started_at < @until::timestamptz)
            ORDER BY started_at DESC
            LIMIT 50000
          '''),
          parameters: {'pid': projectId, ...timeParams(w)},
        );
        await conn.execute('RELEASE SAVEPOINT funnel_route_trail');
      } on ServerException catch (e) {
        await conn.execute('ROLLBACK TO SAVEPOINT funnel_route_trail');
        if (e.code != '42703') rethrow;
        rows = await conn.execute(
          Sql.named('''
            SELECT session_id, payload->'screenTrail' AS trail
            FROM (
              SELECT DISTINCT ON (session_id) session_id, $_payload AS payload
              FROM events
              WHERE project_id = @pid
                AND $sqlHideSessionHeartbeat
                AND session_id IS NOT NULL
                AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
                AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
                AND jsonb_typeof($_payload->'screenTrail') = 'array'
                AND jsonb_array_length($_payload->'screenTrail') > 0
              ORDER BY session_id, jsonb_array_length($_payload->'screenTrail') DESC, occurred_at DESC
              LIMIT 50000
            ) t
          '''),
          parameters: {'pid': projectId, ...timeParams(w)},
        );
      }

      final trails = <List<String>>[];
      for (final r in rows) {
        final raw = r[1];
        if (raw is List) {
          final routes = [for (final e in raw) e.toString()]
              .where((s) => s.isNotEmpty)
              .toList();
          if (routes.isNotEmpty) trails.add(routes);
        } else {
          final routes = _routesFromTrail(_jsonField(raw));
          if (routes.isNotEmpty) trails.add(routes);
        }
      }

      final total = trails.length;
      final stepCounts = List.generate(steps.length, (i) => 0);
      for (final routes in trails) {
        for (var i = 0; i < steps.length; i++) {
          if (_reachedStep(routes, steps, i)) stepCounts[i]++;
        }
      }

      final base = stepCounts.isEmpty ? 0 : stepCounts.first;
      return {
        'days': w.approximateDays,
        'totalSessions': total,
        'steps': [
          for (var i = 0; i < steps.length; i++)
            {
              'route': steps[i],
              'sessions': stepCounts[i],
              'conversionPct': base == 0 ? 0.0 : (stepCounts[i] / base * 100),
              'dropOffPct': i == 0 || stepCounts[i - 1] == 0
                  ? 0.0
                  : ((stepCounts[i - 1] - stepCounts[i]) /
                      stepCounts[i - 1] *
                      100),
            },
        ],
      };
    });
  }

  Future<Map<String, dynamic>> retention(String projectId,
      {int weeks = 8}) async {
    if (weeks > 12) {
      throw const FormatException(
          'period too large for retention — pick ≤ 12 weeks');
    }
    return db.timed('5s', (conn) async {
      final since = utcTimestampDaysAgo(weeks * 7);
      final sinceDate = DateTime.tryParse(since)?.toUtc() ??
          DateTime.now().toUtc().subtract(Duration(days: weeks * 7));
      final rows = await conn.execute(
        Sql.named('''
          WITH cohorts AS (
            SELECT user_id, date_trunc('week', first_seen_at AT TIME ZONE 'utc')::date AS cohort_week
            FROM user_first_seen
            WHERE project_id = @pid
              AND first_seen_at >= @since::timestamptz
          ),
          activity AS (
            SELECT user_id, date_trunc('week', date::timestamptz AT TIME ZONE 'utc')::date AS active_week
            FROM user_daily_stats
            WHERE project_id = @pid
              AND date >= @sinceDate::date
            GROUP BY user_id, active_week
          )
          SELECT
            c.cohort_week,
            ((a.active_week - c.cohort_week) / 7)::int AS period,
            COUNT(DISTINCT c.user_id)::int AS users
          FROM cohorts c
          JOIN activity a ON a.user_id = c.user_id AND a.active_week >= c.cohort_week
          GROUP BY c.cohort_week, period
          ORDER BY c.cohort_week, period
        '''),
        parameters: {'pid': projectId, 'since': since, 'sinceDate': sinceDate},
      );

      final cohortSizes = <String, int>{};
      final cells = <Map<String, dynamic>>[];
      for (final r in rows) {
        final week = (r[0] as DateTime).toIso8601String().substring(0, 10);
        final period = r[1] as int;
        final users = r[2] as int;
        if (period == 0) cohortSizes[week] = users;
        cells.add({'cohortWeek': week, 'period': period, 'users': users});
      }

      for (final c in cells) {
        final size = cohortSizes[c['cohortWeek'] as String] ?? 0;
        c['retentionPct'] = size == 0 ? 0.0 : (c['users'] as int) / size * 100;
      }

      return {
        'weeks': weeks,
        'cohorts': cohortSizes.entries
            .map((e) => {'cohortWeek': e.key, 'size': e.value})
            .toList()
          ..sort((a, b) =>
              (a['cohortWeek'] as String).compareTo(b['cohortWeek'] as String)),
        'cells': cells,
      };
    });
  }

  Future<List<Map<String, dynamic>>> releaseComparison(String projectId,
      {int days = 30, TimeWindow? window}) async {
    final conn = await db.connect();
    final w = window ?? TimeWindow.lastDays(days);
    final tp = timeParams(w);
    // Prefer releases + daily identity tables over full events GROUP BY.
    final rows = await conn.execute(
      Sql.named('''
        SELECT
          r.release,
          COALESCE(r.event_count, 0)::int AS events,
          COALESCE(r.crash_count, 0)::int AS crashes,
          COALESCE((
            SELECT COUNT(*)::int FROM user_stats u
            WHERE u.project_id = r.project_id AND u.release = r.release
              AND (@since::timestamptz IS NULL OR u.last_seen_at >= @since::timestamptz)
              AND (@until::timestamptz IS NULL OR u.last_seen_at < @until::timestamptz)
          ), 0)::int AS users,
          0::int AS sessions,
          0::int AS avg_session_ms
        FROM releases r
        WHERE r.project_id = @pid
          AND (@since::timestamptz IS NULL OR r.last_seen_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR r.last_seen_at < @until::timestamptz)
        ORDER BY events DESC
        LIMIT 20
      '''),
      parameters: {'pid': projectId, ...tp},
    );
    if (rows.isNotEmpty) {
      return rows.map((r) {
        final events = r[1] as int;
        final crashes = r[2] as int;
        return {
          'release': r[0],
          'events': events,
          'crashes': crashes,
          'errors':
              crashes, // releases table doesn't split errors; UI mainly uses crashes
          'users': r[3],
          'sessions': r[4],
          'avgSessionMs': r[5],
          'crashRatePct': events == 0 ? 0.0 : crashes / events * 100,
        };
      }).toList();
    }

    final legacy = await conn.execute(
      Sql.named('''
        SELECT
          e.release,
          COUNT(*)::int AS events,
          COUNT(*) FILTER (WHERE e.type = 'crash')::int AS crashes,
          COUNT(*) FILTER (WHERE ${sqlIsErrorEvent(alias: 'e')})::int AS errors,
          COUNT(DISTINCT e.user_id) FILTER (WHERE ${identifiedUserSql(alias: 'e')})::int AS users,
          0::int AS sessions,
          0::int AS avg_session_ms
        FROM events e
        WHERE e.project_id = @pid
          AND $sqlHideSessionHeartbeat
          AND e.release IS NOT NULL
          AND (@since::timestamptz IS NULL OR e.occurred_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR e.occurred_at < @until::timestamptz)
        GROUP BY e.release
        ORDER BY events DESC
        LIMIT 20
      '''),
      parameters: {'pid': projectId, ...tp},
    );
    return legacy.map((r) {
      final events = r[1] as int;
      final crashes = r[2] as int;
      return {
        'release': r[0],
        'events': events,
        'crashes': crashes,
        'errors': r[3],
        'users': r[4],
        'sessions': r[5],
        'avgSessionMs': r[6],
        'crashRatePct': events == 0 ? 0.0 : crashes / events * 100,
      };
    }).toList();
  }

  Future<List<Map<String, dynamic>>> listSessions(
    String projectId, {
    int days = 7,
    int limit = 50,
    TimeWindow? window,
    String? cursor,
    String? userId,
  }) async {
    final conn = await db.connect();
    final w = window ?? TimeWindow.lastDays(days);
    final cur = parseEventCursor(cursor);
    final uid = userId?.trim();
    final hasUser = uid != null && uid.isNotEmpty;
    final rows = await conn.execute(
      Sql.named('''
        SELECT s.id, s.user_id, s.started_at, s.ended_at, s.duration_ms, s.last_seen_at
        FROM app_sessions s
        WHERE s.project_id = @pid
          AND (@since::timestamptz IS NULL OR s.started_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR s.started_at < @until::timestamptz)
          AND (@ct::timestamptz IS NULL OR (COALESCE(s.last_seen_at, s.started_at), s.id) < (@ct::timestamptz, @cid::text))
          AND (
            @uid::text IS NULL
            OR s.user_id = @uid::text
            OR s.user_id IN (
              SELECT DISTINCT install_id FROM events
              WHERE project_id = @pid AND user_id = @uid::text
                AND install_id IS NOT NULL AND user_id <> install_id
            )
          )
        ORDER BY COALESCE(s.last_seen_at, s.started_at) DESC, s.id DESC
        LIMIT @lim
      '''),
      parameters: {
        'pid': projectId,
        'lim': limit.clamp(1, 201),
        'ct': cur?.at,
        'cid': cur?.id,
        'uid': hasUser ? uid : null,
        ...timeParams(w),
      },
    );
    return rows
        .map((r) => {
              'id': r[0],
              'userId': r[1],
              'startedAt': (r[2] as DateTime).toUtc().toIso8601String(),
              'endedAt': r[3] == null
                  ? null
                  : (r[3] as DateTime).toUtc().toIso8601String(),
              'durationMs': r[4],
              'lastSeenAt': r[5] == null
                  ? null
                  : (r[5] as DateTime).toUtc().toIso8601String(),
              'isActive': r[3] == null,
              'isGuest': isGuestAppUser(userId: r[1]?.toString()),
            })
        .toList();
  }

  /// Sessions list with optional screen/endpoint/session filters.
  /// Filtered scans use [app_sessions_project_started] and at most two
  /// candidate batches of [kSessionCandidateBatch] (documented at 100;
  /// events are capped at 101 per session in one unnest/LATERAL read).
  Future<Map<String, dynamic>> listSessionsPage(
    String projectId, {
    TimeWindow? window,
    int limit = 50,
    String? cursor,
    String? userId,
    SessionListFilter filter = const SessionListFilter(),
  }) async {
    return db.timed('3s', (conn) async {
      final filtered = filter.active;
      if (filtered &&
          cursor != null &&
          cursor.isNotEmpty &&
          !cursor.startsWith(kSessionFilterCursorPrefix)) {
        throw const FormatException('Invalid session cursor');
      }
      if (!filtered &&
          cursor != null &&
          cursor.startsWith(kSessionFilterCursorPrefix)) {
        throw const FormatException('Invalid session cursor');
      }
      final w = filtered
          ? boundSessionFilterWindow(window ?? TimeWindow.lastDays(7))
          : (window ?? TimeWindow.lastDays(7));
      final pageSize = filtered ? limit.clamp(1, 50) : limit.clamp(1, 200);
      final uid = userId?.trim();
      final hasUser = uid != null && uid.isNotEmpty;

      final settingsRows = await conn.execute(
        Sql.named('SELECT settings FROM projects WHERE id = @id'),
        parameters: {'id': projectId},
      );
      final rawSettings = settingsRows.firstOrNull?[0];
      final settings = rawSettings is Map
          ? Map<String, dynamic>.from(rawSettings)
          : <String, dynamic>{};
      final extraKeys = extraKeysFromSettings(settings);
      final sdk = ProjectRemoteConfig.fromSettings(settings).sdk.resolved();
      final sdkJson = sdk.toJson();
      final friction = settings['friction'] is Map
          ? Map<String, dynamic>.from(settings['friction'] as Map)
          : const <String, dynamic>{};
      final timelineConfig = SessionTimelineConfig.fromJson({
        'expectedNetworkResponses': sdkJson['expectedNetworkResponses'] ?? [],
        'networkFaultByStatusCode': sdkJson['networkFaultByStatusCode'] ?? {},
        'networkIgnoreStatusCodes': sdkJson['networkIgnoreStatusCodes'] ?? [],
        'networkSlowThresholdMs': sdk.networkSlowThresholdMs ?? 3000,
        'ignoredEndpoints': friction['ignoredEndpoints'],
      });
      final labels = filter.screen == null
          ? const <Map<String, dynamic>>[]
          : await ScreenStore(db).labels(projectId);
      final screenKeys = filter.screen == null
          ? <String>{}
          : screenKeysForQuery(filter.screen!, labels);

      Map<String, dynamic> rowOf(ResultRow r) => {
            'id': r[0],
            'userId': r[1],
            'startedAt': (r[2] as DateTime).toUtc(),
            'endedAt': r[3] == null ? null : (r[3] as DateTime).toUtc(),
            'durationMs': r[4],
            'lastSeenAt': r[5] == null ? null : (r[5] as DateTime).toUtc(),
            'routeTrail': r[6] is List
                ? [for (final t in r[6] as List) t.toString()]
                : const <String>[],
          };

      Future<List<Map<String, dynamic>>> candidates({
        required int lim,
        DateTime? afterAt,
        String? afterId,
        required bool byStarted,
      }) async {
        final sid = filter.session;
        final rows = await conn.execute(
          Sql.named('''
            SELECT s.id, s.user_id, s.started_at, s.ended_at, s.duration_ms,
                   s.last_seen_at, s.route_trail
            FROM app_sessions s
            WHERE s.project_id = @pid
              AND (@since::timestamptz IS NULL OR s.started_at >= @since::timestamptz)
              AND (@until::timestamptz IS NULL OR s.started_at < @until::timestamptz)
              AND (
                @ct::timestamptz IS NULL
                OR (
                  CASE WHEN @byStarted THEN s.started_at
                       ELSE COALESCE(s.last_seen_at, s.started_at) END,
                  s.id
                ) < (@ct::timestamptz, @cid::text)
              )
              AND (
                @sid::text IS NULL
                OR s.id = @sid::text
                OR s.id LIKE @like ESCAPE '\\'
              )
              AND (
                @uid::text IS NULL
                OR s.user_id = @uid::text
                OR s.user_id IN (
                  SELECT DISTINCT install_id FROM events
                  WHERE project_id = @pid AND user_id = @uid::text
                    AND install_id IS NOT NULL AND user_id <> install_id
                )
              )
            ORDER BY
              CASE WHEN @byStarted THEN s.started_at
                   ELSE COALESCE(s.last_seen_at, s.started_at) END DESC,
              s.id DESC
            LIMIT @lim
          '''),
          parameters: {
            'pid': projectId,
            'lim': lim,
            'ct': afterAt,
            'cid': afterId,
            'byStarted': byStarted,
            'sid': sid,
            'like': sid == null ? null : '${escapeLike(sid)}%',
            'uid': hasUser ? uid : null,
            ...timeParams(w),
          },
        );
        return [for (final r in rows) rowOf(r)];
      }

      Future<({Map<String, List<SessionScanEvent>> byId, bool scanLimited})>
          loadEvents(List<String> ids) async {
        if (ids.isEmpty) {
          return (byId: <String, List<SessionScanEvent>>{}, scanLimited: false);
        }
        final rows = await conn.execute(
          Sql.named('''
            SELECT c.sid, e.type, e.occurred_at, e.route, e.status_code,
                   e.content_type, e.level,
                   e.payload->'network'->>'method' AS method,
                   e.payload->'screen'->>'currentRoute' AS screen,
                   e.is_error,
                   e.failure_kind,
                   e.payload->'network'->>'error' AS network_error
            FROM unnest(@ids::text[]) AS c(sid)
            CROSS JOIN LATERAL (
              SELECT type, occurred_at, route, status_code, content_type, level,
                     payload, is_error, failure_kind
              FROM events
              WHERE project_id = @pid AND session_id = c.sid
              ORDER BY occurred_at DESC
              LIMIT 101
            ) e
          '''),
          parameters: {'pid': projectId, 'ids': ids},
        );
        final byId = <String, List<SessionScanEvent>>{};
        final counts = <String, int>{};
        for (final r in rows) {
          final sid = r[0] as String;
          counts[sid] = (counts[sid] ?? 0) + 1;
          if ((counts[sid] ?? 0) > kSessionEventsCap) continue;
          (byId[sid] ??= []).add(SessionScanEvent(
            type: '${r[1]}',
            at: (r[2] as DateTime).toUtc(),
            route: r[3]?.toString(),
            statusCode:
                r[4] is int ? r[4] as int : int.tryParse('${r[4] ?? ''}'),
            contentType: r[5]?.toString(),
            level: r[6]?.toString(),
            method: r[7]?.toString(),
            screen: r[8]?.toString(),
            isError: r[9] == true,
            failureKind: r[10]?.toString(),
            error: r[11]?.toString(),
          ));
        }
        return (
          byId: byId,
          scanLimited: counts.values.any((n) => n > kSessionEventsCap),
        );
      }

      Map<String, dynamic> present(
        Map<String, dynamic> s,
        List<SessionScanEvent> events,
      ) {
        final started = s['startedAt'] as DateTime;
        final ended = s['endedAt'] as DateTime?;
        final seen = s['lastSeenAt'] as DateTime?;
        DateTime? latest;
        for (final e in events) {
          if (latest == null || e.at.isAfter(latest)) latest = e.at;
        }
        final stored = s['durationMs'] is num
            ? (s['durationMs'] as num).toInt()
            : int.tryParse('${s['durationMs'] ?? ''}');
        final duration = sessionDisplayDurationMs(
          startedAt: started,
          endedAt: ended,
          lastSeenAt: seen,
          latestEventAt: latest,
          storedMs: stored,
        );
        return {
          'id': s['id'],
          'userId': s['userId'],
          'startedAt': started.toIso8601String(),
          'endedAt': ended?.toIso8601String(),
          'durationMs': duration,
          'lastSeenAt': seen?.toIso8601String(),
          'isActive': ended == null,
          'isGuest': isGuestAppUser(userId: s['userId']?.toString()),
          if (sessionMainAction(
            events: events,
            config: timelineConfig,
            extraKeys: extraKeys,
            sessionStartedAt: started,
            endpoint: filter.endpoint,
            method: filter.method,
          )
              case final action?)
            'mainAction': action,
        };
      }

      bool matches(Map<String, dynamic> s, List<SessionScanEvent> events) {
        if (filter.screen != null) {
          final screens = <String?>[
            for (final e in events) ...[
              e.screen,
              if (e.type != 'network') e.route,
            ],
          ];
          if (!sessionMatchesScreen(
            query: filter.screen!,
            keys: screenKeys,
            screens: screens,
            trail: s['routeTrail'] as List<String>,
          )) {
            return false;
          }
        }
        if (filter.endpoint != null &&
            !events.any((e) => eventMatchesEndpoint(
                  fragment: filter.endpoint!,
                  method: filter.method,
                  type: e.type,
                  route: e.route,
                  eventMethod: e.method,
                ))) {
          return false;
        }
        return true;
      }

      bool hidden(Map<String, dynamic> row, List<SessionScanEvent> events) {
        if (!filter.hideEmpty) return false;
        final fail = events
            .any((e) => e.isError || e.type == 'error' || e.type == 'crash');
        return hideEmptySession(
          open: row['isActive'] == true,
          durationMs: row['durationMs'] as int? ?? 0,
          hasFailure: fail,
        );
      }

      if (!filtered) {
        final cur = parseEventCursor(cursor);
        final rows = await candidates(
          lim: pageSize + 1,
          afterAt: cur?.at,
          afterId: cur?.id,
          byStarted: false,
        );
        final hasMore = rows.length > pageSize;
        final page = hasMore ? rows.sublist(0, pageSize) : rows;
        final loaded =
            await loadEvents([for (final s in page) s['id'] as String]);
        final sessions = [
          for (final s in page) present(s, loaded.byId[s['id']] ?? const []),
        ];
        return {
          'sessions': sessions,
          'hasMore': hasMore,
          if (hasMore && page.isNotEmpty)
            'nextCursor': encodeEventCursor(
              (page.last['lastSeenAt'] as DateTime?) ??
                  page.last['startedAt'] as DateTime,
              page.last['id'] as String,
            ),
          'scanLimited': loaded.scanLimited,
        };
      }

      final cur = parseFilteredSessionCursor(cursor);
      var afterAt = cur?.at;
      var afterId = cur?.id;
      final matched = <Map<String, dynamic>>[];
      var scanLimited = false;
      Map<String, dynamic>? lastExamined;
      var moreCandidates = false;

      for (var batch = 0; batch < 2 && matched.length < pageSize; batch++) {
        final rows = await candidates(
          lim: kSessionCandidateBatch,
          afterAt: afterAt,
          afterId: afterId,
          byStarted: true,
        );
        if (rows.isEmpty) {
          moreCandidates = false;
          break;
        }
        final loaded =
            await loadEvents([for (final s in rows) s['id'] as String]);
        scanLimited = scanLimited || loaded.scanLimited;
        var i = 0;
        for (; i < rows.length; i++) {
          final s = rows[i];
          lastExamined = s;
          final events = loaded.byId[s['id']] ?? const <SessionScanEvent>[];
          if (!matches(s, events)) continue;
          final row = present(s, events);
          if (hidden(row, events)) continue;
          matched.add(row);
          if (matched.length >= pageSize) {
            i++;
            break;
          }
        }
        moreCandidates =
            i < rows.length || rows.length == kSessionCandidateBatch;
        if (matched.length >= pageSize) break;
        if (rows.length < kSessionCandidateBatch) {
          moreCandidates = false;
          break;
        }
        afterAt = rows.last['startedAt'] as DateTime;
        afterId = rows.last['id'] as String;
      }

      return {
        'sessions': matched,
        'hasMore': moreCandidates,
        if (moreCandidates && lastExamined != null)
          'nextCursor': encodeFilteredSessionCursor(
            lastExamined['startedAt'] as DateTime,
            lastExamined['id'] as String,
          ),
        'scanLimited': scanLimited,
      };
    });
  }

  Future<Map<String, dynamic>?> sessionTimeline(
      String projectId, String sessionId) async {
    final conn = await db.connect();
    final session = await conn.execute(
      Sql.named('''
        SELECT id, user_id, started_at, ended_at, duration_ms, last_seen_at
        FROM app_sessions WHERE project_id = @pid AND id = @sid
      '''),
      parameters: {'pid': projectId, 'sid': sessionId},
    );
    if (session.isEmpty) return null;
    final s = session.first;

    final rows = await conn.execute(
      Sql.named('''
        SELECT e.p->'breadcrumbs' AS crumbs, e.p->'screenTrail' AS trail, e.occurred_at
        FROM (SELECT @sid::text AS sid) s
        CROSS JOIN LATERAL ($_frictionSessionEvents) e
        ORDER BY $_trailLength DESC, e.occurred_at DESC
        LIMIT 1
      '''),
      parameters: {'pid': projectId, 'sid': sessionId},
    );

    List<Map<String, dynamic>> timeline = [];
    if (rows.isNotEmpty) {
      timeline =
          _mergeTrail(_jsonField(rows.first[0]), _jsonField(rows.first[1]));
    }

    final endedAt =
        s[3] != null ? (s[3] as DateTime).toUtc().toIso8601String() : null;
    final events = await _sessionFrictionEvents(conn, projectId, sessionId);
    final frictionTrail = rows.isNotEmpty
        ? _frictionTrail(_jsonField(rows.first[0]), _jsonField(rows.first[1]))
        : timeline;
    final ctx = await _loadFrictionContext(conn, projectId);
    final friction = detectFrictionSignals(
      sessionId: sessionId,
      trail: frictionTrail,
      events: events,
      endedAt: endedAt,
      slowThresholdMs: ctx.slowThresholdMs,
      expectedNetworkRules: ctx.expectedNetworkRules,
      networkFaultOverrides: ctx.networkFaultOverrides,
      latencyBaselines: ctx.latencyBaselines,
      hubScreens: ctx.hubScreens,
      ignoredEndpoints: ctx.ignoredEndpoints,
    );

    return {
      'id': s[0],
      'userId': s[1],
      'startedAt': (s[2] as DateTime).toUtc().toIso8601String(),
      'endedAt': endedAt,
      'durationMs': s[4],
      'lastSeenAt':
          s[5] != null ? (s[5] as DateTime).toUtc().toIso8601String() : null,
      'isActive': s[3] == null,
      'timeline': timeline,
      'friction': [for (final signal in friction) signal.toJson()],
    };
  }

  Future<Map<String, dynamic>> frictionSummary(String projectId,
      {int days = 7, TimeWindow? window}) async {
    return db.timed('8s', (conn) => _frictionSummary(conn, projectId, days: days, window: window));
  }

  Future<Map<String, dynamic>> _frictionSummary(
    Session conn,
    String projectId, {
    int days = 7,
    TimeWindow? window,
  }) async {
    final w = window ?? TimeWindow.lastDays(days);
    final ctx = await _loadFrictionContext(conn, projectId);
    final sessionRows = await conn.execute(
      Sql.named('''
        SELECT s.id, s.ended_at, s.friction_kinds, s.friction_signals,
               s.friction_stale OR EXISTS (
                 SELECT 1 FROM session_dirty d WHERE d.project_id = s.project_id AND d.session_id = s.id
               ),
               s.friction_threshold_ms,
               s.friction_detector_version,
               s.started_at,
               s.duration_ms
        FROM app_sessions s
        WHERE s.project_id = @pid
          AND (@since::timestamptz IS NULL OR s.started_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR s.started_at < @until::timestamptz)
      '''),
      parameters: {'pid': projectId, ...timeParams(w)},
    );
    if (sessionRows.isEmpty) {
      return {
        'totalSessions': 0,
        'frictionSessions': 0,
        'frictionRate': 0,
        'byKind': <String, int>{},
        'sessions': <Map<String, dynamic>>[],
        'groups': <Map<String, dynamic>>[],
        'pendingRecompute': 0,
      };
    }

    final stored = {
      for (final r in sessionRows)
        r[0] as String: (
          endedAt: r[1] == null
              ? null
              : (r[1] as DateTime).toUtc().toIso8601String(),
          kinds: _stringList(r[2]),
          signals: _signalMaps(r[3]),
          stale: r[4] == true ||
              r[5] != ctx.slowThresholdMs ||
              r[6] != kFrictionDetectorVersion,
          startedAt: (r[7] as DateTime).toUtc().toIso8601String(),
          durationMs: r[8],
          isActive: r[1] == null,
        ),
    };
    final pendingRecompute = stored.values.where((s) => s.stale).length;

    final sessions = <Map<String, dynamic>>[];
    final byKind = <String, int>{};
    for (final id in stored.keys) {
      final kinds = stored[id]!.kinds;
      final signals = stored[id]!.signals;
      if (kinds.isEmpty) continue;
      for (final kind in kinds) {
        byKind[kind] = (byKind[kind] ?? 0) + 1;
      }
      sessions.add({
        'id': id,
        'kinds': kinds,
        'signals': signals,
        'startedAt': stored[id]!.startedAt,
        'durationMs': stored[id]!.durationMs,
        'isActive': stored[id]!.isActive,
      });
    }

    sessions.sort((a, b) => '${b['startedAt']}'.compareTo('${a['startedAt']}'));
    return {
      'totalSessions': stored.length,
      'frictionSessions': sessions.length,
      'frictionRate': stored.isEmpty ? 0 : sessions.length / stored.length,
      'byKind': byKind,
      'sessions': sessions.take(200).toList(),
      'groups': frictionGroupSummaries(sessions, totalSessions: stored.length),
      'pendingRecompute': pendingRecompute,
    };
  }

  /// Newest stale sessions first. Returns how many rows were written.
  Future<int> backfillSessionFriction({int limit = 80}) async {
    if (!(await db.ensureSchema()).frictionReady) return 0;
    return db.timed('15s', (conn) => _backfillSessionFriction(conn, limit: limit));
  }

  Future<int> _backfillSessionFriction(Session conn, {int limit = 80}) async {
    final rows = await conn.execute(
      Sql.named('''
        SELECT project_id, id, ended_at FROM (
          SELECT project_id, id, ended_at, started_at
          FROM app_sessions
          WHERE friction_stale OR friction_detector_version <> $kFrictionDetectorVersion
          UNION
          SELECT s.project_id, s.id, s.ended_at, s.started_at
          FROM session_dirty d
          JOIN app_sessions s ON s.project_id = d.project_id AND s.id = d.session_id
        ) q
        ORDER BY started_at DESC
        LIMIT @lim
      '''),
      parameters: {'lim': limit.clamp(1, 200)},
    );
    if (rows.isEmpty) return 0;

    final byProject = <String, List<({String id, String? endedAt})>>{};
    for (final r in rows) {
      byProject.putIfAbsent(r[0] as String, () => []).add((
        id: r[1] as String,
        endedAt:
            r[2] == null ? null : (r[2] as DateTime).toUtc().toIso8601String(),
      ));
    }
    var written = 0;
    for (final entry in byProject.entries) {
      final ctx = await _loadFrictionContext(conn, entry.key);
      final ids = [for (final s in entry.value) s.id];
      final ended = {for (final s in entry.value) s.id: s.endedAt};
      final computed =
          await _recomputeSessionFriction(conn, entry.key, ids, ctx, ended);
      written += computed.length;
    }
    return written;
  }

  Future<
          Map<String,
              ({List<String> kinds, List<Map<String, dynamic>> signals})>>
      _recomputeSessionFriction(
    Session conn,
    String projectId,
    List<String> ids,
    _FrictionDetectCtx ctx,
    Map<String, String?> endedById,
  ) async {
    final slowThresholdMs = ctx.slowThresholdMs;
    if (ids.isEmpty) return const {};
    final revRows = await conn.execute(
      Sql.named(
          'SELECT id, friction_rev FROM app_sessions WHERE project_id = @pid AND id = ANY(@ids)'),
      parameters: {'pid': projectId, 'ids': ids},
    );
    final revById = {for (final r in revRows) r[0] as String: r[1] as int};

    final trailRows = await conn.execute(
      Sql.named('''
        SELECT DISTINCT ON (s.sid) s.sid, e.p->'breadcrumbs' AS crumbs, e.p->'screenTrail' AS trail
        FROM unnest(@ids::text[]) AS s(sid)
        CROSS JOIN LATERAL ($_frictionSessionEvents) e
        ORDER BY s.sid, $_trailLength DESC, e.occurred_at DESC
      '''),
      parameters: {'pid': projectId, 'ids': ids},
    );
    final trailById = {
      for (final r in trailRows)
        r[0] as String: _frictionTrail(_jsonField(r[1]), _jsonField(r[2])),
    };

    final eventRows = await conn.execute(
      Sql.named('''
        SELECT s.sid, e.type, e.occurred_at, ${sqlDetectorPayload('e.p')}, e.content_type
        FROM unnest(@ids::text[]) AS s(sid)
        CROSS JOIN LATERAL ($_frictionSessionEvents) e
        ORDER BY s.sid, e.occurred_at ASC
      '''),
      parameters: {'pid': projectId, 'ids': ids},
    );
    final eventsById = <String, List<Map<String, dynamic>>>{};
    for (final r in eventRows) {
      final sid = r[0] as String;
      eventsById.putIfAbsent(sid, () => []).add({
        'type': r[1],
        'occurredAt': (r[2] as DateTime).toUtc().toIso8601String(),
        'payload': _jsonField(r[3]) is Map
            ? Map<String, dynamic>.from(_jsonField(r[3]) as Map)
            : <String, dynamic>{},
        if (r[4] != null) 'contentType': r[4],
      });
    }

    final out =
        <String, ({List<String> kinds, List<Map<String, dynamic>> signals})>{};
    for (final id in ids) {
      final detected = detectFrictionSignals(
        sessionId: id,
        trail: trailById[id] ?? const [],
        events: eventsById[id] ?? const [],
        endedAt: endedById[id],
        slowThresholdMs: slowThresholdMs,
        expectedNetworkRules: ctx.expectedNetworkRules,
        networkFaultOverrides: ctx.networkFaultOverrides,
        latencyBaselines: ctx.latencyBaselines,
        hubScreens: ctx.hubScreens,
        ignoredEndpoints: ctx.ignoredEndpoints,
      );
      final kinds = {for (final s in detected) s.kind}.toList()..sort();
      final signals = [for (final s in detected) s.toJson()];
      out[id] = (kinds: kinds, signals: signals);
      final rev = revById[id];
      if (rev == null) continue;
      await conn.execute(
        Sql.named('''
          UPDATE app_sessions SET
            friction_kinds = @kinds::text[],
            friction_signals = @signals::jsonb,
            friction_threshold_ms = @thr,
            friction_detector_version = @ver,
            friction_stale = false
          WHERE project_id = @pid AND id = @id AND friction_rev = @rev
        '''),
        parameters: {
          'pid': projectId,
          'id': id,
          'rev': rev,
          'kinds': kinds,
          'signals': jsonEncode(signals),
          'thr': slowThresholdMs,
          'ver': kFrictionDetectorVersion,
        },
      );
      await conn.execute(
        Sql.named(
            'DELETE FROM session_dirty WHERE project_id = @pid AND session_id = @id'),
        parameters: {'pid': projectId, 'id': id},
      );
    }
    return out;
  }

  Future<int> backfillJourneyHits({int limit = 40}) async {
    if (!patternsEnabled || !(await db.ensureSchema()).patternsReady) return 0;
    return db.timed('8s', (conn) async {
      final rows = await conn.execute(
        Sql.named('''
          SELECT s.project_id, s.id, s.ended_at
          FROM app_sessions s
          WHERE s.started_at >= now() - interval '6 hours'
          ORDER BY s.started_at DESC
          LIMIT @lim
        '''),
        parameters: {'lim': limit.clamp(1, 80)},
      );
      if (rows.isEmpty) return 0;
      final byProject = <String, List<({String id, String? endedAt})>>{};
      for (final r in rows) {
        byProject.putIfAbsent(r[0] as String, () => []).add((
          id: r[1] as String,
          endedAt: r[2] == null ? null : (r[2] as DateTime).toUtc().toIso8601String(),
        ));
      }
      var n = 0;
      for (final entry in byProject.entries) {
        final ids = [for (final s in entry.value) s.id];
        final ended = {for (final s in entry.value) s.id: s.endedAt};
        final eventRows = await conn.execute(
          Sql.named('''
            SELECT s.sid, e.type, e.occurred_at, ${sqlDetectorPayload('e.p')}, e.content_type, e.route
            FROM unnest(@ids::text[]) AS s(sid)
            CROSS JOIN LATERAL ($_frictionSessionEvents) e
            ORDER BY s.sid, e.occurred_at ASC
          '''),
          parameters: {'pid': entry.key, 'ids': ids},
        );
        final eventsById = <String, List<Map<String, dynamic>>>{};
        for (final r in eventRows) {
          final sid = r[0] as String;
          eventsById.putIfAbsent(sid, () => []).add({
            'type': r[1],
            'occurredAt': (r[2] as DateTime).toUtc().toIso8601String(),
            'payload': _jsonField(r[3]) is Map
                ? Map<String, dynamic>.from(_jsonField(r[3]) as Map)
                : <String, dynamic>{},
            if (r[4] != null) 'contentType': r[4],
            if (r[5] != null) 'route': r[5],
          });
        }
        await JourneyRunner(db).runBatch(
          projectId: entry.key,
          eventsById: eventsById,
          endedById: ended,
          slowThresholdMs: 3000,
        );
        n += ids.length;
      }
      return n;
    });
  }

  List<String> _stringList(dynamic value) {
    if (value is List) return [for (final v in value) v.toString()];
    return const [];
  }

  List<Map<String, dynamic>> _signalMaps(dynamic value) {
    final raw = _jsonField(value);
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is Map) Map<String, dynamic>.from(item),
    ];
  }

  /// Latest events of session `s.sid`, capped so one long session cannot
  /// exhaust memory.
  String get _frictionSessionEvents => '''
    SELECT type, occurred_at, content_type, route, $_payload AS p
    FROM events
    WHERE project_id = @pid AND session_id = s.sid AND $sqlHideSessionHeartbeat
    ORDER BY occurred_at DESC
    LIMIT 1000
  ''';

  static const _trailLength = '''GREATEST(
    CASE WHEN jsonb_typeof(e.p->'breadcrumbs') = 'array' THEN jsonb_array_length(e.p->'breadcrumbs') ELSE 0 END,
    CASE WHEN jsonb_typeof(e.p->'screenTrail') = 'array' THEN jsonb_array_length(e.p->'screenTrail') ELSE 0 END
  )''';

  Future<List<Map<String, dynamic>>> _sessionFrictionEvents(
      Session conn, String projectId, String sessionId) async {
    final rows = await conn.execute(
      Sql.named('''
        SELECT e.type, e.occurred_at, ${sqlDetectorPayload('e.p')}, e.content_type
        FROM (SELECT @sid::text AS sid) s
        CROSS JOIN LATERAL ($_frictionSessionEvents) e
        ORDER BY e.occurred_at ASC
      '''),
      parameters: {'pid': projectId, 'sid': sessionId},
    );
    return [
      for (final r in rows)
        {
          'type': r[0],
          'occurredAt': (r[1] as DateTime).toUtc().toIso8601String(),
          'payload': _jsonField(r[2]) is Map
              ? Map<String, dynamic>.from(_jsonField(r[2]) as Map)
              : <String, dynamic>{},
          if (r[3] != null) 'contentType': r[3],
        },
    ];
  }

  Future<_FrictionDetectCtx> _loadFrictionContext(
      Session conn, String projectId) async {
    final rows = await conn.execute(
      Sql.named('SELECT settings FROM projects WHERE id = @id'),
      parameters: {'id': projectId},
    );
    final raw = rows.firstOrNull?[0];
    final settings =
        raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
    final sdk = ProjectRemoteConfig.fromSettings(settings).sdk;
    final friction = settings['friction'] is Map
        ? Map<String, dynamic>.from(settings['friction'] as Map)
        : const <String, dynamic>{};
    final configuredHubs = {
      for (final h in (friction['hubScreens'] is List
          ? friction['hubScreens'] as List
          : const []))
        if ('$h'.trim().isNotEmpty) normalizeScreenKey('$h'),
    };
    final ignoredEndpoints = {
      for (final p in (friction['ignoredEndpoints'] is List
          ? friction['ignoredEndpoints'] as List
          : const []))
        if ('$p'.trim().isNotEmpty) normalizeRoute('$p'),
    }..removeWhere((p) => p.isEmpty);
    final cached = _frictionRollupCache[projectId];
    late final Map<String, EndpointLatencyBaseline> baselines;
    late final Set<String> detectedHubs;
    if (cached != null &&
        DateTime.now().difference(cached.at) < const Duration(minutes: 5)) {
      baselines = cached.baselines;
      detectedHubs = cached.hubs;
    } else {
      baselines = await _latencyBaselines(conn, projectId);
      detectedHubs = await _hubScreens(conn, projectId);
      _frictionRollupCache[projectId] =
          (at: DateTime.now(), baselines: baselines, hubs: detectedHubs);
    }
    return _FrictionDetectCtx(
      slowThresholdMs: sdk.resolved().networkSlowThresholdMs ?? 3000,
      expectedNetworkRules: sdk.expectedNetworkRules,
      networkFaultOverrides: sdk.networkFaultOverrides,
      latencyBaselines: baselines,
      hubScreens: {...configuredHubs, ...detectedHubs},
      ignoredEndpoints: ignoredEndpoints,
    );
  }

  Future<Map<String, EndpointLatencyBaseline>> _latencyBaselines(
      Session conn, String projectId) async {
    final rows = await conn.execute(
      Sql.named('''
        SELECT method, route,
               COALESCE(SUM(duration_sum_ms), 0)::int,
               COALESCE(SUM(duration_count), 0)::int,
               COALESCE(SUM(lat_gte3000), 0)::int,
               COALESCE(SUM(calls), 0)::int
        FROM rollup_route_hour
        WHERE project_id = @pid
          AND receive_hour >= (now() AT TIME ZONE 'utc') - interval '14 days'
        GROUP BY method, route
      '''),
      parameters: {'pid': projectId},
    );
    final out = <String, EndpointLatencyBaseline>{};
    for (final r in rows) {
      final samples = r[3] as int;
      if (samples <= 0) continue;
      final typicalMs = ((r[2] as int) / samples).round();
      if (typicalMs > kBackgroundDurationMs) continue;
      final baseline = EndpointLatencyBaseline(
        typicalMs: typicalMs,
        sampleCount: samples,
        slowShare: (r[5] as int) == 0 ? 0 : (r[4] as int) / (r[5] as int),
      );
      final method = '${r[0] ?? 'GET'}';
      final rawRoute = '${r[1]}';
      out[latencyBaselineKey(method, rawRoute)] = baseline;
      final normalized = frictionBaselineRoute(rawRoute);
      if (normalized.isNotEmpty) {
        out[latencyBaselineKey(method, normalized)] = baseline;
      }
    }
    return out;
  }

  Future<Set<String>> _hubScreens(Session conn, String projectId) async {
    var trails = <List<String>>[];
    try {
      final rows = await conn.execute(
        Sql.named('''
          SELECT route_trail FROM app_sessions
          WHERE project_id = @pid
            AND started_at >= (now() AT TIME ZONE 'utc') - interval '14 days'
            AND route_trail IS NOT NULL AND cardinality(route_trail) > 0
          ORDER BY started_at DESC
          LIMIT 2000
        '''),
        parameters: {'pid': projectId},
      );
      trails = [
        for (final r in rows)
          if (r[0] is List) [for (final v in r[0] as List) '$v'],
      ];
    } catch (_) {}
    if (trails.isEmpty) {
      final rows = await conn.execute(
        Sql.named('''
          SELECT DISTINCT ON (session_id) $_payload->'screenTrail'
          FROM events
          WHERE project_id = @pid
            AND occurred_at >= (now() AT TIME ZONE 'utc') - interval '14 days'
            AND jsonb_typeof($_payload->'screenTrail') = 'array'
          ORDER BY session_id, occurred_at DESC
          LIMIT 400
        '''),
        parameters: {'pid': projectId},
      );
      trails = [
        for (final r in rows)
          if (_jsonField(r[0]) is List)
            [
              for (final step in _jsonField(r[0]) as List)
                if (step is Map) '${step['route'] ?? ''}',
            ],
      ];
    }
    if (trails.isEmpty) return {};
    final present = <String, int>{};
    final revisited = <String, int>{};
    final listSide = <String, int>{};
    for (final trail in trails) {
      final named = <String>[];
      final counts = <String, int>{};
      for (final raw in trail) {
        if (isUnnamedScreenRoute(raw)) continue;
        final key = normalizeScreenKey(raw);
        if (key.isEmpty) continue;
        counts[key] = (counts[key] ?? 0) + 1;
        if (named.isEmpty || named.last != key) named.add(key);
      }
      for (final e in counts.entries) {
        present[e.key] = (present[e.key] ?? 0) + 1;
        if (e.value >= 2) revisited[e.key] = (revisited[e.key] ?? 0) + 1;
      }
      final seenList = <String>{};
      for (var i = 0; i + 2 < named.length; i++) {
        if (named[i] == named[i + 2] && named[i] != named[i + 1]) {
          seenList.add(named[i]);
        }
      }
      for (final screen in seenList) {
        listSide[screen] = (listSide[screen] ?? 0) + 1;
      }
    }
    final n = trails.length;
    return {
      for (final e in present.entries)
        if ((e.value / n >= 0.2 && (revisited[e.key] ?? 0) / e.value >= 0.2) ||
            (listSide[e.key] ?? 0) / n >= 0.2)
          e.key,
    };
  }

  bool _reachedStep(List<String> routes, List<String> steps, int target) {
    var i = 0;
    for (final r in routes) {
      if (r == steps[i]) {
        if (i == target) return true;
        i++;
      }
    }
    return false;
  }

  List<String> _routesFromTrail(dynamic trail) {
    if (trail is! List) return [];
    return [
      for (final step in trail)
        if (step is Map && step['route'] != null) step['route'].toString(),
    ];
  }

  /// Prefer `screenTrail` so old and new SDKs keep the same navigation contract.
  /// Fall back to the previous breadcrumb merge when a payload has no trail.
  List<Map<String, dynamic>> _frictionTrail(dynamic crumbs, dynamic trail) {
    if (trail is List && trail.isNotEmpty) {
      return [
        for (final step in trail)
          if (step is Map) Map<String, dynamic>.from(step),
      ];
    }
    return _mergeTrail(crumbs, trail);
  }

  List<Map<String, dynamic>> _mergeTrail(dynamic crumbs, dynamic trail) {
    final out = <Map<String, dynamic>>[];
    if (crumbs is List) {
      for (final c in crumbs) {
        if (c is Map) out.add(Map<String, dynamic>.from(c));
      }
    }
    if (out.isNotEmpty) return out;

    if (trail is List) {
      for (final step in trail) {
        if (step is! Map) continue;
        final route = step['route']?.toString();
        final nav = step['navigationType'] ??
            step['navType'] ??
            step['transition'] ??
            step['action'];
        out.add({
          if (nav != null) 'navigationType': nav.toString(),
          'type': step['type']?.toString() ?? 'navigation',
          'route': route,
          'label': step['screenName'] ?? route,
          'screenName': step['screenName'] ?? route,
          'at': step['at'],
          if (step['durationMs'] != null) 'durationMs': step['durationMs'],
        });
      }
    }
    return out;
  }

  dynamic _jsonField(dynamic value) {
    if (value is String) {
      try {
        return jsonDecode(value);
      } catch (_) {
        return value;
      }
    }
    return value;
  }

  /// Full KPI bundle for the Statistics dashboard page.
  Future<Map<String, dynamic>> projectStats(String projectId,
      {int days = 7, TimeWindow? window, bool hideNoise = false}) async {
    return db.timed('3s', (conn) async {
      final w = window ?? TimeWindow.lastDays(days.clamp(1, 90));
      final period = w.approximateDays;
      final prev = w.previousPeriod();
      final useRollups = rollupReads || preferIdentityRollups(w);

      Future<List<dynamic>> metrics(TimeWindow range) async {
        if (rollupReads && range.usesHourlyTrend) {
          final daily = await conn.execute(
            Sql.named(statsHourSql),
            parameters: {'pid': projectId, ...timeParams(range)},
          );
          final users = await conn.execute(
            Sql.named('''
            SELECT COUNT(DISTINCT user_id)::int
            FROM user_daily_stats
            WHERE project_id = @pid
              AND (@fromDate::date IS NULL OR date >= @fromDate::date)
              AND (@untilDate::date IS NULL OR date < @untilDate::date)
          '''),
            parameters: {'pid': projectId, ...dateParams(range)},
          );
          final sessions = await conn.execute(
            Sql.named('''
            SELECT COUNT(*)::int FROM app_sessions
            WHERE project_id = @pid
              AND (@since::timestamptz IS NULL OR started_at >= @since::timestamptz)
              AND (@until::timestamptz IS NULL OR started_at < @until::timestamptz)
          '''),
            parameters: {'pid': projectId, ...timeParams(range)},
          );
          final d = daily.first;
          return [
            d[0],
            d[1],
            d[2],
            d[3],
            d[4],
            0,
            0,
            users.first[0],
            sessions.first[0]
          ];
        }
        if (useRollups && (rollupReads || preferIdentityRollups(range))) {
          final dp = dateParams(range);
          final daily = await conn.execute(
            Sql.named('''
            SELECT
              COALESCE(SUM(events_total), 0)::int,
              COALESCE(SUM(errors), 0)::int,
              COALESCE(SUM(crashes), 0)::int,
              COALESCE(SUM(network_total), 0)::int,
              COALESCE(SUM(session_total), 0)::int,
              COALESCE(SUM(span_total), 0)::int,
              COALESCE(SUM(log_total), 0)::int
            FROM daily_stats
            WHERE project_id = @pid
              AND (@fromDate::date IS NULL OR date >= @fromDate::date)
              AND (@untilDate::date IS NULL OR date < @untilDate::date)
          '''),
            parameters: {'pid': projectId, ...dp},
          );
          final users = await conn.execute(
            Sql.named('''
            SELECT COUNT(DISTINCT user_id)::int
            FROM user_daily_stats
            WHERE project_id = @pid
              AND (@fromDate::date IS NULL OR date >= @fromDate::date)
              AND (@untilDate::date IS NULL OR date < @untilDate::date)
          '''),
            parameters: {'pid': projectId, ...dp},
          );
          final sessions = await conn.execute(
            Sql.named('''
            SELECT COUNT(*)::int FROM app_sessions
            WHERE project_id = @pid
              AND (@since::timestamptz IS NULL OR started_at >= @since::timestamptz)
              AND (@until::timestamptz IS NULL OR started_at < @until::timestamptz)
          '''),
            parameters: {'pid': projectId, ...timeParams(range)},
          );
          final d = daily.first;
          return [
            d[0],
            d[1],
            d[2],
            d[3],
            d[4],
            d[5],
            d[6],
            users.first[0],
            sessions.first[0]
          ];
        }

        final rows = await conn.execute(
          Sql.named('''
          SELECT
            COUNT(*)::int,
            COUNT(*) FILTER (WHERE ${sqlIsErrorEvent()})::int,
            COUNT(*) FILTER (WHERE type = 'crash')::int,
            COUNT(*) FILTER (WHERE type = 'network')::int,
            COUNT(*) FILTER (WHERE type = 'session')::int,
            COUNT(*) FILTER (WHERE type = 'span')::int,
            COUNT(*) FILTER (WHERE type = 'log')::int,
            COUNT(DISTINCT user_id) FILTER (WHERE ${identifiedUserSql()})::int,
            COUNT(DISTINCT session_id) FILTER (WHERE session_id IS NOT NULL)::int
          FROM events
          WHERE project_id = @pid
            AND $sqlHideSessionHeartbeat
            AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
            AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
        '''),
          parameters: {'pid': projectId, ...timeParams(range)},
        );
        return rows.first;
      }

      final cur = await metrics(w);
      final prevM = await metrics(prev);

      final sessions = await conn.execute(
        Sql.named('''
        SELECT
          COUNT(*)::int,
          AVG(duration_ms)::int,
          COUNT(*) FILTER (WHERE ended_at IS NOT NULL)::int
        FROM app_sessions
        WHERE project_id = @pid
          AND (@since::timestamptz IS NULL OR started_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR started_at < @until::timestamptz)
      '''),
        parameters: {'pid': projectId, ...timeParams(w)},
      );
      final sess = sessions.first;

      final openIssuesAllTime = await conn.execute(
        Sql.named(
            "SELECT COUNT(*)::int FROM issues WHERE project_id = @pid AND status = 'open'${hideNoise ? ' AND $sqlSignalIssue' : ''}"),
        parameters: {'pid': projectId},
      );
      final openIssuesInPeriod = await conn.execute(
        Sql.named('''
        SELECT COUNT(*)::int FROM issues
        WHERE project_id = @pid AND status = 'open'
          ${hideNoise ? ' AND $sqlSignalIssue' : ''}
          AND (@since::timestamptz IS NULL OR last_seen_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR last_seen_at < @until::timestamptz)
      '''),
        parameters: {'pid': projectId, ...timeParams(w)},
      );
      final newIssuesInPeriod = await conn.execute(
        Sql.named('''
        SELECT COUNT(*)::int FROM issues
        WHERE project_id = @pid
          ${hideNoise ? ' AND $sqlSignalIssue' : ''}
          AND (@since::timestamptz IS NULL OR first_seen_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR first_seen_at < @until::timestamptz)
      '''),
        parameters: {'pid': projectId, ...timeParams(w)},
      );
      final newIssuesPrev = await conn.execute(
        Sql.named('''
        SELECT COUNT(*)::int FROM issues
        WHERE project_id = @pid
          ${hideNoise ? ' AND $sqlSignalIssue' : ''}
          AND (@since::timestamptz IS NULL OR first_seen_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR first_seen_at < @until::timestamptz)
      '''),
        parameters: {'pid': projectId, ...timeParams(prev)},
      );
      final usersAffected = await conn.execute(
        Sql.named('''
        SELECT COUNT(DISTINCT user_id)::int
        FROM user_daily_stats
        WHERE project_id = @pid AND error_count > 0
          AND (@fromDate::date IS NULL OR date >= @fromDate::date)
          AND (@untilDate::date IS NULL OR date < @untilDate::date)
      '''),
        parameters: {'pid': projectId, ...dateParams(w)},
      );
      final usersAffectedPrev = await conn.execute(
        Sql.named('''
        SELECT COUNT(DISTINCT user_id)::int
        FROM user_daily_stats
        WHERE project_id = @pid AND error_count > 0
          AND (@fromDate::date IS NULL OR date >= @fromDate::date)
          AND (@untilDate::date IS NULL OR date < @untilDate::date)
      '''),
        parameters: {'pid': projectId, ...dateParams(prev)},
      );
      final knownIssues = await conn.execute(
        Sql.named(
            "SELECT COUNT(*)::int FROM issues WHERE project_id = @pid AND ($sqlKnownIssue)"),
        parameters: {'pid': projectId},
      );
      final settingsRow = await conn.execute(
        Sql.named('SELECT settings FROM projects WHERE id = @id'),
        parameters: {'id': projectId},
      );
      final rawSettings = settingsRow.firstOrNull?[0];
      final settings = rawSettings is Map
          ? Map<String, dynamic>.from(rawSettings)
          : <String, dynamic>{};
      final sdk = settings['sdk'] is Map
          ? Map<String, dynamic>.from(settings['sdk'] as Map)
          : <String, dynamic>{};
      final networkLogScope = ProjectRemoteConfig.fromSettings(settings)
              .sdk
              .resolved()
              .networkLogScope ??
          sdk['networkLogScope'];

      late final List byType;
      late final List byPlatform;
      late final int crashedSessions;
      if (useRollups) {
        crashedSessions = 0; // approximate from crash events below
        int countAt(int i) {
          final v = cur[i];
          return v == null ? 0 : (v is int ? v : (v as num).toInt());
        }

        final network = countAt(3);
        final sessionsCount = countAt(4);
        final spans = countAt(5);
        final logs = countAt(6);
        byType = [
          if (network > 0) ['network', network],
          if (sessionsCount > 0) ['session', sessionsCount],
          if (spans > 0) ['span', spans],
          if (logs > 0) ['log', logs],
          if (countAt(1) > 0) ['error', countAt(1)],
          if (countAt(2) > 0) ['crash', countAt(2)],
        ];
        final platforms = await conn.execute(
          Sql.named('''
          SELECT platform, COUNT(*)::int
          FROM device_stats
          WHERE project_id = @pid AND platform IS NOT NULL
            AND (@since::timestamptz IS NULL OR last_seen_at >= @since::timestamptz)
            AND (@until::timestamptz IS NULL OR last_seen_at < @until::timestamptz)
          GROUP BY platform ORDER BY 2 DESC LIMIT 8
        '''),
          parameters: {'pid': projectId, ...timeParams(w)},
        );
        byPlatform = platforms;
      } else {
        final crashSessions = await conn.execute(
          Sql.named('''
          SELECT COUNT(DISTINCT session_id)::int
          FROM events
          WHERE project_id = @pid AND $sqlHideSessionHeartbeat AND type = 'crash' AND session_id IS NOT NULL
            AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
            AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
        '''),
          parameters: {'pid': projectId, ...timeParams(w)},
        );
        crashedSessions = crashSessions.first[0] as int;
        byType = await conn.execute(
          Sql.named('''
          SELECT type, COUNT(*)::int FROM events
          WHERE project_id = @pid
            AND $sqlHideSessionHeartbeat
            AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
            AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
          GROUP BY type ORDER BY COUNT(*) DESC
        '''),
          parameters: {'pid': projectId, ...timeParams(w)},
        );
        byPlatform = await conn.execute(
          Sql.named('''
          SELECT platform, COUNT(*)::int FROM events
          WHERE project_id = @pid AND $sqlHideSessionHeartbeat AND platform IS NOT NULL
            AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
            AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
          GROUP BY platform ORDER BY COUNT(*) DESC LIMIT 8
        '''),
          parameters: {'pid': projectId, ...timeParams(w)},
        );
      }

      final trend = await fetchEventTrend(conn, projectId, w,
          includeUsers: true, rollupReads: rollupReads);

      int n(dynamic v) => v == null ? 0 : (v is int ? v : (v as num).toInt());
      double delta(num current, num previous) => previous == 0
          ? (current == 0 ? 0.0 : 100.0)
          : ((current - previous) / previous * 100);

      final totalSessions = n(sess[0]);
      final events = n(cur[0]);
      final errors = n(cur[1]);
      final crashes = n(cur[2]);
      // Rollup path: approximate crash-free from crash events vs sessions (not distinct crash sessions).
      final crashed =
          useRollups ? crashes.clamp(0, totalSessions) : crashedSessions;
      final crashFree = totalSessions == 0
          ? 100.0
          : ((totalSessions - crashed) / totalSessions * 100);
      final errorRate = events == 0 ? 0.0 : (errors / events * 100);
      final prevEvents = n(prevM[0]);
      final prevErrors = n(prevM[1]);
      final prevCrashes = n(prevM[2]);
      final prevSessionsCount = n(prevM[8]);
      final prevCrashed = useRollups
          ? prevCrashes.clamp(0, prevSessionsCount)
          : prevCrashes.clamp(0, prevSessionsCount);
      final prevCrashFree = prevSessionsCount == 0
          ? 100.0
          : ((prevSessionsCount - prevCrashed) / prevSessionsCount * 100);
      final prevErrorRate =
          prevEvents == 0 ? 0.0 : (prevErrors / prevEvents * 100);
      final completed = n(totalSessions);
      final prevCompleted = prevSessionsCount;
      final usersAff = n(usersAffected.first[0]);
      final usersAffPrev = n(usersAffectedPrev.first[0]);
      final newIssues = n(newIssuesInPeriod.first[0]);
      final newIssuesPrevious = n(newIssuesPrev.first[0]);
      final hasPrev = prevEvents > 0 ||
          prevCompleted > 0 ||
          usersAffPrev > 0 ||
          newIssuesPrevious > 0;

      return {
        'days': period,
        'events': n(cur[0]),
        'errors': n(cur[1]),
        'crashes': crashes,
        'networkEvents': n(cur[3]),
        'sessionEvents': n(cur[4]),
        'spans': n(cur[5]),
        'logs': n(cur[6]),
        'uniqueUsers': n(cur[7]),
        'uniqueSessions': n(cur[8]),
        'completedSessions': completed,
        'avgSessionDurationMs': sess[1] == null ? null : n(sess[1]),
        'openIssues': n(openIssuesInPeriod.first[0]),
        'openIssuesInPeriod': n(openIssuesInPeriod.first[0]),
        'openIssuesAllTime': n(openIssuesAllTime.first[0]),
        'usersAffectedByErrors': usersAff,
        'newIssues': newIssues,
        'knownIssues': n(knownIssues.first[0]),
        'networkLogScope': networkLogScope,
        'crashFreeRatePct': crashFree,
        'errorRatePct': errorRate,
        'deltas': {
          'events': delta(n(cur[0]), prevEvents),
          'errors': delta(n(cur[1]), prevErrors),
          'crashes': delta(crashes, prevCrashes),
          'uniqueUsers': delta(n(cur[7]), n(prevM[7])),
          if (hasPrev) ...{
            'crashFreeRatePct': crashFree - prevCrashFree,
            'errorRatePct': errorRate - prevErrorRate,
            'completedSessions': delta(completed, prevCompleted),
            'usersAffectedByErrors': delta(usersAff, usersAffPrev),
            'newIssues': delta(newIssues, newIssuesPrevious),
          },
        },
        'byType': byType.map((r) => {'type': r[0], 'count': r[1]}).toList(),
        'byPlatform':
            byPlatform.map((r) => {'platform': r[0], 'count': r[1]}).toList(),
        'trendGranularity': trendGranularity(w),
        'dailyTrend': trend,
      };
    });
  }

  /// Extended breakdowns for unified dashboard (peak hours, top endpoints/screens, etc.).
  Future<Map<String, dynamic>> dashboardInsights(String projectId,
      {int days = 7, TimeWindow? window}) async {
    return db.timed('3s', (conn) async {
      final w = window ?? TimeWindow.lastDays(days.clamp(1, 90));
      // Multi-day: avoid full events JSON scans — those are the 20s+ waits on Overview.
      if (rollupReads || preferIdentityRollups(w)) {
        return _dashboardInsightsFromRollups(conn, projectId, w);
      }
      return _dashboardInsightsFromEvents(conn, projectId, w);
    });
  }

  Future<Map<String, dynamic>> _dashboardInsightsFromRollups(
    Session conn,
    String projectId,
    TimeWindow w,
  ) async {
    final dp = dateParams(w);
    final tp = timeParams(w);
    final usersAffected = await conn.execute(
      Sql.named('''
        SELECT COUNT(DISTINCT user_id)::int
        FROM user_daily_stats
        WHERE project_id = @pid AND error_count > 0
          AND (@fromDate::date IS NULL OR date >= @fromDate::date)
          AND (@untilDate::date IS NULL OR date < @untilDate::date)
      '''),
      parameters: {'pid': projectId, ...dp},
    );
    final byEnv = await conn.execute(
      Sql.named('''
        SELECT COALESCE(NULLIF(environment, ''), 'unknown') AS environment, COUNT(*)::int
        FROM user_stats
        WHERE project_id = @pid
          AND (@since::timestamptz IS NULL OR last_seen_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR last_seen_at < @until::timestamptz)
        GROUP BY 1 ORDER BY 2 DESC
      '''),
      parameters: {'pid': projectId, ...tp},
    );
    final byRelease = await conn.execute(
      Sql.named('''
        SELECT COALESCE(NULLIF(release, ''), 'unknown') AS release, COUNT(*)::int
        FROM user_stats
        WHERE project_id = @pid AND release IS NOT NULL
          AND (@since::timestamptz IS NULL OR last_seen_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR last_seen_at < @until::timestamptz)
        GROUP BY 1 ORDER BY 2 DESC LIMIT 12
      '''),
      parameters: {'pid': projectId, ...tp},
    );
    final errorDevices = await conn.execute(
      Sql.named('''
        SELECT COALESCE(NULLIF(d.device_name, ''), 'unknown') AS device,
               COALESCE(SUM(dd.error_count), 0)::int,
               COUNT(DISTINCT d.install_id)::int
        FROM device_stats d
        INNER JOIN device_daily_stats dd
          ON dd.project_id = d.project_id AND dd.install_id = d.install_id
         AND (@fromDate::date IS NULL OR dd.date >= @fromDate::date)
         AND (@untilDate::date IS NULL OR dd.date < @untilDate::date)
        WHERE d.project_id = @pid AND dd.error_count > 0
        GROUP BY 1 ORDER BY 2 DESC LIMIT 10
      '''),
      parameters: {'pid': projectId, ...dp},
    );
    final hourly = await conn.execute(
      Sql.named('''
        SELECT EXTRACT(HOUR FROM device_hour AT TIME ZONE 'UTC')::int AS h,
               COALESCE(SUM(events), 0)::int,
               COALESCE(SUM(errors), 0)::int,
               COALESCE(SUM(network_success), 0)::int
        FROM rollup_project_hour
        WHERE project_id = @pid
          AND (@since::timestamptz IS NULL OR device_hour >= date_trunc('hour', @since::timestamptz))
          AND (@until::timestamptz IS NULL OR device_hour < @until::timestamptz)
        GROUP BY 1 ORDER BY 1
      '''),
      parameters: {'pid': projectId, ...tp},
    );
    final endpoints = await conn.execute(
      Sql.named('''
        SELECT route, COALESCE(SUM(errors), 0)::int
        FROM rollup_route_hour
        WHERE project_id = @pid AND errors > 0
          AND (@since::timestamptz IS NULL OR device_hour >= date_trunc('hour', @since::timestamptz))
          AND (@until::timestamptz IS NULL OR device_hour < @until::timestamptz)
        GROUP BY route ORDER BY 2 DESC LIMIT 10
      '''),
      parameters: {'pid': projectId, ...tp},
    );
    int n(dynamic v) => v == null ? 0 : (v is int ? v : (v as num).toInt());
    int? peakHour, peakErrorHour;
    var peakHourEvents = 0, peakErrorHourCount = 0;
    for (final r in hourly) {
      final ev = n(r[1]), err = n(r[2]);
      if (ev > peakHourEvents) (peakHourEvents, peakHour) = (ev, n(r[0]));
      if (err > peakErrorHourCount)
        (peakErrorHourCount, peakErrorHour) = (err, n(r[0]));
    }
    return {
      'usersAffectedByErrors': n(usersAffected.first[0]),
      'peakHour': peakHour,
      'peakHourEvents': peakHourEvents,
      'peakErrorHour': peakErrorHour,
      'peakErrorHourCount': peakErrorHourCount,
      'peakHourAvailable': peakHour != null,
      if (peakHour == null) 'peakHourReason': 'No events in this range.',
      'hourlyActivity': hourly
          .map((r) =>
              {'hour': r[0], 'events': r[1], 'errors': r[2], 'success': r[3]})
          .toList(),
      'topFailingEndpoints':
          endpoints.map((r) => {'endpoint': r[0], 'count': r[1]}).toList(),
      'topCrashScreens': const <Map<String, dynamic>>[],
      'topErrorDevices': errorDevices
          .map((r) => {'device': r[0], 'count': r[1], 'installs': r[2]})
          .toList(),
      'byEnvironment':
          byEnv.map((r) => {'environment': r[0], 'count': r[1]}).toList(),
      'eventsByRelease': byRelease
          .map((r) =>
              {'release': r[0], 'count': r[1], 'errors': 0, 'crashes': 0})
          .toList(),
      'byDeployment': const <Map<String, dynamic>>[],
      'insightsLite': true,
    };
  }

  Future<Map<String, dynamic>> _dashboardInsightsFromEvents(
    Session conn,
    String projectId,
    TimeWindow w,
  ) async {
    final tp = timeParams(w);
    final p = {'pid': projectId, ...tp};

    final usersAffected = await conn.execute(
      Sql.named('''
        SELECT COUNT(DISTINCT user_id)::int
        FROM events
        WHERE project_id = @pid AND $sqlHideSessionHeartbeat AND ${identifiedUserSql()}
          AND ${sqlIsErrorEvent()}
          AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
      '''),
      parameters: p,
    );

    final hourly = await conn.execute(
      Sql.named('''
        SELECT EXTRACT(HOUR FROM occurred_at AT TIME ZONE 'UTC')::int AS h,
               COUNT(*)::int,
               COUNT(*) FILTER (WHERE ${sqlIsErrorEvent()})::int,
               COUNT(*) FILTER (WHERE ${sqlIsSuccessEvent()})::int
        FROM events WHERE project_id = @pid
          AND $sqlHideSessionHeartbeat
          AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
        GROUP BY 1 ORDER BY 1
      '''),
      parameters: p,
    );

    final endpoints = await conn.execute(
      Sql.named('''
        SELECT $_payload->'network'->>'url' AS endpoint, COUNT(*)::int
        FROM events
        WHERE project_id = @pid
          AND $sqlHideSessionHeartbeat
          AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
          AND $_payload->'network'->>'url' IS NOT NULL
          AND ${sqlIsErrorEvent()}
        GROUP BY endpoint ORDER BY 2 DESC LIMIT 10
      '''),
      parameters: p,
    );

    final screens = await conn.execute(
      Sql.named('''
        SELECT COALESCE(NULLIF(payload->'screen'->>'currentRoute', ''), 'unknown') AS screen, COUNT(*)::int
        FROM events
        WHERE project_id = @pid AND $sqlHideSessionHeartbeat AND type = 'crash'
          AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
        GROUP BY screen ORDER BY 2 DESC LIMIT 10
      '''),
      parameters: p,
    );

    final devices = await conn.execute(
      Sql.named('''
        SELECT ${sqlDeviceNameExpr()} AS device,
               COUNT(*)::int,
               COUNT(DISTINCT install_id) FILTER (WHERE install_id IS NOT NULL)::int
        FROM events
        WHERE project_id = @pid AND $sqlHideSessionHeartbeat AND ${sqlIsErrorEvent()}
          AND ${sqlDeviceNameExpr()} IS NOT NULL AND ${sqlDeviceNameExpr()} <> ''
          AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
        GROUP BY device ORDER BY 2 DESC LIMIT 10
      '''),
      parameters: p,
    );

    final byEnv = await conn.execute(
      Sql.named('''
        SELECT COALESCE(NULLIF(environment, ''), 'unknown') AS environment, COUNT(*)::int
        FROM events WHERE project_id = @pid
          AND $sqlHideSessionHeartbeat
          AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
        GROUP BY environment ORDER BY 2 DESC
      '''),
      parameters: p,
    );

    final byRelease = await conn.execute(
      Sql.named('''
        SELECT COALESCE(NULLIF(release, ''), 'unknown') AS release,
               COUNT(*)::int,
               COUNT(*) FILTER (WHERE ${sqlIsErrorEvent()})::int,
               COUNT(*) FILTER (WHERE type = 'crash')::int
        FROM events WHERE project_id = @pid
          AND $sqlHideSessionHeartbeat
          AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
        GROUP BY release ORDER BY 2 DESC LIMIT 12
      '''),
      parameters: p,
    );

    final byDeploy = await conn.execute(
      Sql.named('''
        SELECT COALESCE(
          NULLIF($_payload->'custom'->>'deployment', ''),
          NULLIF($_payload->'custom'->>'deploymentTag', ''),
          NULLIF($_payload->'custom'->>'deployTag', '')
        ) AS tag, COUNT(*)::int
        FROM events
        WHERE project_id = @pid
          AND $sqlHideSessionHeartbeat
          AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
          AND COALESCE(
            NULLIF($_payload->'custom'->>'deployment', ''),
            NULLIF($_payload->'custom'->>'deploymentTag', ''),
            NULLIF($_payload->'custom'->>'deployTag', '')
          ) IS NOT NULL
        GROUP BY tag ORDER BY 2 DESC LIMIT 10
      '''),
      parameters: p,
    );

    int n(dynamic v) => v == null ? 0 : (v is int ? v : (v as num).toInt());

    int? peakHour, peakErrorHour;
    var peakHourEvents = 0, peakErrorHourCount = 0;
    for (final r in hourly) {
      final ev = n(r[1]), err = n(r[2]);
      if (ev > peakHourEvents) (peakHourEvents, peakHour) = (ev, n(r[0]));
      if (err > peakErrorHourCount)
        (peakErrorHourCount, peakErrorHour) = (err, n(r[0]));
    }

    return {
      'usersAffectedByErrors': n(usersAffected.first[0]),
      'peakHour': peakHour,
      'peakHourEvents': peakHourEvents,
      'peakErrorHour': peakErrorHour,
      'peakErrorHourCount': peakErrorHourCount,
      'peakHourAvailable': peakHour != null,
      if (peakHour == null) 'peakHourReason': 'No events in this range.',
      'hourlyActivity': hourly
          .map((r) =>
              {'hour': r[0], 'events': r[1], 'errors': r[2], 'success': r[3]})
          .toList(),
      'topFailingEndpoints':
          endpoints.map((r) => {'endpoint': r[0], 'count': r[1]}).toList(),
      'topCrashScreens':
          screens.map((r) => {'screen': r[0], 'count': r[1]}).toList(),
      'topErrorDevices': devices
          .map((r) => {'device': r[0], 'count': r[1], 'installs': r[2]})
          .toList(),
      'byEnvironment':
          byEnv.map((r) => {'environment': r[0], 'count': r[1]}).toList(),
      'eventsByRelease': byRelease
          .map((r) =>
              {'release': r[0], 'count': r[1], 'errors': r[2], 'crashes': r[3]})
          .toList(),
      'byDeployment':
          byDeploy.map((r) => {'tag': r[0], 'count': r[1]}).toList(),
    };
  }

  Future<List<Map<String, dynamic>>> listUsers(
    String projectId, {
    int days = 30,
    int limit = 100,
    TimeWindow? window,
    String? q,
    String? cursor,
  }) async {
    final w = window ?? TimeWindow.lastDays(days.clamp(1, 90));
    final query = q?.trim();
    final qParam = query == null || query.isEmpty ? null : query;
    final cur = parseEventCursor(cursor);

    if (rollupReads || preferIdentityRollups(w)) {
      final rows = await db.search(
          qParam,
          (s) => s.execute(
                Sql.named('''
          SELECT u.user_id,
                 u.first_seen_at,
                 u.last_seen_at,
                 COALESCE(SUM(d.event_count), 0)::int,
                 COALESCE(SUM(d.error_count), 0)::int,
                 COALESCE(SUM(d.crash_count), 0)::int,
                 (SELECT COUNT(*)::int FROM user_device_links l
                  WHERE l.project_id = u.project_id AND l.user_id = u.user_id
                    AND (@since::timestamptz IS NULL OR l.last_seen_at >= @since::timestamptz)
                    AND (@until::timestamptz IS NULL OR l.last_seen_at < @until::timestamptz)),
                 u.email, u.display_name, u.phone, u.username,
                 u.platform, u.app_version, u.environment, u.release, u.country,
                 u.device_name, u.locale, u.last_route, u.install_id
          FROM user_stats u
          INNER JOIN user_daily_stats d
            ON d.project_id = u.project_id AND d.user_id = u.user_id
           AND (@fromDate::date IS NULL OR d.date >= @fromDate::date)
           AND (@untilDate::date IS NULL OR d.date < @untilDate::date)
          WHERE u.project_id = @pid
            AND (@ct::timestamptz IS NULL OR (u.last_seen_at, u.user_id) < (@ct::timestamptz, @cid::text))
            AND (
              @q::text IS NULL
              OR u.user_id IN (
                SELECT s.user_id FROM user_stats s
                WHERE s.project_id = @pid AND ${sqlSearchMatch(sqlUserStatsSearchText('s'))}
                UNION
                SELECT l.user_id FROM user_device_links l
                LEFT JOIN device_stats ds
                  ON ds.project_id = l.project_id AND ds.install_id = l.install_id
                WHERE l.project_id = @pid
                  AND (${sqlSearchMatch('l.install_id')} OR ${sqlSearchMatch('ds.device_name')} OR ${sqlSearchMatch('ds.platform')})
              )
            )
          GROUP BY u.project_id, u.user_id, u.first_seen_at, u.last_seen_at,
                   u.email, u.display_name, u.phone, u.username,
                   u.platform, u.app_version, u.environment, u.release, u.country,
                   u.device_name, u.locale, u.last_route, u.install_id
          ORDER BY u.last_seen_at DESC, u.user_id DESC
          LIMIT @lim
        '''),
                parameters: {
                  'pid': projectId,
                  ...timeParams(w),
                  ...dateParams(w),
                  'lim': limit,
                  'q': qParam,
                  'ct': cur?.at,
                  'cid': cur?.id,
                },
              ));
      return rows
          .map((r) => {
                'userId': r[0],
                'identified': true,
                'firstSeenAt': (r[1] as DateTime).toUtc().toIso8601String(),
                'lastSeenAt': (r[2] as DateTime).toUtc().toIso8601String(),
                'eventCount': r[3],
                'errorCount': r[4],
                'crashCount': r[5],
                'sessionCount': 0,
                'deviceCount': r[6],
                'email': r[7],
                'displayName': r[8],
                'phone': r[9],
                'username': r[10],
                'platform': r[11],
                'appVersion': r[12],
                'environment': r[13],
                'release': r[14],
                'country': r[15],
                'deviceName': r[16],
                'locale': r[17],
                'lastRoute': r[18],
                'installId': r[19],
              })
          .toList();
    }

    final rows = await db.search(
        qParam,
        (s) => s.execute(
              Sql.named('''
        SELECT user_id,
               MIN(occurred_at) AS first_seen,
               MAX(occurred_at) AS last_seen,
               COUNT(*)::int,
               COUNT(*) FILTER (WHERE ${sqlIsErrorEvent()})::int,
               COUNT(*) FILTER (WHERE type = 'crash')::int,
               COUNT(DISTINCT session_id) FILTER (WHERE session_id IS NOT NULL)::int,
               COUNT(DISTINCT install_id) FILTER (WHERE install_id IS NOT NULL)::int,
               MAX(NULLIF(TRIM($_payload->'user'->>'email'), '')) AS email,
               MAX(NULLIF(TRIM($_payload->'user'->>'name'), '')) AS display_name,
               MAX(NULLIF(TRIM($_payload->'user'->>'phone'), '')) AS phone,
               MAX(NULLIF(TRIM($_payload->'user'->>'username'), '')) AS username,
               MAX(platform) AS platform,
               MAX(app_version) AS app_version,
               MAX(environment) AS environment,
               MAX(release) AS release,
               MAX(country) AS country,
               MAX(COALESCE(NULLIF($_payload->'device'->>'deviceName', ''),
                            NULLIF($_payload->'device'->>'deviceModel', ''),
                            NULLIF($_payload->'device'->>'model', ''))) AS device_name,
               MAX(COALESCE(NULLIF($_payload->'device'->'geo'->>'locale', ''),
                            NULLIF($_payload->'device'->>'locale', ''))) AS locale,
               (SELECT ${_payloadAs('e2')}->'screen'->>'currentRoute'
                FROM events e2
                WHERE e2.project_id = @pid AND e2.user_id = events.user_id
                  AND ${_payloadAs('e2')}->'screen'->>'currentRoute' IS NOT NULL
                  AND ${_payloadAs('e2')}->'screen'->>'currentRoute' <> ''
                ORDER BY e2.occurred_at DESC LIMIT 1) AS last_route,
               (SELECT e2.install_id
                FROM events e2
                WHERE e2.project_id = @pid AND e2.user_id = events.user_id
                  AND e2.install_id IS NOT NULL AND e2.user_id <> e2.install_id
                ORDER BY e2.occurred_at DESC LIMIT 1) AS install_id
        FROM events
        WHERE project_id = @pid AND $sqlHideSessionHeartbeat AND ${identifiedUserSql()}
          AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
          AND (
            @q::text IS NULL
            OR user_id ILIKE '%' || @q::text || '%'
            OR install_id ILIKE '%' || @q::text || '%'
            OR NULLIF(TRIM($_payload->'user'->>'email'), '') ILIKE '%' || @q::text || '%'
            OR NULLIF(TRIM($_payload->'user'->>'name'), '') ILIKE '%' || @q::text || '%'
            OR NULLIF(TRIM($_payload->'user'->>'phone'), '') ILIKE '%' || @q::text || '%'
            OR NULLIF(TRIM($_payload->'user'->>'username'), '') ILIKE '%' || @q::text || '%'
            OR NULLIF(TRIM($_payload->'device'->>'deviceName'), '') ILIKE '%' || @q::text || '%'
            OR NULLIF(TRIM($_payload->'device'->>'deviceModel'), '') ILIKE '%' || @q::text || '%'
            OR NULLIF(TRIM($_payload->'device'->>'model'), '') ILIKE '%' || @q::text || '%'
            OR NULLIF(TRIM($_payload->'device'->>'deviceId'), '') ILIKE '%' || @q::text || '%'
            OR country ILIKE '%' || @q::text || '%'
          )
        GROUP BY user_id
        HAVING (@ct::timestamptz IS NULL OR (MAX(occurred_at), user_id) < (@ct::timestamptz, @cid::text))
        ORDER BY MAX(occurred_at) DESC, user_id DESC
        LIMIT @lim
      '''),
              parameters: {
                'pid': projectId,
                ...timeParams(w),
                'lim': limit,
                'q': qParam,
                'ct': cur?.at,
                'cid': cur?.id,
              },
            ));
    return rows
        .map((r) => {
              'userId': r[0],
              'identified': true,
              'email': r[8],
              'displayName': r[9],
              'phone': r[10],
              'username': r[11],
              'platform': r[12],
              'appVersion': r[13],
              'environment': r[14],
              'release': r[15],
              'country': r[16],
              'deviceName': r[17],
              'locale': r[18],
              'lastRoute': r[19],
              'installId': r[20],
              'firstSeenAt': (r[1] as DateTime).toUtc().toIso8601String(),
              'lastSeenAt': (r[2] as DateTime).toUtc().toIso8601String(),
              'eventCount': r[3],
              'errorCount': r[4],
              'crashCount': r[5],
              'sessionCount': r[6],
              'deviceCount': r[7],
            })
        .toList();
  }

  Future<Map<String, dynamic>?> getUser(String projectId, String userId,
      {int days = 30, TimeWindow? window}) async {
    final conn = await db.connect();
    final w = window ?? TimeWindow.lastDays(days.clamp(1, 90));
    final tp = timeParams(w);
    final guestSql = guestUserSql();

    final stats = await conn.execute(
      Sql.named('''
        WITH merged AS (
          SELECT type, occurred_at, country, payload, is_error
          FROM events
          WHERE project_id = @pid
            AND $sqlHideSessionHeartbeat
            AND $userOrGuestEventsSql
            AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
            AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
        )
        SELECT
          COUNT(*)::int,
          COUNT(*) FILTER (WHERE ${sqlIsErrorEvent()})::int,
          COUNT(*) FILTER (WHERE type = 'crash')::int,
          MIN(occurred_at),
          MAX(occurred_at),
          MAX(country)
        FROM merged
      '''),
      parameters: {'pid': projectId, 'uid': userId, ...tp},
    );
    final idle = stats.first[0] == 0;
    if (idle) {
      final known = await conn.execute(
        Sql.named(
            'SELECT 1 FROM events WHERE project_id = @pid AND user_id = @uid LIMIT 1'),
        parameters: {'pid': projectId, 'uid': userId},
      );
      if (known.isEmpty) return null;
    }

    final guestOnly = await conn.execute(
      Sql.named('''
        SELECT COUNT(*)::int
        FROM events
        WHERE project_id = @pid
          AND $sqlHideSessionHeartbeat
          AND user_id = ANY($userInstallsSql)
          AND $guestSql
          AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
      '''),
      parameters: {'pid': projectId, 'uid': userId, ...tp},
    );

    final sessions = await conn.execute(
      Sql.named('''
        SELECT COUNT(*)::int FROM app_sessions
        WHERE project_id = @pid AND user_id = @uid
          AND (@since::timestamptz IS NULL OR started_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR started_at < @until::timestamptz)
      '''),
      parameters: {'pid': projectId, 'uid': userId, ...tp},
    );

    final devices = await conn.execute(
      Sql.named('''
        SELECT install_id,
               MAX(COALESCE($_payload->'device'->>'deviceName', $_payload->'device'->>'deviceModel')) AS device_name,
               MAX(platform) AS platform,
               MIN(occurred_at) AS first_seen,
               MAX(occurred_at) AS last_seen,
               COUNT(*)::int
        FROM events
        WHERE project_id = @pid AND $sqlHideSessionHeartbeat AND user_id = @uid AND install_id IS NOT NULL AND user_id <> install_id
          AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
        GROUP BY install_id
        ORDER BY MAX(occurred_at) DESC
      '''),
      parameters: {'pid': projectId, 'uid': userId, ...tp},
    );

    final recent = await conn.execute(
      Sql.named('''
        SELECT id, type, occurred_at, message, release, platform, environment, app_version,
               COALESCE(route, payload->'screen'->>'currentRoute') AS route,
               COALESCE($_payload->'device'->>'deviceName', $_payload->'device'->>'model') AS device_name,
               $_payload->'network'->>'url' AS network_url,
               payload->'network'->>'statusCode' AS status_code,
               payload->>'category' AS category,
               payload->>'level' AS level,
               user_id,
               install_id
        FROM events
        WHERE project_id = @pid
          AND $sqlHideSessionHeartbeat
          AND $userOrGuestEventsSql
        ORDER BY occurred_at DESC LIMIT 20
      '''),
      parameters: {'pid': projectId, 'uid': userId},
    );

    final profile = await conn.execute(
      Sql.named('''
        SELECT MAX(NULLIF(TRIM($_payload->'user'->>'email'), '')),
               MAX(NULLIF(TRIM($_payload->'user'->>'name'), '')),
               MAX(NULLIF(TRIM($_payload->'user'->>'phone'), '')),
               MAX(NULLIF(TRIM($_payload->'user'->>'username'), '')),
               MAX(platform),
               MAX(environment),
               MAX(release),
               MAX(country),
               MAX(COALESCE(NULLIF($_payload->'device'->>'deviceName', ''),
                            NULLIF($_payload->'device'->>'deviceModel', ''),
                            NULLIF($_payload->'device'->>'model', ''))),
               MAX(COALESCE(NULLIF($_payload->'device'->'geo'->>'locale', ''),
                            NULLIF($_payload->'device'->>'locale', ''))),
               (SELECT ${_payloadAs('e2')}->'screen'->>'currentRoute'
                FROM events e2
                WHERE e2.project_id = @pid AND e2.user_id = @uid
                  AND ${_payloadAs('e2')}->'screen'->>'currentRoute' IS NOT NULL
                  AND ${_payloadAs('e2')}->'screen'->>'currentRoute' <> ''
                ORDER BY e2.occurred_at DESC LIMIT 1),
               (SELECT e2.install_id
                FROM events e2
                WHERE e2.project_id = @pid AND e2.user_id = @uid
                  AND e2.install_id IS NOT NULL AND e2.user_id <> e2.install_id
                ORDER BY e2.occurred_at DESC LIMIT 1)
        FROM ${idle ? '''(
          SELECT * FROM events
          WHERE project_id = @pid AND $sqlHideSessionHeartbeat AND user_id = @uid
          ORDER BY occurred_at DESC LIMIT 50
        ) events''' : '''events
        WHERE project_id = @pid AND $sqlHideSessionHeartbeat AND user_id = @uid
          AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)'''}
      '''),
      parameters: {'pid': projectId, 'uid': userId, if (!idle) ...tp},
    );

    // Last version by time (not MAX text) — for support "does this user need an update?"
    final lastVersion = await conn.execute(
      Sql.named('''
        SELECT app_version,
               COALESCE(
                 NULLIF($_payload->'device'->>'buildNumber', ''),
                 NULLIF($_payload->'device'->>'build', ''),
                 NULLIF($_payload->'release'->>'buildNumber', '')
               ) AS build_number,
               platform,
               environment,
               release,
               occurred_at
        FROM events
        WHERE project_id = @pid AND $sqlHideSessionHeartbeat AND user_id = @uid
          AND app_version IS NOT NULL AND TRIM(app_version) <> ''
        ORDER BY occurred_at DESC
        LIMIT 1
      '''),
      parameters: {'pid': projectId, 'uid': userId},
    );

    final versionHistory = await conn.execute(
      Sql.named('''
        SELECT COALESCE(NULLIF(TRIM(app_version), ''), 'unknown') AS ver,
               (ARRAY_AGG(
                 COALESCE(
                   NULLIF($_payload->'device'->>'buildNumber', ''),
                   NULLIF($_payload->'device'->>'build', '')
                 ) ORDER BY occurred_at DESC
               ) FILTER (WHERE
                 NULLIF($_payload->'device'->>'buildNumber', '') IS NOT NULL
                 OR NULLIF($_payload->'device'->>'build', '') IS NOT NULL
               ))[1] AS build_number,
               MIN(occurred_at) AS first_seen,
               MAX(occurred_at) AS last_seen,
               COUNT(*)::int,
               (ARRAY_AGG(platform ORDER BY occurred_at DESC) FILTER (WHERE platform IS NOT NULL))[1] AS platform
        FROM events
        WHERE project_id = @pid AND $sqlHideSessionHeartbeat AND user_id = @uid
          AND app_version IS NOT NULL AND TRIM(app_version) <> ''
          AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
        GROUP BY 1
        ORDER BY MAX(occurred_at) DESC
        LIMIT 8
      '''),
      parameters: {'pid': projectId, 'uid': userId, ...tp},
    );

    final s = stats.first;
    final p = profile.first;
    final guestEvents = guestOnly.first[0] as int;
    final lv = lastVersion.isEmpty ? null : lastVersion.first;
    final lastAppVersion = lv?[0]?.toString();
    final lastBuild = lv?[1]?.toString();
    String? lastAppVersionLabel;
    if (lastAppVersion != null && lastAppVersion.isNotEmpty) {
      if (lastAppVersion.contains('+') ||
          lastBuild == null ||
          lastBuild.isEmpty) {
        lastAppVersionLabel = lastAppVersion;
      } else {
        lastAppVersionLabel = '$lastAppVersion+$lastBuild';
      }
    }

    return {
      'userId': userId,
      'identified': true,
      'email': p[0],
      'displayName': p[1],
      'phone': p[2],
      'username': p[3],
      'platform': lv?[2] ?? p[4],
      'appVersion': lastAppVersion,
      'lastAppVersion': lastAppVersion,
      'lastBuildNumber': lastBuild,
      'lastAppVersionLabel': lastAppVersionLabel,
      'lastAppVersionSeenAt': lv?[5] == null
          ? null
          : (lv![5] as DateTime).toUtc().toIso8601String(),
      'environment': lv?[3] ?? p[5],
      'release': lv?[4] ?? p[6],
      'topCountry': p[7],
      'deviceName': p[8],
      'locale': p[9],
      'lastRoute': p[10],
      'installId': p[11],
      'includesGuestActivity': guestEvents > 0,
      'guestEventCount': guestEvents,
      'days': w.approximateDays,
      'eventCount': s[0],
      'errorCount': s[1],
      'crashCount': s[2],
      'firstSeenAt': (s[3] as DateTime?)?.toUtc().toIso8601String(),
      'lastSeenAt': (s[4] as DateTime?)?.toUtc().toIso8601String(),
      'sessionCount': sessions.first[0],
      'deviceCount': devices.length,
      'appVersions': versionHistory.map((r) {
        final ver = r[0]?.toString() ?? 'unknown';
        final build = r[1]?.toString();
        final label = ver.contains('+') || build == null || build.isEmpty
            ? ver
            : '$ver+$build';
        return {
          'appVersion': ver,
          'buildNumber': build,
          'label': label,
          'firstSeenAt': (r[2] as DateTime).toUtc().toIso8601String(),
          'lastSeenAt': (r[3] as DateTime).toUtc().toIso8601String(),
          'eventCount': r[4],
          'platform': r[5],
        };
      }).toList(),
      'devices': devices
          .map((r) => {
                'installId': r[0],
                'deviceName': r[1],
                'platform': r[2],
                'firstSeenAt': (r[3] as DateTime).toUtc().toIso8601String(),
                'lastSeenAt': (r[4] as DateTime).toUtc().toIso8601String(),
                'eventCount': r[5],
              })
          .toList(),
      'recentEvents': recent.map((r) {
        final uid = r[14]?.toString();
        final iid = r[15]?.toString();
        return {
          'id': r[0],
          'type': r[1],
          'occurredAt': (r[2] as DateTime).toUtc().toIso8601String(),
          'message': r[3],
          'release': r[4],
          'platform': r[5],
          'environment': r[6],
          'appVersion': r[7],
          'route': r[8],
          'deviceName': r[9],
          'networkUrl': r[10],
          'statusCode': r[11]?.toString(),
          'category': r[12],
          'level': r[13],
          'isGuest': isGuestAppUser(userId: uid, installId: iid),
        };
      }).toList(),
    };
  }

  Future<List<Map<String, dynamic>>> listUserScreens(
    String projectId,
    String userId, {
    int days = 30,
    TimeWindow? window,
  }) async {
    final conn = await db.connect();
    final w = window ?? TimeWindow.lastDays(days.clamp(1, 90));
    final uid = userId.trim();
    if (uid.isEmpty) return const [];
    final rows = await conn.execute(
      Sql.named('''
        SELECT screen,
               COUNT(*)::int,
               COUNT(*) FILTER (WHERE ${sqlIsErrorEvent()})::int,
               COUNT(*) FILTER (WHERE type = 'network')::int,
               MAX(occurred_at)
        FROM (
          SELECT COALESCE(
                   NULLIF(TRIM($_payload->'screen'->>'currentRoute'), ''),
                   NULLIF(TRIM(route), '')
                 ) AS screen,
                 type, is_error, occurred_at
          FROM events
          WHERE project_id = @pid
            AND $sqlHideSessionHeartbeat
            AND $userOrGuestEventsSql
            AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
            AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
          OFFSET 0
        ) e
        WHERE screen IS NOT NULL
        GROUP BY screen
        ORDER BY MAX(occurred_at) DESC
        LIMIT 200
      '''),
      parameters: {'pid': projectId, 'uid': uid, ...timeParams(w)},
    );
    return rows
        .map((r) => {
              'route': r[0],
              'eventCount': r[1],
              'errorCount': r[2],
              'requestCount': r[3],
              'lastSeenAt': (r[4] as DateTime).toUtc().toIso8601String(),
            })
        .toList();
  }

  Future<List<Map<String, dynamic>>> listDevices(
    String projectId, {
    int days = 30,
    int limit = 100,
    TimeWindow? window,
    String? q,
    String? cursor,
  }) async {
    final w = window ?? TimeWindow.lastDays(days.clamp(1, 90));
    final query = q?.trim();
    final qParam = query == null || query.isEmpty ? null : query;
    final cur = parseEventCursor(cursor);

    if (rollupReads || preferIdentityRollups(w)) {
      final rows = await db.search(
          qParam,
          (s) => s.execute(
                Sql.named('''
          SELECT d.install_id,
                 d.first_seen_at,
                 d.last_seen_at,
                 COALESCE(SUM(dd.event_count), 0)::int,
                 COALESCE(SUM(dd.error_count), 0)::int,
                 COALESCE(SUM(dd.crash_count), 0)::int,
                 COALESCE(SUM(dd.guest_event_count), 0)::int,
                 (SELECT COUNT(DISTINCT l.user_id)::int FROM user_device_links l
                  WHERE l.project_id = d.project_id AND l.install_id = d.install_id
                    AND (@since::timestamptz IS NULL OR l.last_seen_at >= @since::timestamptz)
                    AND (@until::timestamptz IS NULL OR l.last_seen_at < @until::timestamptz)),
                 d.device_name, d.platform, d.app_version, d.environment, d.country
          FROM device_stats d
          INNER JOIN device_daily_stats dd
            ON dd.project_id = d.project_id AND dd.install_id = d.install_id
           AND (@fromDate::date IS NULL OR dd.date >= @fromDate::date)
           AND (@untilDate::date IS NULL OR dd.date < @untilDate::date)
          WHERE d.project_id = @pid
            AND (@ct::timestamptz IS NULL OR (d.last_seen_at, d.install_id) < (@ct::timestamptz, @cid::text))
            AND (
              @q::text IS NULL
              OR d.install_id IN (
                SELECT s.install_id FROM device_stats s
                WHERE s.project_id = @pid AND ${sqlSearchMatch(sqlDeviceStatsSearchText('s'))}
                UNION
                SELECT l.install_id FROM user_device_links l
                LEFT JOIN user_stats us
                  ON us.project_id = l.project_id AND us.user_id = l.user_id
                WHERE l.project_id = @pid
                  AND (${sqlSearchMatch('l.user_id')} OR ${sqlSearchMatch('us.email')} OR ${sqlSearchMatch('us.display_name')}
                    OR ${sqlSearchMatch('us.phone')} OR ${sqlSearchMatch('us.username')})
              )
            )
          GROUP BY d.project_id, d.install_id, d.first_seen_at, d.last_seen_at,
                   d.device_name, d.platform, d.app_version, d.environment, d.country
          ORDER BY d.last_seen_at DESC, d.install_id DESC
          LIMIT @lim
        '''),
                parameters: {
                  'pid': projectId,
                  ...timeParams(w),
                  ...dateParams(w),
                  'lim': limit,
                  'q': qParam,
                  'ct': cur?.at,
                  'cid': cur?.id,
                },
              ));
      return rows.map((r) {
        final userCount = r[7] as int;
        final guestEvents = r[6] as int;
        return {
          'installId': r[0],
          'firstSeenAt': (r[1] as DateTime).toUtc().toIso8601String(),
          'lastSeenAt': (r[2] as DateTime).toUtc().toIso8601String(),
          'eventCount': r[3],
          'errorCount': r[4],
          'crashCount': r[5],
          'sessionCount': 0,
          'guestEventCount': guestEvents,
          'userCount': userCount,
          'deviceName': r[8],
          'platform': r[9],
          'appVersion': r[10],
          'environment': r[11],
          'country': r[12],
          'guestOnly': userCount == 0 && guestEvents > 0,
        };
      }).toList();
    }

    final rows = await db.search(
        qParam,
        (s) => s.execute(
              Sql.named('''
        SELECT install_id,
               MIN(occurred_at) AS first_seen,
               MAX(occurred_at) AS last_seen,
               COUNT(*)::int,
               COUNT(*) FILTER (WHERE ${sqlIsErrorEvent()})::int,
               COUNT(*) FILTER (WHERE type = 'crash')::int,
               COUNT(DISTINCT session_id) FILTER (WHERE session_id IS NOT NULL)::int,
               COUNT(DISTINCT user_id) FILTER (WHERE ${identifiedUserSql()})::int,
               COUNT(*) FILTER (WHERE ${guestUserSql()})::int,
               MAX(COALESCE(NULLIF($_payload->'device'->>'deviceName', ''),
                            NULLIF($_payload->'device'->>'deviceModel', ''),
                            NULLIF($_payload->'device'->>'model', ''))) AS device_name,
               MAX(platform) AS platform,
               MAX(app_version) AS app_version,
               MAX(environment) AS environment,
               MAX(country) AS country
        FROM events
        WHERE project_id = @pid AND $sqlHideSessionHeartbeat AND install_id IS NOT NULL
          AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
          AND (
            @q::text IS NULL
            OR install_id ILIKE '%' || @q::text || '%'
            OR user_id ILIKE '%' || @q::text || '%'
            OR NULLIF(TRIM($_payload->'device'->>'deviceName'), '') ILIKE '%' || @q::text || '%'
            OR NULLIF(TRIM($_payload->'device'->>'deviceModel'), '') ILIKE '%' || @q::text || '%'
            OR NULLIF(TRIM($_payload->'device'->>'model'), '') ILIKE '%' || @q::text || '%'
            OR NULLIF(TRIM($_payload->'device'->>'deviceId'), '') ILIKE '%' || @q::text || '%'
            OR NULLIF(TRIM($_payload->'user'->>'email'), '') ILIKE '%' || @q::text || '%'
            OR NULLIF(TRIM($_payload->'user'->>'name'), '') ILIKE '%' || @q::text || '%'
            OR NULLIF(TRIM($_payload->'user'->>'phone'), '') ILIKE '%' || @q::text || '%'
            OR NULLIF(TRIM($_payload->'user'->>'username'), '') ILIKE '%' || @q::text || '%'
            OR platform ILIKE '%' || @q::text || '%'
            OR country ILIKE '%' || @q::text || '%'
          )
        GROUP BY install_id
        HAVING (@ct::timestamptz IS NULL OR (MAX(occurred_at), install_id) < (@ct::timestamptz, @cid::text))
        ORDER BY MAX(occurred_at) DESC, install_id DESC
        LIMIT @lim
      '''),
              parameters: {
                'pid': projectId,
                ...timeParams(w),
                'lim': limit,
                'q': qParam,
                'ct': cur?.at,
                'cid': cur?.id,
              },
            ));
    return rows
        .map((r) => {
              'installId': r[0],
              'firstSeenAt': (r[1] as DateTime).toUtc().toIso8601String(),
              'lastSeenAt': (r[2] as DateTime).toUtc().toIso8601String(),
              'eventCount': r[3],
              'errorCount': r[4],
              'crashCount': r[5],
              'sessionCount': r[6],
              'userCount': r[7],
              'guestEventCount': r[8],
              'deviceName': r[9],
              'platform': r[10],
              'appVersion': r[11],
              'environment': r[12],
              'country': r[13],
              'guestOnly': (r[7] as int) == 0 && (r[8] as int) > 0,
            })
        .toList();
  }

  Future<Map<String, dynamic>?> getDevice(String projectId, String installId,
      {int days = 30, TimeWindow? window}) async {
    final conn = await db.connect();
    final w = window ?? TimeWindow.lastDays(days.clamp(1, 90));
    final tp = timeParams(w);

    final stats = await conn.execute(
      Sql.named('''
        SELECT
          COUNT(*)::int,
          COUNT(*) FILTER (WHERE ${sqlIsErrorEvent()})::int,
          COUNT(*) FILTER (WHERE type = 'crash')::int,
          MIN(occurred_at),
          MAX(occurred_at),
          COUNT(DISTINCT session_id) FILTER (WHERE session_id IS NOT NULL)::int,
          COUNT(DISTINCT user_id) FILTER (WHERE ${identifiedUserSql()})::int,
          COUNT(*) FILTER (WHERE ${guestUserSql()})::int,
          MAX(COALESCE(NULLIF($_payload->'device'->>'deviceName', ''),
                       NULLIF($_payload->'device'->>'deviceModel', ''),
                       NULLIF($_payload->'device'->>'model', ''))),
          MAX(platform),
          MAX(app_version),
          MAX(environment),
          MAX(release),
          MAX(country),
          MAX(COALESCE(NULLIF($_payload->'device'->'geo'->>'locale', ''),
                       NULLIF($_payload->'device'->>'locale', '')))
        FROM events
        WHERE project_id = @pid AND $sqlHideSessionHeartbeat AND install_id = @iid
          AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
      '''),
      parameters: {'pid': projectId, 'iid': installId, ...tp},
    );
    if (stats.isEmpty || stats.first[0] == 0) return null;

    final users = await conn.execute(
      Sql.named('''
        SELECT user_id,
               MAX(NULLIF(TRIM($_payload->'user'->>'email'), '')) AS email,
               MAX(NULLIF(TRIM($_payload->'user'->>'name'), '')) AS display_name,
               MAX(NULLIF(TRIM($_payload->'user'->>'username'), '')) AS username,
               MIN(occurred_at) AS first_seen,
               MAX(occurred_at) AS last_seen,
               COUNT(*)::int
        FROM events
        WHERE project_id = @pid AND $sqlHideSessionHeartbeat AND install_id = @iid AND ${identifiedUserSql()}
          AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
        GROUP BY user_id
        ORDER BY MAX(occurred_at) DESC
      '''),
      parameters: {'pid': projectId, 'iid': installId, ...tp},
    );

    final recent = await conn.execute(
      Sql.named('''
        SELECT id, type, occurred_at, message, release, platform, environment, app_version,
               COALESCE(route, payload->'screen'->>'currentRoute') AS route,
               COALESCE($_payload->'device'->>'deviceName', $_payload->'device'->>'model') AS device_name,
               $_payload->'network'->>'url' AS network_url,
               payload->'network'->>'statusCode' AS status_code,
               payload->>'category' AS category,
               payload->>'level' AS level,
               user_id,
               install_id
        FROM events
        WHERE project_id = @pid AND $sqlHideSessionHeartbeat AND install_id = @iid
        ORDER BY occurred_at DESC LIMIT 20
      '''),
      parameters: {'pid': projectId, 'iid': installId},
    );

    final s = stats.first;
    final userCount = s[6] as int;
    final guestEvents = s[7] as int;
    return {
      'installId': installId,
      'deviceName': s[8],
      'platform': s[9],
      'appVersion': s[10],
      'environment': s[11],
      'release': s[12],
      'topCountry': s[13],
      'locale': s[14],
      'days': w.approximateDays,
      'eventCount': s[0],
      'errorCount': s[1],
      'crashCount': s[2],
      'firstSeenAt': (s[3] as DateTime).toUtc().toIso8601String(),
      'lastSeenAt': (s[4] as DateTime).toUtc().toIso8601String(),
      'sessionCount': s[5],
      'userCount': userCount,
      'guestEventCount': guestEvents,
      'guestOnly': userCount == 0 && guestEvents > 0,
      'users': users
          .map((r) => {
                'userId': r[0],
                'email': r[1],
                'displayName': r[2],
                'username': r[3],
                'firstSeenAt': (r[4] as DateTime).toUtc().toIso8601String(),
                'lastSeenAt': (r[5] as DateTime).toUtc().toIso8601String(),
                'eventCount': r[6],
              })
          .toList(),
      'recentEvents': recent.map((r) {
        final uid = r[14]?.toString();
        final iid = r[15]?.toString();
        return {
          'id': r[0],
          'type': r[1],
          'occurredAt': (r[2] as DateTime).toUtc().toIso8601String(),
          'message': r[3],
          'release': r[4],
          'platform': r[5],
          'environment': r[6],
          'appVersion': r[7],
          'route': r[8],
          'deviceName': r[9],
          'networkUrl': r[10],
          'statusCode': r[11]?.toString(),
          'category': r[12],
          'level': r[13],
          'isGuest': isGuestAppUser(userId: uid, installId: iid),
        };
      }).toList(),
    };
  }

  /// Network call counts per endpoint (`METHOD host/path`, query stripped, ids → `:id`)
  /// for calendar days [from]..[to] inclusive, midnight to midnight in [tz] (IANA name).
  /// A single day is bucketed hourly, longer ranges daily. Counts use `occurred_at`
  /// (when the call happened on the device), not when Scout received it.
  Future<Map<String, dynamic>> apiHits(
    String projectId, {
    required DateTime from,
    required DateTime to,
    String tz = 'UTC',
    String? endpoint,
  }) async {
    final promoted = (await db.ensureSchema()).networkColsReady;
    return db.timed(
      '3s',
      (conn) => rollupReads
          ? _apiHitsFromRollups(conn, projectId,
              from: from, to: to, tz: tz, endpoint: endpoint)
          : _apiHits(conn, projectId,
              from: from,
              to: to,
              tz: tz,
              endpoint: endpoint,
              promoted: promoted),
    );
  }

  Future<Map<String, dynamic>> _apiHitsFromRollups(
    Session conn,
    String projectId, {
    required DateTime from,
    required DateTime to,
    String tz = 'UTC',
    String? endpoint,
  }) async {
    String day(DateTime d) => d.toIso8601String().substring(0, 10);
    final hourly = day(from) == day(to);

    final bounds = await conn.execute(
      Sql.named('''
        SELECT z.tz, (@from::date)::timestamp AT TIME ZONE z.tz, (@to::date + 1)::timestamp AT TIME ZONE z.tz, p.settings
        FROM (SELECT COALESCE((SELECT name FROM pg_timezone_names WHERE name = @tz LIMIT 1), 'UTC') AS tz) z
        CROSS JOIN (SELECT settings FROM projects WHERE id = @pid) p
      '''),
      parameters: {
        'pid': projectId,
        'from': day(from),
        'to': day(to),
        'tz': tz
      },
    );
    if (bounds.isEmpty) throw ArgumentError('Project not found');
    final zone = bounds.first[0] as String;
    final since = (bounds.first[1] as DateTime).toUtc();
    final until = (bounds.first[2] as DateTime).toUtc();
    final settings = bounds.first[3] is Map
        ? Map<String, dynamic>.from(bounds.first[3] as Map)
        : <String, dynamic>{};

    final filter = parseApiEndpointFilter(endpoint);
    final params = {
      'pid': projectId,
      'since': since,
      'until': until,
      'method': filter?.method,
      'path': filter?.path
    };
    final hits = '''
      WITH filtered AS (
        SELECT device_hour, method, route AS path, calls, success, errors, expected,
               lat_lt100, lat_lt300, lat_lt1000, lat_lt3000, lat_gte3000
        FROM rollup_route_hour
        WHERE project_id = @pid
          AND device_hour >= date_trunc('hour', @since::timestamptz)
          AND device_hour < @until::timestamptz
          AND route <> ''
          AND (@method::text IS NULL OR method = @method::text)
          AND (@path::text IS NULL OR route = @path::text
               OR (left(@path::text, 1) = '/' AND right(route, length(@path::text)) = @path::text))
      )
    ''';

    final endpointRows = await conn.execute(
      Sql.named('''
        $hits
        SELECT method, path, SUM(calls)::int, SUM(success)::int, SUM(errors)::int, SUM(expected)::int,
               SUM(lat_lt100)::int, SUM(lat_lt300)::int, SUM(lat_lt1000)::int,
               SUM(lat_lt3000)::int, SUM(lat_gte3000)::int
        FROM filtered GROUP BY 1, 2 ORDER BY 5 DESC, 3 DESC, 2 LIMIT 100
      '''),
      parameters: params,
    );
    final unit = hourly ? 'hour' : 'day';
    final seriesRows = await conn.execute(
      Sql.named('''
        $hits
        SELECT to_char(gs, 'YYYY-MM-DD"T"HH24:MI:SS'), gs AT TIME ZONE @tz,
               COALESCE(c.hits, 0), COALESCE(c.ok, 0), COALESCE(c.err, 0), COALESCE(c.exp, 0)
        FROM generate_series((@from::date)::timestamp, (@to::date + 1)::timestamp - interval '1 $unit', interval '1 $unit') gs
        LEFT JOIN (
          SELECT date_trunc('$unit', device_hour AT TIME ZONE @tz) AS b,
                 SUM(calls)::int AS hits, SUM(success)::int AS ok, SUM(errors)::int AS err, SUM(expected)::int AS exp
          FROM filtered GROUP BY 1
        ) c ON c.b = gs
        WHERE gs AT TIME ZONE @tz <= now() OR c.hits IS NOT NULL
        ORDER BY gs
      '''),
      parameters: {...params, 'tz': zone, 'from': day(from), 'to': day(to)},
    );
    final series = [
      for (final r in seriesRows)
        {
          'date': r[0],
          'start': (r[1] as DateTime).toUtc().toIso8601String(),
          'events': r[2],
          'success': r[3],
          'errors': r[4],
          'expected': r[5],
        },
    ];
    int sum(String key) => series.fold(0, (s, p) => s + (p[key] as int));

    final sdk = ProjectRemoteConfig.fromSettings(settings).sdk.resolved();
    final retention = retentionFromSettings(settings);
    final routineCutoff =
        DateTime.now().toUtc().subtract(Duration(days: retention.routineDays));

    return {
      'range': {
        'from': day(from),
        'to': day(to),
        'tz': zone,
        'since': since.toIso8601String(),
        'until': until.toIso8601String(),
      },
      'bucket': unit,
      'coverage': {
        'networkLogScope': sdk.networkLogScope,
        'ignoredStatusCodes': sdk.networkIgnoreStatusCodes,
        if (retention.enabled && since.isBefore(routineCutoff)) ...{
          'retentionDays': retention.routineDays,
          'incompleteBefore': routineCutoff.toIso8601String(),
        },
      },
      if (filter != null)
        'endpoint': '${filter.method ?? ''} ${filter.path}'.trim(),
      'totals': {
        'hits': sum('events'),
        'success': sum('success'),
        'errors': sum('errors'),
        'expected': sum('expected'),
      },
      'endpoints': [
        for (final r in endpointRows)
          {
            'key': '${r[0]} ${r[1]}',
            'method': r[0],
            'path': r[1],
            'hits': r[2],
            'success': r[3],
            'errors': r[4],
            'expected': r[5],
            'p95Ms': _routeHistogramP95(
              lt100: r[6] as int? ?? 0,
              lt300: r[7] as int? ?? 0,
              lt1000: r[8] as int? ?? 0,
              lt3000: r[9] as int? ?? 0,
              gte3000: r[10] as int? ?? 0,
            ),
          },
      ],
      'series': series,
    };
  }

  Future<Map<String, dynamic>> _apiHits(
    Session conn,
    String projectId, {
    required DateTime from,
    required DateTime to,
    String tz = 'UTC',
    String? endpoint,
    required bool promoted,
  }) async {
    String day(DateTime d) => d.toIso8601String().substring(0, 10);
    final hourly = day(from) == day(to);

    final bounds = await conn.execute(
      Sql.named('''
        SELECT z.tz, (@from::date)::timestamp AT TIME ZONE z.tz, (@to::date + 1)::timestamp AT TIME ZONE z.tz, p.settings
        FROM (SELECT COALESCE((SELECT name FROM pg_timezone_names WHERE name = @tz LIMIT 1), 'UTC') AS tz) z
        CROSS JOIN (SELECT settings FROM projects WHERE id = @pid) p
      '''),
      parameters: {
        'pid': projectId,
        'from': day(from),
        'to': day(to),
        'tz': tz
      },
    );
    if (bounds.isEmpty) throw ArgumentError('Project not found');
    final zone = bounds.first[0] as String;
    final since = (bounds.first[1] as DateTime).toUtc();
    final until = (bounds.first[2] as DateTime).toUtc();
    final settings = bounds.first[3] is Map
        ? Map<String, dynamic>.from(bounds.first[3] as Map)
        : <String, dynamic>{};

    final filter = parseApiEndpointFilter(endpoint);
    final params = {
      'pid': projectId,
      'since': since,
      'until': until,
      'method': filter?.method,
      'path': filter?.path
    };
    const expectedSql =
        "COALESCE(payload->'network'->'readable'->>'faultKind', '') = 'expected'";
    final hits = '''
      WITH hits AS (
        SELECT occurred_at, ${sqlIsSuccessEvent()} AS ok, ${sqlIsErrorEvent()} AS err, $expectedSql AS exp,
               $sqlApiEndpointMethod AS method, ${promoted ? "COALESCE(NULLIF(route, ''), $sqlApiEndpointPath)" : sqlApiEndpointPath} AS path,
               NULLIF((payload->'network'->>'durationMs')::int, 0) AS duration_ms
        FROM events
        WHERE project_id = @pid AND type = 'network'
          AND occurred_at >= @since::timestamptz AND occurred_at < @until::timestamptz
      ), filtered AS (
        SELECT * FROM hits
        WHERE path <> ''
          AND (@method::text IS NULL OR method = @method::text)
          AND (@path::text IS NULL OR path = @path::text
               OR (left(@path::text, 1) = '/' AND right(path, length(@path::text)) = @path::text))
      )
    ''';

    final endpointRows = await conn.execute(
      Sql.named('''
        $hits
        SELECT method, path, COUNT(*)::int, COUNT(*) FILTER (WHERE ok)::int, COUNT(*) FILTER (WHERE err)::int,
               COUNT(*) FILTER (WHERE exp)::int,
               COALESCE(PERCENTILE_CONT(0.95) WITHIN GROUP (ORDER BY duration_ms) FILTER (WHERE duration_ms IS NOT NULL), 0)::int
        FROM filtered GROUP BY 1, 2 ORDER BY 5 DESC, 3 DESC, 2 LIMIT 100
      '''),
      parameters: params,
    );
    // Buckets are local wall-clock slots in the zone; future slots are dropped unless they hold
    // calls (device clocks up to 5 min ahead), so the series always sums to the exact total.
    final unit = hourly ? 'hour' : 'day';
    final seriesRows = await conn.execute(
      Sql.named('''
        $hits
        SELECT to_char(gs, 'YYYY-MM-DD"T"HH24:MI:SS'), gs AT TIME ZONE @tz,
               COALESCE(c.hits, 0), COALESCE(c.ok, 0), COALESCE(c.err, 0), COALESCE(c.exp, 0)
        FROM generate_series((@from::date)::timestamp, (@to::date + 1)::timestamp - interval '1 $unit', interval '1 $unit') gs
        LEFT JOIN (
          SELECT date_trunc('$unit', occurred_at AT TIME ZONE @tz) AS b, COUNT(*)::int AS hits,
                 COUNT(*) FILTER (WHERE ok)::int AS ok, COUNT(*) FILTER (WHERE err)::int AS err,
                 COUNT(*) FILTER (WHERE exp)::int AS exp
          FROM filtered GROUP BY 1
        ) c ON c.b = gs
        WHERE gs AT TIME ZONE @tz <= now() OR c.hits IS NOT NULL
        ORDER BY gs
      '''),
      parameters: {...params, 'tz': zone, 'from': day(from), 'to': day(to)},
    );
    final series = [
      for (final r in seriesRows)
        {
          'date': r[0],
          'start': (r[1] as DateTime).toUtc().toIso8601String(),
          'events': r[2],
          'success': r[3],
          'errors': r[4],
          'expected': r[5],
        },
    ];
    int sum(String key) => series.fold(0, (s, p) => s + (p[key] as int));

    final sdk = ProjectRemoteConfig.fromSettings(settings).sdk.resolved();
    final retention = retentionFromSettings(settings);
    final routineCutoff =
        DateTime.now().toUtc().subtract(Duration(days: retention.routineDays));

    return {
      'range': {
        'from': day(from),
        'to': day(to),
        'tz': zone,
        'since': since.toIso8601String(),
        'until': until.toIso8601String(),
      },
      'bucket': unit,
      'coverage': {
        'networkLogScope': sdk.networkLogScope,
        'ignoredStatusCodes': sdk.networkIgnoreStatusCodes,
        if (retention.enabled && since.isBefore(routineCutoff)) ...{
          'retentionDays': retention.routineDays,
          'incompleteBefore': routineCutoff.toIso8601String(),
        },
      },
      if (filter != null)
        'endpoint': '${filter.method ?? ''} ${filter.path}'.trim(),
      'totals': {
        'hits': sum('events'),
        'success': sum('success'),
        'errors': sum('errors'),
        'expected': sum('expected'),
      },
      'endpoints': [
        for (final r in endpointRows)
          {
            'key': '${r[0]} ${r[1]}',
            'method': r[0],
            'path': r[1],
            'hits': r[2],
            'success': r[3],
            'errors': r[4],
            'expected': r[5],
            'p95Ms': r[6] as int? ?? 0,
          },
      ],
      'series': series,
    };
  }
}

/// Approximate p95 from coarse latency buckets (upper-bound with linear interpolation).
/// Returns milliseconds; callers should label as estimate (`p95 ≈`).
int _routeHistogramP95({
  required int lt100,
  required int lt300,
  required int lt1000,
  required int lt3000,
  required int gte3000,
}) {
  final buckets = [
    (lt100, 0, 100),
    (lt300, 100, 300),
    (lt1000, 300, 1000),
    (lt3000, 1000, 3000),
    (gte3000, 3000, 10000),
  ];
  final total = buckets.fold<int>(0, (a, b) => a + b.$1);
  if (total <= 0) return 0;
  final need = total * 0.95;
  var seen = 0.0;
  for (final b in buckets) {
    final next = seen + b.$1;
    if (next >= need) {
      final inBucket = need - seen;
      final frac = b.$1 == 0 ? 1.0 : (inBucket / b.$1).clamp(0.0, 1.0);
      return (b.$2 + (b.$3 - b.$2) * frac).round();
    }
    seen = next;
  }
  return 10000; // open-ended top bucket → "> 10s" in UI
}

class _FrictionDetectCtx {
  const _FrictionDetectCtx({
    required this.slowThresholdMs,
    required this.expectedNetworkRules,
    required this.networkFaultOverrides,
    required this.latencyBaselines,
    required this.hubScreens,
    required this.ignoredEndpoints,
  });

  final int slowThresholdMs;
  final List<ExpectedNetworkResponse> expectedNetworkRules;
  final Map<int, NetworkFaultClass> networkFaultOverrides;
  final Map<String, EndpointLatencyBaseline> latencyBaselines;
  final Set<String> hubScreens;
  final Set<String> ignoredEndpoints;
}
