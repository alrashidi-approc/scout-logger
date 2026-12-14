import 'package:postgres/postgres.dart';

import '../db/scout_db.dart';
import '../store/problem_store.dart';
import '../util/route_health.dart';
import 'backtest.dart';
import 'detector.dart';
import 'endpoint_health.dart';
import 'issue_lifecycle.dart';
import 'rate_spike.dart';
import 'release_health.dart';
import 'traffic_drop.dart';

class DetectionRunner {
  DetectionRunner(this.db, {ProblemStore? problems}) : problems = problems ?? ProblemStore(db);

  final ScoutDb db;
  final ProblemStore problems;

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
    for (final d in detections) {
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
    return detections.length;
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
}
