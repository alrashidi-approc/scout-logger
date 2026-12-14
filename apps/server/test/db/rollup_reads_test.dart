@Tags(['db'])
library;

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';
import 'package:scout_server/store/analytics_store.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:scout_server/util/dates.dart';
import 'package:scout_server/util/rollup_reads.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();
  final store = ScoutStore(db);
  final analytics = AnalyticsStore(db);
  final raw = ScoutStore(db, rollupReads: false);
  final rawAnalytics = AnalyticsStore(db, rollupReads: false);
  final now = DateTime.now().toUtc();
  var n = 0;

  Future<String> project() async {
    final id = 'rr${n++}';
    await (await db.connect()).execute(
      Sql.named('INSERT INTO projects (id, name, slug) VALUES (@id, @id, @id)'),
      parameters: {'id': id},
    );
    return id;
  }

  IngestEvent event(String type, int minutesAgo, Map<String, dynamic> payload) => IngestEvent(
        type: type,
        timestamp: now.subtract(Duration(minutes: minutesAgo)).toIso8601String(),
        payload: {
          'environment': 'production',
          'release': '1.0.0',
          'user': {'id': 'alice', 'sessionId': 's1'},
          'device': {'installId': 'i1', 'platform': 'ios', 'appVersion': '1.0.0', 'deviceName': 'iPhone'},
          ...payload,
        },
      );

  Future<void> ingest(String pid) => store.ingestBatch(
        projectId: pid,
        keyId: 'k',
        enrichment: const {},
        events: [
          event('session', 40, {'action': 'start'}),
          event('error', 30, {'message': 'boom', 'level': 'error'}),
          event('crash', 20, {'message': 'crash', 'level': 'fatal'}),
          event('network', 10, {
            'network': {'method': 'GET', 'url': 'https://api.test/orders', 'statusCode': 500, 'durationMs': 400},
          }),
          event('network', 8, {
            'network': {'method': 'GET', 'url': 'https://api.test/orders', 'statusCode': 200, 'durationMs': 80},
          }),
          event('log', 5, {'message': 'hi', 'level': 'info'}),
        ],
      );

  Future<void> dropRaw(String pid, {bool identity = false}) async {
    final conn = await db.connect();
    await conn.execute(Sql.named('DELETE FROM events WHERE project_id = @pid'), parameters: {'pid': pid});
    if (!identity) return;
    await conn.execute(Sql.named('DELETE FROM user_stats WHERE project_id = @pid'), parameters: {'pid': pid});
    await conn.execute(Sql.named('DELETE FROM device_stats WHERE project_id = @pid'), parameters: {'pid': pid});
  }

  final hour = TimeWindow(since: now.subtract(const Duration(hours: 1)).toIso8601String());
  final week = TimeWindow.lastDays(7);

  test('hourly overview/stats/insights still count after raw events are gone', () async {
    final pid = await project();
    await ingest(pid);
    final before = await store.projectOverview(pid, window: hour);
    expect(before['eventsToday'], greaterThan(0));
    await dropRaw(pid);

    final overview = await store.projectOverview(pid, window: hour);
    expect(overview['eventsToday'], before['eventsToday']);
    expect(overview['errorsToday'], before['errorsToday']);
    expect(overview['crashesToday'], 1);

    final stats = await analytics.projectStats(pid, window: hour);
    expect(stats['events'], before['eventsToday']);
    expect(stats['crashes'], 1);

    final insights = await analytics.dashboardInsights(pid, window: week);
    expect(insights['peakHourAvailable'], isTrue);
    expect(insights['peakHour'], isNotNull);
    expect(insights['hourlyActivity'], isNotEmpty);
    expect(insights['topFailingEndpoints'], isNotEmpty);

    final health = await store.sdkHealth(pid, window: week);
    expect(health['total'], before['eventsToday']);
    expect(health['byType'], isA<Map>());
  });

  test('facets, users, devices, api-hits and monitor counts survive raw-event delete', () async {
    final pid = await project();
    await ingest(pid);
    final facetsBefore = await store.eventFilterFacets(pid, window: week);
    expect(facetsBefore['environments'], contains('production'));
    final countsBefore = await store.incidentCounts(pid, minutes: 120);
    expect(countsBefore.errors, greaterThan(0));
    expect(countsBefore.crashes, 1);
    final hitsBefore = await analytics.apiHits(pid, from: now, to: now, tz: 'UTC');
    expect((hitsBefore['totals'] as Map)['hits'], 2);

    await dropRaw(pid, identity: true);

    final facets = await store.eventFilterFacets(pid, window: week);
    expect(facets['environments'], contains('production'));
    expect(facets['appVersions'], contains('1.0.0'));
    expect(facets['deviceNames'], contains('iPhone'));

    expect(await store.incidentCounts(pid, minutes: 120), countsBefore);
    final windowed = await store.windowedCounts(pid, windowMinutes: 15, lookback: 8);
    expect(windowed.errors.fold<int>(0, (a, b) => a + b), greaterThan(0));

    final hits = await analytics.apiHits(pid, from: now, to: now, tz: 'UTC');
    expect((hits['totals'] as Map)['hits'], 2);
    expect((hits['totals'] as Map)['errors'], 1);
    expect((hits['endpoints'] as List), isNotEmpty);

    final usersPid = await project();
    await ingest(usersPid);
    await dropRaw(usersPid);
    expect(await analytics.listUsers(usersPid, window: hour), isNotEmpty);
    expect(await analytics.listDevices(usersPid, window: hour), isNotEmpty);
  });

  test('ROLLUP_READS=false falls back to raw events', () async {
    final pid = await project();
    await ingest(pid);
    await dropRaw(pid);
    final overview = await raw.projectOverview(pid, window: hour);
    expect(overview['eventsToday'], 0);
    final stats = await rawAnalytics.projectStats(pid, window: hour);
    expect(stats['events'], 0);
  });

  test('listEvents keyset cursor pages without repeating ids', () async {
    final pid = await project();
    await ingest(pid);
    final first = await store.listEvents(pid, window: week, limit: 2, view: 'all');
    expect(first['hasMore'], isTrue);
    final cursor = first['nextCursor'] as String?;
    expect(cursor, isNotEmpty);
    final second = await store.listEvents(pid, window: week, limit: 2, view: 'all', cursor: cursor);
    final a = [for (final e in first['events'] as List) e['id']];
    final b = [for (final e in second['events'] as List) e['id']];
    expect(a.toSet().intersection(b.toSet()), isEmpty);
    expect(b, isNotEmpty);
  });

  test('grouped events keyset cursor pages without repeating group keys', () async {
    final pid = await project();
    await store.ingestBatch(
      projectId: pid,
      keyId: 'k',
      enrichment: const {},
      events: [
        for (var i = 0; i < 4; i++)
          event('error', 10 + i, {'message': 'group ${['alpha', 'bravo', 'charlie', 'delta'][i]}', 'level': 'error'}),
      ],
    );
    final first = await store.listEvents(pid, window: week, limit: 2, view: 'grouped');
    expect(first['hasMore'], isTrue);
    final cursor = first['nextCursor'] as String?;
    expect(cursor, isNotEmpty);
    final second = await store.listEvents(pid, window: week, limit: 2, view: 'grouped', cursor: cursor);
    final a = {for (final g in first['groups'] as List) g['key']};
    final b = {for (final g in second['groups'] as List) g['key']};
    expect(a.intersection(b), isEmpty);
    expect(b, isNotEmpty);
  });

  test('listSessions, listUsers and listDevices page with a keyset cursor', () async {
    final pid = await project();
    final now = DateTime.now().toUtc();
    await store.ingestBatch(
      projectId: pid,
      keyId: 'k',
      enrichment: const {},
      events: [
        for (var i = 0; i < 3; i++)
          IngestEvent(
            type: 'session',
            timestamp: now.subtract(Duration(minutes: i)).toIso8601String(),
            payload: {
              'action': 'start',
              'environment': 'production',
              'sessionId': 'sess-$i',
              'user': {'id': 'user-$i'},
              'device': {'installId': 'dev-$i', 'platform': 'ios', 'appVersion': '1.0.0'},
            },
          ),
      ],
    );
    final sessions = await analytics.listSessions(pid, window: week, limit: 2);
    expect(sessions, hasLength(2));
    final sessionCursor = '${sessions.last['lastSeenAt'] ?? sessions.last['startedAt']}|${sessions.last['id']}';
    final moreSessions = await analytics.listSessions(pid, window: week, limit: 2, cursor: sessionCursor);
    expect({for (final s in sessions) s['id']}.intersection({for (final s in moreSessions) s['id']}), isEmpty);

    final users = await analytics.listUsers(pid, window: week, limit: 2);
    expect(users, hasLength(2));
    final userCursor = '${users.last['lastSeenAt']}|${users.last['userId']}';
    final moreUsers = await analytics.listUsers(pid, window: week, limit: 2, cursor: userCursor);
    expect({for (final u in users) u['userId']}.intersection({for (final u in moreUsers) u['userId']}), isEmpty);

    final devices = await analytics.listDevices(pid, window: week, limit: 2);
    expect(devices, hasLength(2));
    final deviceCursor = '${devices.last['lastSeenAt']}|${devices.last['installId']}';
    final moreDevices = await analytics.listDevices(pid, window: week, limit: 2, cursor: deviceCursor);
    expect({for (final d in devices) d['installId']}.intersection({for (final d in moreDevices) d['installId']}), isEmpty);
  });

  test('rollup overview SQL does not seq-scan events', () async {
    final pid = await project();
    await ingest(pid);
    final plan = (await (await db.connect()).execute(
      Sql.named('EXPLAIN $overviewHourSql'),
      parameters: {'pid': pid, 'since': hour.since, 'until': hour.until},
    ))
        .map((r) => r[0].toString())
        .join('\n');
    expect(plan.toLowerCase(), isNot(contains('seq scan on events')));
    expect(plan.toLowerCase(), contains('rollup_project_hour'));
  });

  test('refreshIssueSignals still sees hourly volume after raw events are gone', () async {
    final pid = await project();
    await store.ingestBatch(
      projectId: pid,
      keyId: 'k',
      enrichment: const {},
      events: [
        for (var i = 0; i < 12; i++)
          event('error', 5, {
            'message': 'spiky',
            'level': 'error',
            'user': {'id': 'u$i'},
            'device': {'installId': 'd$i', 'platform': 'ios'},
          }),
      ],
    );
    await dropRaw(pid);
    await store.refreshIssueSignals();
    final issues = await store.listIssues(pid, lite: true);
    expect(issues.firstWhere((i) => i['title'] == 'spiky')['spike'], isTrue);
  });
}
