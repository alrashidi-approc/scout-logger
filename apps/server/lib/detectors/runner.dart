import 'dart:io';

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';

import '../db/scout_db.dart';
import '../patterns/aggregate_evaluator.dart';
import '../patterns/capabilities.dart';
import '../patterns/episode_store.dart';
import '../patterns/journey_event.dart';
import '../patterns/pattern_catalog.dart';
import '../store/problem_store.dart';
import '../store/role_store.dart';
import '../util/issue_rules.dart';
import '../util/route_health.dart';
import 'backtest.dart';
import 'detector.dart';
import 'endpoint_health.dart';
import 'issue_lifecycle.dart';
import 'rate_spike.dart';
import 'release_health.dart';
import 'traffic_drop.dart';
import 'traffic_drop_groups.dart';

const _legacyPluginDetectors = {
  'rate_spike',
  'traffic_drop',
  'release_health',
  'issue_lifecycle',
  'endpoint_health',
};

class DetectionRunner {
  DetectionRunner(
    this.db, {
    ProblemStore? problems,
    this.patternsEnabled = false,
    EpisodeStore? episodes,
    List<PatternDef>? patterns,
  })  : problems = problems ?? ProblemStore(db),
        episodes = episodes ?? EpisodeStore(db),
        patterns = patterns ?? (patternsEnabled ? loadStarterPatterns() : const []),
        _patternsOverridden = patterns != null;

  final ScoutDb db;
  final ProblemStore problems;
  final bool patternsEnabled;
  final EpisodeStore episodes;
  final List<PatternDef> patterns;
  final bool _patternsOverridden;

  Future<int> runProject(String projectId, {DateTime? now}) async {
    final at = (now ?? DateTime.now()).toUtc();
    final settings = await _settings(projectId);
    final hours = await loadRollupHours(db, projectId, from: at.subtract(const Duration(days: 56)), to: at.add(const Duration(hours: 1)));
    final detections = <Detection>[
      ...detectRateSpikes(hours, now: at, minEvents: _int(settings, 'minEventsPerHour', 100), slices: await _slices(projectId, at)),
      ...detectTrafficDrop(
        hours,
        now: at,
        ingestHealthy: await _ingestHealthy(projectId, at),
        expectedFloor: _int(settings, 'trafficDropMinEvents', 200),
      ),
      ...detectReleaseHealth(await _releases(projectId, at), now: at, minSessions: _int(settings, 'releaseMinSessions', 300)),
      ...detectIssueLifecycle(await _issues(projectId, at), now: at),
      ...detectEndpointHealth(await _routes(projectId, at), minCalls: _int(settings, 'routeMinCalls', 50)),
    ];
    final patternsOn = patternsEnabled && (await db.ensureSchema()).patternsReady;
    for (final d in detections) {
      if (patternsOn && _legacyPluginDetectors.contains(d.detector)) continue;
      await problems.upsert(
        projectId: projectId,
        detector: d.detector,
        fingerprint: d.fingerprint,
        title: d.title,
        severity: d.severity,
        payload: d.payload,
        windowStart: d.windowStart,
        windowEnd: d.windowEnd,
      );
    }
    var n = detections.length;
    if (patternsOn) {
      n += await _runPatterns(projectId, at, detections);
    }
    return n;
  }

  Future<int> runAll({DateTime? now}) async {
    final conn = await db.connect();
    var n = 0;
    for (final row in await conn.execute('SELECT id FROM projects')) {
      n += await runProject(row[0] as String, now: now);
    }
    return n;
  }

  Future<Map<String, dynamic>> _settings(String projectId) async {
    final conn = await db.connect();
    final rows = await conn.execute(Sql.named('SELECT settings FROM projects WHERE id = @id'), parameters: {'id': projectId});
    final raw = rows.firstOrNull?[0];
    final settings = raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
    final det = settings['detection'];
    return det is Map ? Map<String, dynamic>.from(det) : settings;
  }

  int _int(Map<String, dynamic> settings, String key, int fallback) {
    final v = settings[key];
    return v is num ? v.toInt() : fallback;
  }

