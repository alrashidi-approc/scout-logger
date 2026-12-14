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
  final v2 = ScoutStore(db);
  final v1 = ScoutStore(db, ingestV2: false);
  var n = 0;

  Future<String> newProject() async {
    final id = 'v${n++}';
    await (await db.connect()).execute(
      Sql.named('INSERT INTO projects (id, name, slug) VALUES (@id, @id, @id)'),
      parameters: {'id': id},
    );
    return id;
  }

  Future<int> count(String sql, [Map<String, Object?> params = const {}]) async =>
      (await (await db.connect()).execute(Sql.named(sql), parameters: params)).first[0] as int;

  IngestEvent error(String message, {String? userId}) => IngestEvent(
        type: 'error',
        timestamp: DateTime.now().toUtc().toIso8601String(),
        payload: {
          'message': message,
          'level': 'error',
          'environment': 'production',
          if (userId != null) 'user': {'id': userId},
        },
      );

  test('migration creates session_dirty and issue rollup watermark', () async {
    final tables = {
      for (final r in await (await db.connect()).execute("SELECT tablename FROM pg_tables WHERE tablename = 'session_dirty'"))
        r[0] as String,
    };
    expect(tables, contains('session_dirty'));
    final cols = {
      for (final r in await (await db.connect()).execute(
            "SELECT column_name FROM information_schema.columns WHERE table_name = 'issues' AND column_name = 'rollup_events_applied'",
          ))
        r[0] as String,
    };
    expect(cols, contains('rollup_events_applied'));
  });

  test('v2 ingest writes events in one batch and leaves issue counters for merge', () async {
    final pid = await newProject();
    await v2.ingestBatch(
      projectId: pid,
      keyId: 'k',
      enrichment: const {},
      events: [error('boom', userId: 'u1'), error('boom', userId: 'u2'), error('boom', userId: 'u1')],
    );
    expect(await count('SELECT count(*)::int FROM events WHERE project_id = @pid', {'pid': pid}), 3);
    expect(await count('SELECT COALESCE(sum(events),0)::int FROM rollup_issue_hour WHERE project_id = @pid', {'pid': pid}), 3);
    expect(
      await count('SELECT event_count FROM issues WHERE project_id = @pid', {'pid': pid}),
      lessThan(3),
      reason: 'ingest must not bump the hot issues row',
    );
    await v2.mergeIssueCounters();
    expect(await count('SELECT event_count FROM issues WHERE project_id = @pid', {'pid': pid}), 3);
    expect(await count('SELECT affected_users FROM issues WHERE project_id = @pid', {'pid': pid}), 2);
  });

  test('INGEST_V2=false still updates issue counters in the ingest transaction', () async {
    final pid = await newProject();
    await v1.ingestBatch(
      projectId: pid,
      keyId: 'k',
      enrichment: const {},
      events: [error('legacy'), error('legacy')],
    );
    expect(await count('SELECT event_count FROM issues WHERE project_id = @pid', {'pid': pid}), 2);
  });

  test('v2 ingest does not close stale sessions', () async {
    final pid = await newProject();
    await (await db.connect()).execute(
      Sql.named(
        "INSERT INTO app_sessions (id, project_id, started_at, last_seen_at) VALUES ('old', @pid, now() - interval '20 minutes', now() - interval '10 minutes')",
      ),
      parameters: {'pid': pid},
    );
    await v2.ingestBatch(projectId: pid, keyId: 'k', enrichment: const {}, events: [error('sweep')]);
    expect(
      await count("SELECT count(*)::int FROM app_sessions WHERE project_id = @pid AND id = 'old' AND ended_at IS NULL", {'pid': pid}),
      1,
    );
    await v2.closeStaleSessions(projectId: pid);
    expect(
      await count("SELECT count(*)::int FROM app_sessions WHERE project_id = @pid AND id = 'old' AND ended_at IS NOT NULL", {'pid': pid}),
      1,
    );
  });

  test('v2 marks session friction on session_dirty instead of updating app_sessions', () async {
    final pid = await newProject();
    await v2.ingestBatch(
      projectId: pid,
      keyId: 'k',
      enrichment: const {},
      events: [
        IngestEvent(
          type: 'session',
          timestamp: DateTime.now().toUtc().toIso8601String(),
          payload: {'action': 'start', 'sessionId': 's1', 'environment': 'production'},
        ),
      ],
    );
    await (await db.connect()).execute(
      Sql.named("UPDATE app_sessions SET friction_stale = false WHERE project_id = @pid AND id = 's1'"),
      parameters: {'pid': pid},
    );
    await v2.ingestBatch(
      projectId: pid,
      keyId: 'k',
      enrichment: const {},
      events: [
        IngestEvent(
          type: 'log',
          timestamp: DateTime.now().toUtc().toIso8601String(),
          payload: {
            'message': 'nav',
            'level': 'info',
            'environment': 'production',
            'user': {'sessionId': 's1'},
            'sessionId': 's1',
          },
        ),
      ],
    );
    expect(
      await count("SELECT count(*)::int FROM session_dirty WHERE project_id = @pid AND session_id = 's1'", {'pid': pid}),
      1,
    );
    expect(
      await count("SELECT count(*)::int FROM app_sessions WHERE project_id = @pid AND id = 's1' AND friction_stale", {'pid': pid}),
      0,
    );
  });

  test('job advisory lock skips a second runner', () async {
    final conn = await Connection.open(db.endpoint, settings: const ConnectionSettings(sslMode: SslMode.disable));
    addTearDown(conn.close);
    final key = ScoutStore.jobLockKey('issue-counters');
    expect((await conn.execute('SELECT pg_try_advisory_lock($key)')).first[0], isTrue);
    expect(await v2.withJobLock('issue-counters', () async => 1), isNull);
    await conn.execute('SELECT pg_advisory_unlock($key)');
    expect(await v2.withJobLock('issue-counters', () async => 1), 1);
  });
}
