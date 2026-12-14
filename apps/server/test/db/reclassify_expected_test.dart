@Tags(['db'])
library;

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';
import 'package:scout_server/store/analytics_store.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();
  final store = ScoutStore(db);
  final analytics = AnalyticsStore(db);

  Future<String> newProject() async {
    final id = 'e${DateTime.now().microsecondsSinceEpoch}';
    await db.pool.execute(
      Sql.named('INSERT INTO projects (id, name, slug) VALUES (@id, @id, @id)'),
      parameters: {'id': id},
    );
    return id;
  }

  const path = '/EPAMobileAppServices/resources/empCardImageM';
  final now = DateTime.now().toUtc();

  IngestEvent call({
    required String url,
    int? status,
    String? errorType,
    int minutesAgo = 1,
  }) =>
      IngestEvent(
        type: 'network',
        timestamp: now.subtract(Duration(minutes: minutesAgo)).toIso8601String(),
        payload: {
          'environment': 'production',
          'network': {
            'method': 'POST',
            'url': url,
            if (status != null) 'statusCode': status,
            if (status != null) 'hasResponse': true,
            if (status == null) 'hasResponse': false,
            if (errorType != null) 'errorType': errorType,
            if (errorType != null) 'error': errorType,
          },
        },
      );

  Future<void> ingestAll(String pid, List<IngestEvent> events) async {
    for (var i = 0; i < events.length; i += 200) {
      final end = i + 200 > events.length ? events.length : i + 200;
      await store.ingestBatch(
        projectId: pid,
        keyId: 'k',
        enrichment: const {},
        events: events.sublist(i, end),
      );
    }
  }

  Future<int> count(String sql, String pid) async =>
      (await db.pool.execute(Sql.named(sql), parameters: {'pid': pid})).first[0] as int;

  Future<int> dailyErrors(String pid) async => count(
        'SELECT COALESCE(sum(errors), 0)::int FROM daily_stats WHERE project_id = @pid',
        pid,
      );

  test('rule outcomes 404+transport mark 404, timeout, and /:id/ variant expected; 500 stays an issue', () async {
    final pid = await newProject();
    await store.updateProjectSettings(pid, {
      'sdk': {
        'expectedNetworkResponses': [
          {
            'method': 'POST',
            'path': path,
            'outcomes': ['404', 'transport'],
            'label': 'Employee has no photo',
          },
        ],
      },
    });
    await store.lastReclassify;
    await ingestAll(pid, [
      call(url: 'https://h$path', status: 404),
      call(url: 'https://h$path', errorType: 'connectionTimeout'),
      call(url: 'https://h/123$path', status: 404),
      call(url: 'https://h$path', status: 500),
    ]);

    expect(await count('SELECT count(*)::int FROM events WHERE project_id = @pid AND is_error', pid), 1);
    expect(
      await count("SELECT count(*)::int FROM issues WHERE project_id = @pid AND type = 'network' AND status = 'open'", pid),
      1,
    );
    final hits = await analytics.apiHits(pid, from: now.subtract(const Duration(days: 1)), to: now.add(const Duration(days: 1)));
    expect((hits['totals'] as Map)['expected'], 3);
    expect((hits['totals'] as Map)['errors'], 1);
    var expectedOnRoute = 0;
    for (final e in (hits['endpoints'] as List).cast<Map>()) {
      if ('${e['path']}'.contains('empCardImageM')) expectedOnRoute += e['expected'] as int? ?? 0;
    }
    expect(expectedOnRoute, 3);
  });

  test('reclassify over 20k events ignores the old issue and fixes daily_stats.errors', () async {
    final pid = await newProject();
    final events = [
      for (var i = 0; i < 20000; i++)
        call(
          url: i.isEven ? 'https://h$path' : 'https://h/${i % 90 + 10}$path',
          status: i % 5 == 0 ? null : 404,
          errorType: i % 5 == 0 ? 'connectionTimeout' : null,
          minutesAgo: 1 + (i % 30),
        ),
    ];
    await ingestAll(pid, events);
    expect(
      await count("SELECT count(*)::int FROM issues WHERE project_id = @pid AND type = 'network' AND status = 'open'", pid),
      greaterThan(0),
    );
    expect(await dailyErrors(pid), 20000);

    await store.updateProjectSettings(pid, {
      'sdk': {
        'expectedNetworkResponses': [
          {
            'method': 'POST',
            'path': path,
            'outcomes': ['404', 'transport'],
            'label': 'Employee has no photo',
          },
        ],
      },
    });
    await store.lastReclassify;

    expect(await count('SELECT count(*)::int FROM events WHERE project_id = @pid AND is_error', pid), 0);
    expect(
      await count("SELECT count(*)::int FROM issues WHERE project_id = @pid AND type = 'network' AND status = 'open'", pid),
      0,
    );
    expect(await dailyErrors(pid), 0);

    final first = await store.reclassifyExpectedNetworkEvents(pid);
    final second = await store.reclassifyExpectedNetworkEvents(pid);
    expect(second, 0);
    expect(first, 0);
    expect(await dailyErrors(pid), 0);
    expect(await count('SELECT count(*)::int FROM events WHERE project_id = @pid AND issue_id IS NULL', pid), 20000);
  }, timeout: const Timeout(Duration(minutes: 8)));
}
