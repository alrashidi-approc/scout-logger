@Tags(['db'])
library;

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';
import 'package:scout_server/store/health_check_store.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();
  final store = ScoutStore(db);
  var n = 0;

  Future<String> newProject() async {
    final id = 'p${n++}';
    await (await db.connect()).execute(
      Sql.named('INSERT INTO projects (id, name, slug) VALUES (@id, @id, @id)'),
      parameters: {'id': id},
    );
    return id;
  }

  Future<ResultRow> one(String sql, [Map<String, Object?> params = const {}]) async =>
      (await (await db.connect()).execute(Sql.named(sql), parameters: params)).first;

  Future<int> count(String sql, [Map<String, Object?> params = const {}]) async =>
      (await one(sql, params))[0] as int;

  test('hot tables use fillfactor 80 and autovacuum scale 0.02', () async {
    for (final table in ['issues', 'app_sessions', 'daily_stats', 'releases', 'user_stats']) {
      final row = await one(
        'SELECT reloptions FROM pg_class WHERE relname = @t',
        {'t': table},
      );
      final opts = (row[0] as List?)?.map((e) => e.toString()).toList() ?? const <String>[];
      expect(opts, contains('fillfactor=80'), reason: table);
      expect(opts, contains('autovacuum_vacuum_scale_factor=0.02'), reason: table);
      expect(opts, contains('autovacuum_analyze_scale_factor=0.02'), reason: table);
    }
  });

  test('purgeExpiredEvents deletes expired app_sessions in batches', () async {
    final pid = await newProject();
    final conn = await db.connect();
    for (var i = 0; i < 3; i++) {
      await conn.execute(
        Sql.named('''
          INSERT INTO app_sessions (id, project_id, started_at, last_seen_at)
          VALUES (@id, @pid, now() - interval '40 days', now() - interval '40 days')
        '''),
        parameters: {'id': 'old$i', 'pid': pid},
      );
    }
    await conn.execute(
      Sql.named('''
        INSERT INTO app_sessions (id, project_id, started_at, last_seen_at)
        VALUES ('keep', @pid, now() - interval '2 days', now())
      '''),
      parameters: {'pid': pid},
    );
    await store.purgeExpiredEvents(
      pid,
      retention: const ProjectRetentionConfig(),
      batchSize: 1,
    );
    expect(await count('SELECT count(*)::int FROM app_sessions WHERE project_id = @pid', {'pid': pid}), 1);
    expect(await count("SELECT count(*)::int FROM app_sessions WHERE project_id = @pid AND id = 'keep'", {'pid': pid}), 1);
  });

  test('purgeOperationalTables drops expired uptime_probes and keeps recent rows', () async {
    final pid = await newProject();
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        INSERT INTO uptime_probes (id, project_id, url, status, checked_at)
        VALUES ('old', @pid, 'https://example.com', 'ok', now() - interval '40 days'),
               ('new', @pid, 'https://example.com', 'ok', now() - interval '2 days')
      '''),
      parameters: {'pid': pid},
    );
    await store.purgeOperationalTables(batchSize: 1, uptimeProbeDays: 30);
    expect(await count("SELECT count(*)::int FROM uptime_probes WHERE id = 'old'"), 0);
    expect(await count("SELECT count(*)::int FROM uptime_probes WHERE id = 'new'"), 1);
  });

  test('purgeOperationalTables drops expired notification_deliveries', () async {
    final pid = await newProject();
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        INSERT INTO notification_deliveries
          (id, project_id, event_id, dedup_key, category, channel, status, created_at)
        VALUES
          ('old', @pid, 'e1', 'd1', 'issue', 'email', 'sent', now() - interval '100 days'),
          ('new', @pid, 'e2', 'd2', 'issue', 'email', 'sent', now() - interval '2 days')
      '''),
      parameters: {'pid': pid},
    );
    await store.purgeOperationalTables(batchSize: 1, notificationDeliveryDays: 90);
    expect(await count("SELECT count(*)::int FROM notification_deliveries WHERE id = 'old'"), 0);
    expect(await count("SELECT count(*)::int FROM notification_deliveries WHERE id = 'new'"), 1);
  });

  test('purgeOperationalTables drops expired health_check_runs', () async {
    final pid = await newProject();
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        INSERT INTO health_check_runs (id, project_id, status, started_at)
        VALUES
          ('old', @pid, 'ok', now() - interval '100 days'),
          ('new', @pid, 'ok', now() - interval '2 days')
      '''),
      parameters: {'pid': pid},
    );
    await store.purgeOperationalTables(batchSize: 1, healthCheckRunDays: 90);
    expect(await count("SELECT count(*)::int FROM health_check_runs WHERE id = 'old'"), 0);
    expect(await count("SELECT count(*)::int FROM health_check_runs WHERE id = 'new'"), 1);
  });

  test('purgeOperationalTables drops expired dashboard_logs', () async {
    final pid = await newProject();
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        INSERT INTO dashboard_logs (id, project_id, level, message, created_at)
        VALUES
          ('old', @pid, 'error', 'gone', now() - interval '40 days'),
          ('new', @pid, 'error', 'kept', now() - interval '2 days')
      '''),
      parameters: {'pid': pid},
    );
    await store.purgeOperationalTables(batchSize: 1, dashboardLogDays: 30);
    expect(await count("SELECT count(*)::int FROM dashboard_logs WHERE id = 'old'"), 0);
    expect(await count("SELECT count(*)::int FROM dashboard_logs WHERE id = 'new'"), 1);
  });

  test('identity daily stats stay when identityDailyStatsDays is 0', () async {
    final pid = await newProject();
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        INSERT INTO user_daily_stats (project_id, user_id, date, event_count)
        VALUES (@pid, 'u1', (now() - interval '400 days')::date, 1)
      '''),
      parameters: {'pid': pid},
    );
    await conn.execute(
      Sql.named('''
        INSERT INTO device_daily_stats (project_id, install_id, date, event_count)
        VALUES (@pid, 'i1', (now() - interval '400 days')::date, 1)
      '''),
      parameters: {'pid': pid},
    );
    await store.purgeOperationalTables(identityDailyStatsDays: 0);
    expect(await count('SELECT count(*)::int FROM user_daily_stats WHERE project_id = @pid', {'pid': pid}), 1);
    expect(await count('SELECT count(*)::int FROM device_daily_stats WHERE project_id = @pid', {'pid': pid}), 1);
  });

  test('identity daily stats purge when identityDailyStatsDays is set', () async {
    final pid = await newProject();
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        INSERT INTO user_daily_stats (project_id, user_id, date, event_count) VALUES
          (@pid, 'old', (now() - interval '40 days')::date, 1),
          (@pid, 'new', (now() - interval '2 days')::date, 1)
      '''),
      parameters: {'pid': pid},
    );
    await conn.execute(
      Sql.named('''
        INSERT INTO device_daily_stats (project_id, install_id, date, event_count) VALUES
          (@pid, 'old', (now() - interval '40 days')::date, 1),
          (@pid, 'new', (now() - interval '2 days')::date, 1)
      '''),
      parameters: {'pid': pid},
    );
    await store.purgeOperationalTables(batchSize: 1, identityDailyStatsDays: 30);
    expect(await count("SELECT count(*)::int FROM user_daily_stats WHERE project_id = @pid AND user_id = 'old'", {'pid': pid}), 0);
    expect(await count("SELECT count(*)::int FROM user_daily_stats WHERE project_id = @pid AND user_id = 'new'", {'pid': pid}), 1);
    expect(await count("SELECT count(*)::int FROM device_daily_stats WHERE project_id = @pid AND install_id = 'old'", {'pid': pid}), 0);
    expect(await count("SELECT count(*)::int FROM device_daily_stats WHERE project_id = @pid AND install_id = 'new'", {'pid': pid}), 1);
  });

  test('pruneUptimeProbes still drops probes past the project window', () async {
    final pid = await newProject();
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        INSERT INTO uptime_probes (id, project_id, url, status, checked_at)
        VALUES ('prune-old', @pid, 'https://example.com', 'ok', now() - interval '40 days'),
               ('prune-new', @pid, 'https://example.com', 'ok', now() - interval '2 days')
      '''),
      parameters: {'pid': pid},
    );
    await HealthCheckStore(db).pruneUptimeProbes(pid, retentionDays: 30);
    expect(await count("SELECT count(*)::int FROM uptime_probes WHERE project_id = @pid AND id = 'prune-old'", {'pid': pid}), 0);
    expect(await count("SELECT count(*)::int FROM uptime_probes WHERE project_id = @pid AND id = 'prune-new'", {'pid': pid}), 1);
  });

  test('purgeOperationalTables drops pattern hits older than 14 days', () async {
    final pid = await newProject();
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        INSERT INTO pattern_session_hits (project_id, pattern_id, session_id, hit_key, occurred_at, received_at)
        VALUES
          (@pid, 'retry_loop', 'old-hit', 'k1', now() - interval '20 days', now() - interval '20 days'),
          (@pid, 'retry_loop', 'new-hit', 'k2', now() - interval '2 days', now() - interval '2 days')
      '''),
      parameters: {'pid': pid},
    );
    await store.purgeOperationalTables(batchSize: 1);
    expect(await count("SELECT count(*)::int FROM pattern_session_hits WHERE session_id = 'old-hit'"), 0);
    expect(await count("SELECT count(*)::int FROM pattern_session_hits WHERE session_id = 'new-hit'"), 1);
  });

  test('purgeOperationalTables drops onboarding scans and reports older than 180 days', () async {
    final pid = await newProject();
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        INSERT INTO onboarding_scans (id, project_id, status, window_from, window_to, created_at)
        VALUES
          ('scan-old', @pid, 'done', now() - interval '200 days', now() - interval '190 days', now() - interval '190 days'),
          ('scan-new', @pid, 'done', now() - interval '20 days', now() - interval '10 days', now() - interval '10 days')
      '''),
      parameters: {'pid': pid},
    );
    await conn.execute(
      Sql.named('''
        INSERT INTO onboarding_reports (scan_id, project_id, report, created_at)
        VALUES
          ('scan-old', @pid, '{}'::jsonb, now() - interval '190 days'),
          ('scan-new', @pid, '{}'::jsonb, now() - interval '10 days')
      '''),
      parameters: {'pid': pid},
    );
    await store.purgeOperationalTables(batchSize: 1);
    expect(await count("SELECT count(*)::int FROM onboarding_scans WHERE id = 'scan-old'"), 0);
    expect(await count("SELECT count(*)::int FROM onboarding_scans WHERE id = 'scan-new'"), 1);
    expect(await count("SELECT count(*)::int FROM onboarding_reports WHERE scan_id = 'scan-old'"), 0);
    expect(await count("SELECT count(*)::int FROM onboarding_reports WHERE scan_id = 'scan-new'"), 1);
  });
}
