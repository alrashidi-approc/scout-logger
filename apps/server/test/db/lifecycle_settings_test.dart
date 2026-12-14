@Tags(['db'])
library;

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();
  final store = ScoutStore(db);

  Future<String> newProject() async {
    final id = 's16${DateTime.now().microsecondsSinceEpoch}';
    await db.pool.execute(
      Sql.named('INSERT INTO projects (id, name, slug) VALUES (@id, @id, @id)'),
      parameters: {'id': id},
    );
    return id;
  }

  Future<Result> sql(String q, String pid, [Map<String, Object?> extra = const {}]) =>
      db.pool.execute(Sql.named(q), parameters: {'pid': pid, ...extra});

  Future<int> count(String q, String pid) async => (await sql(q, pid)).first[0] as int;

  Future<Map<String, Object?>> issue(String pid, String title) async {
    final rows = await sql(
      'SELECT id, status, resolved_at, regressed_at FROM issues WHERE project_id = @pid AND title = @t',
      pid,
      {'t': title},
    );
    expect(rows, isNotEmpty, reason: 'missing issue $title');
    final r = rows.first;
    return {'id': r[0], 'status': r[1], 'resolvedAt': r[2], 'regressedAt': r[3]};
  }

  IngestEvent error(
    String message, {
    DateTime? at,
    String release = '2.0.0',
  }) =>
      IngestEvent(
        type: 'error',
        timestamp: (at ?? DateTime.now().toUtc()).toIso8601String(),
        payload: {
          'message': message,
          'level': 'error',
          'environment': 'production',
          'release': release,
        },
      );

  IngestEvent http(String path, int status) => IngestEvent(
        type: 'network',
        timestamp: DateTime.now().toUtc().toIso8601String(),
        payload: {
          'environment': 'production',
          'release': '2.0.0',
          'network': {
            'method': 'GET',
            'url': 'https://api.example.com$path',
            'statusCode': status,
            'hasResponse': true,
          },
        },
      );

  Future<void> ingest(String pid, List<IngestEvent> events) =>
      store.ingestBatch(projectId: pid, keyId: 'k', events: events, enrichment: const {});

  test('(a) late event after resolve does not reopen', () async {
    final pid = await newProject();
    await ingest(pid, [error('late-one')]);
    final id = (await issue(pid, 'late-one'))['id'] as String;
    await store.updateIssueStatus(pid, id, 'resolved');
    final resolvedAt = (await issue(pid, 'late-one'))['resolvedAt'] as DateTime;
    await ingest(pid, [error('late-one', at: resolvedAt.toUtc().subtract(const Duration(hours: 2)))]);
    final row = await issue(pid, 'late-one');
    expect(row['status'], 'resolved');
    expect(row['regressedAt'], isNull);
  });

  test('(a) older release after resolve does not reopen', () async {
    final pid = await newProject();
    await ingest(pid, [error('old-rel', release: '1.0.0')]);
    await ingest(pid, [error('old-rel', release: '2.0.0')]);
    final id = (await issue(pid, 'old-rel'))['id'] as String;
    await store.updateIssueStatus(pid, id, 'resolved');
    await ingest(pid, [error('old-rel', release: '1.0.0')]);
    final row = await issue(pid, 'old-rel');
    expect(row['status'], 'resolved');
    expect(row['regressedAt'], isNull);
  });

  test('(a) newer event on the current release reopens as a regression', () async {
    final pid = await newProject();
    await ingest(pid, [error('again', release: '2.0.0')]);
    final id = (await issue(pid, 'again'))['id'] as String;
    await store.updateIssueStatus(pid, id, 'resolved');
    await ingest(pid, [error('again', release: '2.0.0')]);
    final row = await issue(pid, 'again');
    expect(row['status'], 'open');
    expect(row['regressedAt'], isNotNull);
  });

  test('(b) quiet auto-resolve uses received time, not device last_seen', () async {
    final pid = await newProject();
    await store.updateProjectSettings(pid, {
      'issueRules': {'autoResolveQuietDays': 7},
    });
    await ingest(pid, [error('offline')]);
    await sql('''
      UPDATE issues SET first_seen_at = now() - interval '10 days', last_seen_at = now() - interval '10 days'
      WHERE project_id = @pid AND title = 'offline'
    ''', pid);
    await sql('''
      UPDATE events SET occurred_at = now() - interval '10 days'
      WHERE project_id = @pid
    ''', pid);
    await store.refreshIssueSignals();
    expect((await issue(pid, 'offline'))['status'], 'open');

    await sql('''
      UPDATE events SET created_at = now() - interval '10 days', received_at = now() - interval '10 days'
      WHERE project_id = @pid
    ''', pid);
    await sql('''
      UPDATE rollup_issue_hour
         SET receive_hour = receive_hour - interval '10 days'
       WHERE project_id = @pid
    ''', pid);
    await store.refreshIssueSignals();
    expect((await issue(pid, 'offline'))['status'], 'resolved');
  });

  test('(c) status mapping change recomputes retained readable and rollups', () async {
    final pid = await newProject();
    await ingest(pid, [http('/gone', 404), http('/boom', 500)]);
    expect(await count('SELECT count(*)::int FROM events WHERE project_id = @pid AND is_error', pid), 2);
    expect(
      await count('SELECT COALESCE(sum(errors), 0)::int FROM daily_stats WHERE project_id = @pid', pid),
      2,
    );

    await store.updateProjectSettings(pid, {
      'sdk': {
        'networkFaultByStatusCode': {'404': 'user'},
      },
    });
    await store.lastReclassify;

    expect(
      await count(
        "SELECT count(*)::int FROM events WHERE project_id = @pid AND payload->'network'->>'statusCode' = '404' AND is_error",
        pid,
      ),
      0,
    );
    expect(
      await count(
        "SELECT count(*)::int FROM events WHERE project_id = @pid AND payload->'network'->>'statusCode' = '500' AND is_error",
        pid,
      ),
      1,
    );
    expect(
      await count('SELECT COALESCE(sum(errors), 0)::int FROM daily_stats WHERE project_id = @pid', pid),
      1,
    );
    final again = await store.reclassifyExpectedNetworkEvents(pid);
    expect(again, 0);
  });

  test('(d) ignored and expected issues are excluded from monitor counts', () async {
    final pid = await newProject();
    await ingest(pid, [
      error('keep-me'),
      error('mute-me'),
      http('/missing', 404),
    ]);
    final before = await store.incidentCounts(pid, minutes: 60, environments: ['production']);
    expect(before.errors, 3);

    final muteId = (await issue(pid, 'mute-me'))['id'] as String;
    await store.updateIssueStatus(pid, muteId, 'ignored');
    await store.updateProjectSettings(pid, {
      'sdk': {
        'expectedNetworkResponses': [
          {
            'method': 'GET',
            'path': '/missing',
            'statusCodes': [404],
          },
        ],
      },
    });
    await store.lastReclassify;

    final after = await store.incidentCounts(pid, minutes: 60, environments: ['production']);
    expect(after.errors, 1);
    final windows = await store.windowedCounts(pid, windowMinutes: 15, lookback: 2, environments: ['production']);
    expect(windows.errors.fold<int>(0, (a, b) => a + b), 1);
  });
}