  Future<bool> _ingestHealthy(String projectId, DateTime now) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('''
        SELECT COALESCE(SUM(events), 0)::int
        FROM rollup_project_minute
        WHERE project_id = @pid AND receive_minute >= @since
      '''),
      parameters: {'pid': projectId, 'since': now.subtract(const Duration(minutes: 20))},
    );
    if ((rows.first[0] as int) > 0) return true;
    final fleet = await conn.execute(
      Sql.named('SELECT COALESCE(SUM(events), 0)::int FROM rollup_project_minute WHERE receive_minute >= @since'),
      parameters: {'since': now.subtract(const Duration(minutes: 20))},
    );
    if ((fleet.first[0] as int) > 0) return true;
    final hour = DateTime.utc(now.year, now.month, now.day, now.hour);
    final wroteHour = await conn.execute(
      Sql.named('SELECT 1 FROM rollup_project_hour WHERE project_id = @pid AND receive_hour = @hr LIMIT 1'),
      parameters: {'pid': projectId, 'hr': hour},
    );
    if (wroteHour.isNotEmpty) return true;
    final hours = await loadRollupHours(db, projectId, from: now.subtract(const Duration(days: 14)), to: now);
    return hours.every((h) => h.events == 0);
  }

  Future<Map<String, Map<String, int>>> _slices(String projectId, DateTime now) async {
    final conn = await db.connect();
    final hour = DateTime.utc(now.year, now.month, now.day, now.hour);
    final countries = await conn.execute(
      Sql.named('''
        SELECT country, SUM(errors)::int FROM rollup_project_hour
        WHERE project_id = @pid AND receive_hour = @hr AND country <> ''
        GROUP BY 1
      '''),
      parameters: {'pid': projectId, 'hr': hour},
    );
    final routes = await conn.execute(
      Sql.named('''
        SELECT route, SUM(errors)::int FROM rollup_route_hour
        WHERE project_id = @pid AND receive_hour = @hr
        GROUP BY 1
      '''),
      parameters: {'pid': projectId, 'hr': hour},
    );
    final day = DateTime.utc(now.year, now.month, now.day).toIso8601String().substring(0, 10);
    final releases = await conn.execute(
      Sql.named('''
        SELECT COALESCE(NULLIF(d.app_version, ''), 'unknown'), COALESCE(SUM(dd.error_count), 0)::int
        FROM device_daily_stats dd
        JOIN device_stats d ON d.project_id = dd.project_id AND d.install_id = dd.install_id
        WHERE dd.project_id = @pid AND dd.date = @day::date
        GROUP BY 1
      '''),
      parameters: {'pid': projectId, 'day': day},
    );
    final os = await conn.execute(
      Sql.named('''
        SELECT COALESCE(NULLIF(d.platform, ''), 'unknown'), COALESCE(SUM(dd.error_count), 0)::int
        FROM device_daily_stats dd
        JOIN device_stats d ON d.project_id = dd.project_id AND d.install_id = dd.install_id
        WHERE dd.project_id = @pid AND dd.date = @day::date
        GROUP BY 1
      '''),
      parameters: {'pid': projectId, 'day': day},
    );
    return {
      'country': {for (final r in countries) '${r[0]}': r[1] as int},
      'route': {for (final r in routes) '${r[0]}': r[1] as int},
      'release': {for (final r in releases) '${r[0]}': r[1] as int},
      'os': {for (final r in os) '${r[0]}': r[1] as int},
    };
  }

  Future<List<ReleaseHealth>> _releases(String projectId, DateTime now) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('''
        SELECT release, MIN(first_seen_at), SUM(event_count)::int, SUM(crash_count)::int
        FROM releases WHERE project_id = @pid
        GROUP BY release
        ORDER BY MIN(first_seen_at) DESC
        LIMIT 8
      '''),
      parameters: {'pid': projectId},
    );
    if (rows.isEmpty) return const [];
    final age = now.difference((rows.first[1] as DateTime).toUtc());
    final out = <ReleaseHealth>[];
    for (final r in rows) {
      final first = (r[1] as DateTime).toUtc();
      final until = first.add(age).isAfter(now) ? now : first.add(age);
      final fromDay = first.toIso8601String().substring(0, 10);
      final toDay = until.toIso8601String().substring(0, 10);
      final sessions = await conn.execute(
        Sql.named('''
          SELECT COUNT(*)::int FROM app_sessions
          WHERE project_id = @pid AND started_at >= @from AND started_at < @to
        '''),
        parameters: {'pid': projectId, 'from': first, 'to': until},
      );
      final installs = await conn.execute(
        Sql.named('''
          SELECT COUNT(DISTINCT d.install_id)::int,
                 COUNT(DISTINCT d.install_id) FILTER (WHERE COALESCE(dd.crash_count, 0) > 0)::int,
                 COALESCE(SUM(dd.crash_count), 0)::int
          FROM device_stats d
          LEFT JOIN device_daily_stats dd
            ON dd.project_id = d.project_id AND dd.install_id = d.install_id
           AND dd.date >= @fromDay::date AND dd.date <= @toDay::date
          WHERE d.project_id = @pid AND d.app_version = @rel
            AND d.last_seen_at >= @from AND d.first_seen_at < @to
        '''),
        parameters: {'pid': projectId, 'rel': r[0], 'from': first, 'to': until, 'fromDay': fromDay, 'toDay': toDay},
      );
      final sessionN = sessions.first[0] as int;
      final crashEvents = installs.first[2] as int;
      out.add(ReleaseHealth(
        release: r[0] as String,
        firstSeen: first,
        sessions: sessionN,
        crashedSessions: crashEvents > sessionN ? sessionN : crashEvents,
        installs: installs.first[0] as int,
        crashedInstalls: installs.first[1] as int,
      ));
    }
    return out;
  }

  Future<List<IssueLifecycle>> _issues(String projectId, DateTime now) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('''
        SELECT i.id, i.fingerprint, i.title, i.status, i.first_seen_at, i.last_seen_at,
               i.resolved_at, i.resolved_in_release, i.first_release, i.last_release,
               COUNT(a.actor_hash) FILTER (WHERE a.first_seen_at >= @d1)::int,
               COUNT(a.actor_hash) FILTER (WHERE a.first_seen_at >= @d2 AND a.first_seen_at < @d1)::int
        FROM issues i
        LEFT JOIN issue_actors a ON a.issue_id = i.id
        WHERE i.project_id = @pid AND i.last_seen_at >= @since
        GROUP BY i.id
      '''),
      parameters: {
        'pid': projectId,
        'since': now.subtract(const Duration(days: 8)),
        'd1': now.subtract(const Duration(hours: 24)),
        'd2': now.subtract(const Duration(hours: 48)),
      },
    );
    return [
      for (final r in rows)
        IssueLifecycle(
          issueId: r[0] as String,
          fingerprint: r[1] as String,
          title: r[2] as String,
          status: r[3] as String,
          firstSeenAt: (r[4] as DateTime).toUtc(),
          lastSeenAt: (r[5] as DateTime).toUtc(),
          resolvedAt: r[6] is DateTime ? (r[6] as DateTime).toUtc() : null,
          resolvedInRelease: r[7] as String?,
          firstRelease: r[8] as String?,
          lastRelease: r[9] as String?,
          actors24h: r[10] as int,
          actorsPrev24h: r[11] as int,
        ),
    ];
  }

  Future<List<RouteHourHealth>> _routes(String projectId, DateTime now) async {
    final conn = await db.connect();
    final hour = DateTime.utc(now.year, now.month, now.day, now.hour);
    final rows = await conn.execute(
      Sql.named('''
        SELECT method, route,
               SUM(calls)::int, SUM(errors)::int, SUM(success)::int,
               SUM(lat_lt100)::int, SUM(lat_lt300)::int, SUM(lat_lt1000)::int, SUM(lat_lt3000)::int, SUM(lat_gte3000)::int
        FROM rollup_route_hour
        WHERE project_id = @pid AND receive_hour = @hr
        GROUP BY 1, 2
      '''),
      parameters: {'pid': projectId, 'hr': hour},
    );
    final baseline = await conn.execute(
      Sql.named('''
        SELECT method, route, SUM(lat_lt100)::int, SUM(lat_lt300)::int, SUM(lat_lt1000)::int, SUM(lat_lt3000)::int, SUM(lat_gte3000)::int,
               SUM(calls)::int, SUM(success)::int
        FROM rollup_route_hour
        WHERE project_id = @pid AND receive_hour >= @from AND receive_hour < @hr
        GROUP BY 1, 2
      '''),
      parameters: {'pid': projectId, 'from': hour.subtract(const Duration(days: 14)), 'hr': hour},
    );
    final base = {
      for (final r in baseline) '${r[0]}|${r[1]}': r,
    };
    final countries = await conn.execute(
      Sql.named('''
        SELECT DISTINCT country FROM rollup_project_hour
        WHERE project_id = @pid AND receive_hour = @hr AND country <> ''
      '''),
      parameters: {'pid': projectId, 'hr': hour},
    );
    final countrySet = {for (final r in countries) '${r[0]}'};
    return [
      for (final r in rows)
        () {
          final key = '${r[0]}|${r[1]}';
          final b = base[key];
          final p95 = histogramP95(
            lt100: r[5] as int,
            lt300: r[6] as int,
            lt1000: r[7] as int,
            lt3000: r[8] as int,
            gte3000: r[9] as int,
          );
          final baseP95 = b == null
              ? p95
              : histogramP95(
                  lt100: b[2] as int,
                  lt300: b[3] as int,
                  lt1000: b[4] as int,
                  lt3000: b[5] as int,
                  gte3000: b[6] as int,
                );
          final calls = r[2] as int;
          final success = r[4] as int;
          final beforeCalls = b == null ? 0 : b[7] as int;
          final beforeSuccess = b == null ? 0 : b[8] as int;
          final verdict = routeHealthVerdict(
            failures: r[3] as int,
            installs: calls,
            networks: const {'wifi'},
            countries: countrySet,
            successBefore: beforeCalls == 0 ? 1 : beforeSuccess / beforeCalls,
            successAfter: calls == 0 ? 1 : success / calls,
            minInstalls: 20,
          );
          return RouteHourHealth(
            method: r[0] as String,
            route: r[1] as String,
            hour: hour,
            calls: calls,
            errors: r[3] as int,
            p95Ms: p95,
            baselineP95Ms: baseP95,
            verdict: verdict.verdict,
          );
        }(),
    ];
  }

  Future<int> _runPatterns(String projectId, DateTime at, List<Detection> legacy) async {
    var written = 0;
    try {
      final ctx = await _patternContext(projectId);
      final coldStart = await _coldStart(projectId, at);
      final caps = await _loadCaps(projectId);
      final active = _patternsOverridden ? patterns : await loadEffectivePatterns(db, projectId);
      for (final pattern in active) {
        if (pattern.status == 'disabled' || pattern.status == 'candidate' || !patternRunnable(pattern, caps)) continue;
        try {
          final found = await db.timed('5s', (session) => _evalPattern(session, projectId, pattern, at, ctx, coldStart, legacy));
          final firing = {for (final d in found) d.fingerprint};
          for (final d in found) {
            await episodes.apply(projectId: projectId, pattern: pattern, detection: d, now: at);
            written++;
          }
          await episodes.markClears(projectId: projectId, pattern: pattern, firingKeys: firing, now: at);
        } catch (e) {
          stderr.writeln('pattern ${pattern.id} skipped: $e');
        }
      }
      await episodes.applySupersedes(projectId: projectId, patterns: patterns);
      await episodes.resolveStaleTrafficDrop(projectId: projectId, now: at);
      await episodes.resolveExpected(projectId: projectId, now: at);
    } catch (e, st) {
      stderr.writeln('pattern runner: $e\n$st');
    }
    return written;
  }

  Future<List<Detection>> _evalPattern(
    Session session,
    String projectId,
    PatternDef pattern,
    DateTime at,
    JourneyContext ctx,
    bool coldStart,
    List<Detection> legacy,
  ) async {
    if (pattern.id == 'traffic_drop' && !await _ingestHealthy(projectId, at)) return const [];
    if (pattern.kind == 'plugin') {
      return [
        for (final d in legacy)
          if (d.detector == pattern.plugin || (pattern.plugin == 'release_health' && d.detector == 'release_health'))
            Detection(
              detector: pattern.id,
              fingerprint: d.fingerprint,
              title: d.title,
              severity: d.severity,
              windowStart: d.windowStart,
              windowEnd: d.windowEnd,
              payload: {...d.payload, 'patternId': pattern.id, 'learning': coldStart},
            ),
      ];
    }
    if (pattern.family == 'journey') {
      return evaluateJourneyFindings(
        pattern: pattern,
        input: AggregateInput(now: at, coldStart: coldStart, groups: await _journeyGroups(session, projectId, pattern, at)),
        ctx: ctx,
      );
    }
    final settings = await _settings(projectId);
    final minEvents = _int(settings, 'trafficDropMinEvents', 200);
    return evaluateAggregate(
      pattern,
      AggregateInput(
        now: at,
        coldStart: coldStart,
        groups: await _aggregateGroups(session, projectId, pattern, at, ctx: ctx, minEvents: minEvents),
        countMinBaseline: pattern.id == 'traffic_drop' ? minEvents : 50,
      ),
      ctx,
    );
  }

  Future<List<AggregateGroup>> _aggregateGroups(
    Session conn,
    String projectId,
    PatternDef pattern,
    DateTime at, {
    JourneyContext? ctx,
    int minEvents = 200,
  }) async {
    final table = pattern.source['table']?.toString() ?? '';
    final hour = DateTime.utc(at.year, at.month, at.day, at.hour);
    if (table == 'route_hour') {
      final rows = await conn.execute(
        Sql.named('''
          SELECT method, route,
                 COALESCE(SUM(calls),0)::int, COALESCE(SUM(errors),0)::int, COALESCE(SUM(expected),0)::int,
                 COALESCE(SUM(lat_lt100),0)::int, COALESCE(SUM(lat_lt300),0)::int, COALESCE(SUM(lat_lt1000),0)::int,
                 COALESCE(SUM(lat_lt3000),0)::int, COALESCE(SUM(lat_gte3000),0)::int
          FROM rollup_route_hour
          WHERE project_id = @pid AND receive_hour = @hr
          GROUP BY 1, 2
        '''),
        parameters: {'pid': projectId, 'hr': hour},
      );
      final base = await conn.execute(
        Sql.named('''
          SELECT method, route,
                 COALESCE(SUM(calls),0)::int, COALESCE(SUM(errors),0)::int, COALESCE(SUM(expected),0)::int,
                 COALESCE(SUM(lat_lt100),0)::int, COALESCE(SUM(lat_lt300),0)::int, COALESCE(SUM(lat_lt1000),0)::int,
                 COALESCE(SUM(lat_lt3000),0)::int, COALESCE(SUM(lat_gte3000),0)::int
          FROM rollup_route_hour
          WHERE project_id = @pid AND receive_hour >= @from AND receive_hour < @hr
          GROUP BY 1, 2
        '''),
        parameters: {'pid': projectId, 'from': hour.subtract(const Duration(days: 14)), 'hr': hour},
      );
      final groupByRole = (pattern.source['groupBy'] is List && (pattern.source['groupBy'] as List).contains('role')) ||
          pattern.groupBy.contains('role');
      if (groupByRole) {
        final roles = await loadConfirmedRoles(conn, projectId);
        final routeRole = <String, String>{
          for (final e in roles.endpoints.entries)
            for (final route in e.value) route: e.key,
        };
        final buckets = <String, List<int>>{};
        final baseBuckets = <String, List<int>>{};
        void add(Map<String, List<int>> into, ResultRow r) {
          final role = routeRole[r[1] as String];
          if (role == null) return;
          final cur = into.putIfAbsent(role, () => List<int>.filled(8, 0));
          for (var i = 0; i < 8; i++) {
            cur[i] += r[i + 2] as int;
          }
        }

        for (final r in rows) {
          add(buckets, r);
        }
        for (final r in base) {
          add(baseBuckets, r);
        }
        return [
          for (final e in buckets.entries)
            () {
              final cur = e.value;
              final b = baseBuckets[e.key];
              final calls = cur[0];
              final expected = cur[2];
              final den = (calls - expected).clamp(0, calls);
              final bCalls = b == null ? 0 : b[0];
              final bExp = b == null ? 0 : b[2];
              return AggregateGroup(
                scope: {'role': e.key},
                numerator: cur[1],
                denominator: den == 0 ? calls : den,
                baselineNumerator: b == null ? 0 : b[1],
                baselineDenominator: (bCalls - bExp).clamp(0, bCalls),
                metric: histogramP95(
                  lt100: cur[3],
                  lt300: cur[4],
                  lt1000: cur[5],
                  lt3000: cur[6],
                  gte3000: cur[7],
                ).toDouble(),
                baselineMetric: b == null
                    ? 0.0
                    : histogramP95(
                        lt100: b[3],
                        lt300: b[4],
                        lt1000: b[5],
                        lt3000: b[6],
                        gte3000: b[7],
                      ).toDouble(),
              );
            }(),
        ];
      }
      final baseline = {for (final r in base) '${r[0]}|${r[1]}': r};
      return [
        for (final r in rows)
          if (!_routeExpectedNow(ctx, r[0] as String, r[1] as String))
          () {
            final calls = r[2] as int;
            final expected = r[4] as int;
            final den = (calls - expected).clamp(0, calls);
            final b = baseline['${r[0]}|${r[1]}'];
            final bCalls = b == null ? 0 : b[2] as int;
            final bExp = b == null ? 0 : b[4] as int;
            final p95 = histogramP95(
              lt100: r[5] as int,
              lt300: r[6] as int,
              lt1000: r[7] as int,
              lt3000: r[8] as int,
              gte3000: r[9] as int,
            ).toDouble();
            final bP95 = b == null
                ? 0.0
                : histogramP95(
                    lt100: b[5] as int,
                    lt300: b[6] as int,
                    lt1000: b[7] as int,
                    lt3000: b[8] as int,
                    gte3000: b[9] as int,
                  ).toDouble();
            return AggregateGroup(
              scope: {'method': r[0] as String, 'route': r[1] as String},
              numerator: r[3] as int,
              denominator: den == 0 ? calls : den,
              baselineNumerator: b == null ? 0 : b[3] as int,
              baselineDenominator: (bCalls - bExp).clamp(0, bCalls),
              metric: p95,
              baselineMetric: bP95,
            );
          }(),
      ];
    }
    if (table == 'project_hour' || table == 'project_minute') {
      final groupCountry = pattern.source['groupBy'] is List && (pattern.source['groupBy'] as List).contains('country');
      final rows = await conn.execute(
        Sql.named('''
          SELECT ${groupCountry ? 'country' : "''"},
                 COALESCE(SUM(events),0)::int, COALESCE(SUM(errors),0)::int
          FROM rollup_project_hour
          WHERE project_id = @pid AND receive_hour = @hr
          GROUP BY 1
        '''),
        parameters: {'pid': projectId, 'hr': hour},
      );
      final base = await conn.execute(
        Sql.named('''
          SELECT ${groupCountry ? 'country' : "''"},
                 COALESCE(SUM(events),0)::int, COALESCE(SUM(errors),0)::int
          FROM rollup_project_hour
          WHERE project_id = @pid AND receive_hour >= @from AND receive_hour < @hr
          GROUP BY 1
        '''),
        parameters: {'pid': projectId, 'from': hour.subtract(const Duration(days: 14)), 'hr': hour},
      );
      if (pattern.kind == 'aggregate.count') {
        final last = hour.subtract(const Duration(hours: 1));
        final eventsByHour = await loadProjectHourEvents(
          conn,
          projectId,
          from: last.subtract(trafficDropLookback),
          until: hour,
        );
        return trafficDropCountGroups(now: at, eventsByHour: eventsByHour, minBaseline: minEvents);
      }
      final expectedNow = await _expectedRouteErrors(conn, projectId, hour, ctx);
      final expectedBase = await _expectedRouteErrors(
        conn,
        projectId,
        hour,
        ctx,
        from: hour.subtract(const Duration(days: 14)),
        until: hour,
      );
      final baseline = {for (final r in base) '${r[0]}': r};
      return [
        for (final r in rows)
          () {
            final events = r[1] as int;
            var errors = r[2] as int;
            if (pattern.source['numerator'] == 'errors') {
              errors = (errors - expectedNow).clamp(0, errors);
            }
            final b = baseline['${r[0]}'];
            var bErrors = b == null ? 0 : b[2] as int;
            if (pattern.source['numerator'] == 'errors') {
              bErrors = (bErrors - expectedBase).clamp(0, bErrors);
            }
            return AggregateGroup(
              scope: groupCountry ? {'country': '${r[0]}'} : const {},
              numerator: pattern.source['numerator'] == 'errors' ? errors : events,
              denominator: events,
              baselineNumerator: b == null ? 0 : (pattern.source['numerator'] == 'errors' ? bErrors : b[1] as int),
              baselineDenominator: b == null ? 0 : b[1] as int,
            );
          }(),
      ];
    }
    if (table == 'issue_hour') {
      final rows = await conn.execute(
        Sql.named('''
          SELECT i.id, COALESCE(SUM(h.events),0)::int, i.status, i.first_seen_at, i.priority_reasons
          FROM issues i
          JOIN rollup_issue_hour h ON h.issue_id = i.id
          WHERE i.project_id = @pid AND h.receive_hour = @hr
          GROUP BY i.id, i.status, i.first_seen_at, i.priority_reasons
        '''),
        parameters: {'pid': projectId, 'hr': hour},
      );
      return [
        for (final r in rows)
          if (r[2] != 'ignored' &&
              !(r[4] is List && (r[4] as List).map((e) => e.toString()).contains('expected')) &&
              r[3] is DateTime &&
              at.difference((r[3] as DateTime).toUtc()) <= const Duration(hours: 1))
            AggregateGroup(
              scope: {'issue': r[0] as String},
              numerator: r[1] as int,
              denominator: r[1] as int,
              sessions: r[1] as int,
            ),
      ];
    }
    return const [];
  }

  Future<List<AggregateGroup>> _journeyGroups(Session conn, String projectId, PatternDef pattern, DateTime at) async {
    final window = pattern.windows.isEmpty ? '1h' : pattern.windows.first;
    final from = at.subtract(window.endsWith('h') ? Duration(hours: int.tryParse(window.substring(0, window.length - 1)) ?? 1) : const Duration(hours: 1));
    final hits = await conn.execute(
      Sql.named('''
        SELECT session_id, payload, occurred_at, received_at
        FROM pattern_session_hits
        WHERE project_id = @pid AND pattern_id = @pat
          AND received_at >= @from AND received_at < @to
      '''),
      parameters: {'pid': projectId, 'pat': pattern.id, 'from': from, 'to': at.add(const Duration(minutes: 1))},
    );
    final exposureRows = await conn.execute(
      Sql.named('''
        SELECT count(*)::int FROM app_sessions
        WHERE project_id = @pid
          AND started_at < @to
          AND COALESCE(ended_at, last_seen_at, started_at) >= @from
      '''),
      parameters: {'pid': projectId, 'from': from, 'to': at.add(const Duration(minutes: 1))},
    );
    final exposure = exposureRows.first[0] as int;
    final grouped = <String, ({Set<String> sessions, Map<String, String> scope, List<String> examples})>{};
    for (final r in hits) {
      final occurred = (r[2] as DateTime).toUtc();
      final received = (r[3] as DateTime).toUtc();
      if (received.difference(occurred) > const Duration(minutes: 30)) continue;
      final payload = r[1] is Map ? Map<String, dynamic>.from(r[1] as Map) : <String, dynamic>{};
      final scopeRaw = payload['scope'] is Map ? Map<String, dynamic>.from(payload['scope'] as Map) : <String, dynamic>{};
      final scope = {for (final e in scopeRaw.entries) e.key.toString(): e.value.toString()};
      final key = scope.values.join('|');
      final prev = grouped[key];
      final examples = [
        ...?prev?.examples,
        if (payload['examples'] is List) ...[for (final id in payload['examples'] as List) id.toString()],
      ];
      grouped[key] = (
        sessions: {...?prev?.sessions, r[0] as String},
        scope: scope,
        examples: examples.take(3).toList(),
      );
    }
    return [
      for (final g in grouped.values)
        AggregateGroup(
          scope: g.scope,
          numerator: g.sessions.length,
          denominator: exposure,
          sessions: g.sessions.length,
          baselineNumerator: 0,
          baselineDenominator: exposure,
          examples: g.examples,
        ),
    ];
  }

  bool _routeExpectedNow(JourneyContext? ctx, String method, String route) {
    if (ctx == null) return false;
    return isExpectedByProject(
          rules: ctx.expected,
          ignoredEndpoints: ctx.ignoredEndpoints,
          ignoredStatusCodes: ctx.ignoredStatusCodes,
          faultOverrides: ctx.faultOverrides,
          method: method,
          url: route,
          storedRoute: route,
        ) ||
        routeCoveredByExpectedRules(rules: ctx.expected, method: method, route: route);
  }

  Future<int> _expectedRouteErrors(
    Session conn,
    String projectId,
    DateTime hour,
    JourneyContext? ctx, {
    DateTime? from,
    DateTime? until,
  }) async {
    if (ctx == null) return 0;
    final rows = await conn.execute(
      Sql.named('''
        SELECT method, route, COALESCE(SUM(errors),0)::int
        FROM rollup_route_hour
        WHERE project_id = @pid
          AND receive_hour >= @from AND receive_hour < @until
        GROUP BY 1, 2
      '''),
      parameters: {
        'pid': projectId,
        'from': from ?? hour,
        'until': until ?? hour.add(const Duration(hours: 1)),
      },
    );
    var n = 0;
    for (final r in rows) {
      if (_routeExpectedNow(ctx, r[0] as String, r[1] as String)) n += r[2] as int;
    }
    return n;
  }

  Future<bool> _coldStart(String projectId, DateTime at) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('SELECT MIN(receive_hour) FROM rollup_route_hour WHERE project_id = @pid'),
      parameters: {'pid': projectId},
    );
    final first = rows.firstOrNull?[0];
    var cold = true;
    if (first is DateTime) {
      cold = at.difference(first.toUtc()) < const Duration(days: 7);
    } else {
      final hours = await conn.execute(
        Sql.named('SELECT MIN(receive_hour) FROM rollup_project_hour WHERE project_id = @pid'),
        parameters: {'pid': projectId},
      );
      final h = hours.firstOrNull?[0];
      if (h is DateTime) cold = at.difference(h.toUtc()) < const Duration(days: 7);
    }
    if (!cold) return false;
    try {
      final baselines = await conn.execute(
        Sql.named('SELECT 1 FROM pattern_baselines WHERE project_id = @pid AND n >= 7 LIMIT 1'),
        parameters: {'pid': projectId},
      );
      if (baselines.isNotEmpty) return false;
    } catch (_) {}
    return true;
  }

  Future<JourneyContext> _patternContext(String projectId) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('SELECT settings FROM projects WHERE id = @id'),
      parameters: {'id': projectId},
    );
    final settings = rows.firstOrNull?[0] is Map ? Map<String, dynamic>.from(rows.first[0] as Map) : <String, dynamic>{};
    final sdk = ProjectSdkConfig.fromJson(settings['sdk'] is Map ? Map<String, dynamic>.from(settings['sdk'] as Map) : null);
    final patternsCfg = settings['patterns'] is Map ? Map<String, dynamic>.from(settings['patterns'] as Map) : <String, dynamic>{};
    final ignored = await conn.execute(
      Sql.named("SELECT id FROM issues WHERE project_id = @pid AND status = 'ignored'"),
      parameters: {'pid': projectId},
    );
    final roles = await loadConfirmedRoles(conn, projectId);
    final ignores = journeyIgnoresFromSettings(settings);
    return JourneyContext(
      expected: sdk.expectedNetworkRules,
      faultOverrides: sdk.networkFaultOverrides,
      issueRules: IssueRules.fromSettings(settings),
      ignoredIssueIds: {for (final r in ignored) r[0] as String},
      criticalScreens: [
        for (final s in (patternsCfg['criticalScreens'] is List ? patternsCfg['criticalScreens'] as List : const []))
          normalizeScreenKey(s.toString()),
      ],
      slowThresholdMs: 3000,
      roleScreens: roles.screens,
      roleEndpoints: roles.endpoints,
      ignoredEndpoints: ignores.endpoints,
      ignoredStatusCodes: ignores.statusCodes,
    );
  }

  Future<Map<String, bool>> _loadCaps(String projectId) async {
    final conn = await db.connect();
    try {
      final rows = await conn.execute(
        Sql.named('SELECT caps FROM project_capabilities WHERE project_id = @pid'),
        parameters: {'pid': projectId},
      );
      if (rows.isEmpty || rows.first[0] is! Map) return const {};
      return {for (final e in (rows.first[0] as Map).entries) e.key.toString(): e.value == true};
    } catch (_) {
      return const {};
    }
  }
}
