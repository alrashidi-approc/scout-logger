import 'dart:io';

import 'package:test/test.dart';

Directory repoRoot() {
  final cwd = Directory.current;
  return cwd.path.endsWith('apps/server') ? cwd.parent.parent : cwd;
}

void main() {
  final root = repoRoot();

  test('postgres compose loads tuned config and preload flags', () {
    final compose = File('${root.path}/docker-compose.yaml').readAsStringSync();
    final conf = File('${root.path}/infra/postgres/postgresql.conf').readAsStringSync();
    expect(compose, contains('infra/postgres/postgresql.conf'));
    expect(compose, contains('shared_preload_libraries=pg_stat_statements'));
    expect(compose, contains('infra/postgres/runtime.conf'));
    for (final knob in [
      'shared_preload_libraries',
      'track_io_timing',
      'log_min_duration_statement',
      'work_mem',
      'maintenance_work_mem',
      'max_wal_size',
      'wal_compression',
      'autovacuum_naptime',
      'autovacuum_vacuum_cost_limit',
    ]) {
      expect(conf, contains(knob), reason: knob);
    }
    expect(conf, contains("shared_preload_libraries = 'pg_stat_statements'"));
    expect(conf, contains('track_io_timing = on'));
    expect(conf, contains('log_min_duration_statement = 500'));
    expect(conf, contains('work_mem = 16MB'));
    expect(conf, contains('maintenance_work_mem = 512MB'));
    expect(conf, contains('max_wal_size = 4GB'));
    expect(conf, contains('wal_compression = on'));
    expect(conf, contains('autovacuum_naptime = 15s'));
    expect(conf, contains('autovacuum_vacuum_cost_limit = 2000'));
  });

  test('migration 049 creates pg_stat_statements', () {
    final sql = File('${root.path}/apps/server/lib/db/migrations/049_pg_stat_statements.sql').readAsStringSync();
    expect(sql.toLowerCase(), contains('create extension if not exists pg_stat_statements'));
  });

  test('db-health-check.sql reports settings and top statements', () {
    final sql = File('${root.path}/scripts/db-health-check.sql').readAsStringSync();
    expect(sql, contains('-- 02'));
    expect(sql, contains('shared_buffers'));
    expect(sql, contains('-- 16'));
    expect(sql, contains('pg_stat_statements'));
  });

  test('db-health-check.sql reports S2-11 scale triggers', () {
    final sql = File('${root.path}/scripts/db-health-check.sql').readAsStringSync();
    expect(sql, contains('-- 05'));
    expect(sql, contains('pg_stat_activity'));
    expect(sql, contains('connections'));
    expect(sql, contains('-- 17'));
    expect(sql, contains('read_pct'));
    expect(sql, contains('ingest_mean_ms'));
  });

  test('db-health-check.sql reports index scan counts', () {
    final sql = File('${root.path}/scripts/db-health-check.sql').readAsStringSync();
    expect(sql, contains('-- 06'));
    expect(sql, contains('idx_scan'));
    expect(sql, contains('pg_stat_user_indexes'));
  });

  test('S2-10 migration tightens autovacuum on hot tables', () {
    final sql = File('${root.path}/apps/server/lib/db/migrations/058_table_vacuum.sql').readAsStringSync();
    expect(sql, contains('autovacuum_vacuum_scale_factor'));
    expect(sql, contains('0.02'));
    expect(sql, contains('autovacuum_analyze_scale_factor'));
    expect(sql, contains('fillfactor'));
    expect(sql, contains('80'));
    for (final table in ['issues', 'app_sessions', 'daily_stats', 'releases', 'user_stats']) {
      expect(sql, contains(table), reason: table);
    }
    final health = File('${root.path}/scripts/db-health-check.sql').readAsStringSync();
    expect(health, contains('-- 07'));
    expect(health, contains('dead_pct'));
    expect(health, contains('n_dead_tup'));
  });

  test('S2-9 migration creates partitioned events_p and event_details_p', () {
    final sql = File('${root.path}/apps/server/lib/db/migrations/057_event_partitions.sql').readAsStringSync();
    expect(sql, contains('events_p'));
    expect(sql, contains('event_details_p'));
    expect(sql, contains('PARTITION BY RANGE'));
    expect(sql, contains('received_at'));
    expect(File('${root.path}/apps/server/bin/migrate_events_to_partitions.dart').existsSync(), isTrue);
  });

  test('S2-8 migration creates event_details and swaps outcome columns', () {
    final sql = File('${root.path}/apps/server/lib/db/migrations/056_event_details.sql').readAsStringSync();
    expect(sql, contains('event_details'));
    expect(sql, contains('failure_kind'));
    expect(sql, contains('events_sync_outcome'));
    final health = File('${root.path}/scripts/db-health-check.sql').readAsStringSync();
    expect(health, contains('-- 08'));
    expect(health, contains('avg_heap_bytes'));
  });

  test('S2-7 migration adds session_dirty and ingest watermark', () {
    final sql = File('${root.path}/apps/server/lib/db/migrations/055_ingest_v2.sql').readAsStringSync();
    expect(sql, contains('session_dirty'));
    expect(sql, contains('rollup_events_applied'));
  });

  test('S2-6 migration adds route hit columns', () {
    final sql = File('${root.path}/apps/server/lib/db/migrations/054_rollup_route_hits.sql').readAsStringSync();
    expect(sql, contains('method'));
    expect(sql, contains('success'));
    expect(sql, contains('expected'));
  });

  test('S2-5 migration creates ingest rollup tables', () {
    final sql = File('${root.path}/apps/server/lib/db/migrations/053_ingest_rollups.sql').readAsStringSync();
    for (final name in [
      'rollup_project_minute',
      'rollup_project_hour',
      'rollup_issue_hour',
      'rollup_route_hour',
      'facet_values_day',
      'issue_actors',
    ]) {
      expect(sql, contains(name), reason: name);
    }
    expect(sql, contains('receive_minute'));
    expect(sql, contains('device_hour'));
  });

  test('S2-4 migrations add received_at, BRIN, and drop the duplicate GIN', () {
    final received = File('${root.path}/apps/server/lib/db/migrations/050_events_received_at.sql').readAsStringSync();
    final brin = File('${root.path}/apps/server/lib/db/migrations/051_events_received_at_brin.concurrent.sql').readAsStringSync();
    final drop = File('${root.path}/apps/server/lib/db/migrations/052_drop_events_search_trgm.concurrent.sql').readAsStringSync();
    expect(received.toLowerCase(), contains('received_at'));
    expect(received.toLowerCase(), contains('created_at'));
    expect(brin.toLowerCase(), contains('using brin'));
    expect(brin, contains('events_received_at_brin'));
    expect(drop.toUpperCase(), contains('DROP INDEX CONCURRENTLY'));
    expect(drop, contains('events_search_trgm'));
  });

  test('watchdog restarts only the server when postgres is healthy', () async {
    final tmp = Directory.systemTemp.createTempSync('scout-wd-ok');
    addTearDown(() => tmp.deleteSync(recursive: true));
    File('${tmp.path}/.env').writeAsStringSync('PORT=18080\nPOSTGRES_USER=scout\nPOSTGRES_DB=scout\n');
    final log = File('${tmp.path}/compose.log');
    final compose = File('${tmp.path}/compose.sh')
      ..writeAsStringSync('''#!/usr/bin/env bash
echo "\$*" >>"${log.path}"
if [[ "\$*" == *pg_isready* ]]; then exit 0; fi
exit 0
''');
    await Process.run('chmod', ['+x', compose.path]);
    final curl = File('${tmp.path}/curl')
      ..writeAsStringSync('#!/usr/bin/env bash\nexit 1\n');
    await Process.run('chmod', ['+x', curl.path]);

    Future<ProcessResult> run() => Process.run(
          'bash',
          ['${root.path}/scripts/watchdog-scout.sh'],
          environment: {
            ...Platform.environment,
            'PATH': '${tmp.path}:${Platform.environment['PATH']}',
            'SCOUT_ROOT': root.path,
            'SCOUT_ENV_FILE': '${tmp.path}/.env',
            'SCOUT_WATCHDOG_STATE': tmp.path,
            'SCOUT_WATCHDOG_FAILS': '1',
            'SCOUT_WATCHDOG_COOLDOWN_SECS': '0',
            'SCOUT_WATCHDOG_WAIT_SECS': '0',
            'SCOUT_COMPOSE': compose.path,
          },
        );

    final result = await run();
    expect(result.exitCode, anyOf(0, 1), reason: '${result.stdout}\n${result.stderr}');
    final calls = log.existsSync() ? log.readAsStringSync() : '';
    expect(calls, contains('restart'), reason: calls);
    expect(calls, isNot(contains('down')), reason: calls);
  });

  test('watchdog recreates the stack when postgres is down', () async {
    final tmp = Directory.systemTemp.createTempSync('scout-wd-db');
    addTearDown(() => tmp.deleteSync(recursive: true));
    File('${tmp.path}/.env').writeAsStringSync('PORT=18080\nPOSTGRES_USER=scout\nPOSTGRES_DB=scout\n');
    final log = File('${tmp.path}/compose.log');
    final compose = File('${tmp.path}/compose.sh')
      ..writeAsStringSync('''#!/usr/bin/env bash
echo "\$*" >>"${log.path}"
if [[ "\$*" == *pg_isready* ]]; then exit 1; fi
exit 0
''');
    await Process.run('chmod', ['+x', compose.path]);
    final curl = File('${tmp.path}/curl')
      ..writeAsStringSync('#!/usr/bin/env bash\nexit 1\n');
    await Process.run('chmod', ['+x', curl.path]);

    final result = await Process.run(
      'bash',
      ['${root.path}/scripts/watchdog-scout.sh'],
      environment: {
        ...Platform.environment,
        'PATH': '${tmp.path}:${Platform.environment['PATH']}',
        'SCOUT_ROOT': root.path,
        'SCOUT_ENV_FILE': '${tmp.path}/.env',
        'SCOUT_WATCHDOG_STATE': tmp.path,
        'SCOUT_WATCHDOG_FAILS': '1',
        'SCOUT_WATCHDOG_COOLDOWN_SECS': '0',
        'SCOUT_WATCHDOG_WAIT_SECS': '0',
        'SCOUT_COMPOSE': compose.path,
      },
    );
    expect(result.exitCode, anyOf(0, 1), reason: '${result.stdout}\n${result.stderr}');
    final calls = log.existsSync() ? log.readAsStringSync() : '';
    expect(calls, contains('down'), reason: calls);
    expect(calls, contains('up'), reason: calls);
  });

  test('backup keeps 7 daily and 4 weekly dumps', () async {
    final tmp = Directory.systemTemp.createTempSync('scout-bak');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final dump = File('${tmp.path}/dump.sh')
      ..writeAsStringSync('#!/usr/bin/env bash\nprintf dump >"\$1"\n');
    await Process.run('chmod', ['+x', dump.path]);

    Future<void> run(String day) async {
      final result = await Process.run(
        'bash',
        ['${root.path}/scripts/backup-db.sh'],
        environment: {
          ...Platform.environment,
          'BACKUP_DIR': tmp.path,
          'BACKUP_DATE': day,
          'BACKUP_DUMP_CMD': dump.path,
          'BACKUP_SKIP_COMPOSE': '1',
        },
      );
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    }

    for (final day in [
      '20261201',
      '20261202',
      '20261203',
      '20261204',
      '20261205',
      '20261206',
      '20261207',
      '20261208',
    ]) {
      await run(day);
    }
    final daily = Directory('${tmp.path}/daily').listSync().whereType<File>().map((f) => f.uri.pathSegments.last).toList()
      ..sort();
    expect(daily, [
      'scout-20261202.dump',
      'scout-20261203.dump',
      'scout-20261204.dump',
      'scout-20261205.dump',
      'scout-20261206.dump',
      'scout-20261207.dump',
      'scout-20261208.dump',
    ]);

    for (final day in ['20261101', '20261108', '20261115', '20261122', '20261129']) {
      await run(day);
    }
    final weekly = Directory('${tmp.path}/weekly').listSync().whereType<File>().map((f) => f.uri.pathSegments.last).toList()
      ..sort();
    expect(weekly.length, 4);
  });

  test('bootstrap installs backup and restore timers', () {
    final boot = File('${root.path}/scripts/server-bootstrap.sh').readAsStringSync();
    expect(boot, contains('scout-backup.timer'));
    expect(boot, contains('scout-restore-test.timer'));
    expect(File('${root.path}/infra/systemd/scout-backup.service').existsSync(), isTrue);
    expect(File('${root.path}/infra/systemd/scout-backup.timer').existsSync(), isTrue);
    expect(File('${root.path}/infra/systemd/scout-restore-test.service').existsSync(), isTrue);
    expect(File('${root.path}/infra/systemd/scout-restore-test.timer').existsSync(), isTrue);
    expect(File('${root.path}/scripts/restore-db-test.sh').existsSync(), isTrue);
    expect(File('${root.path}/docs/db-ops.md').existsSync(), isTrue);
  });

  test('S2-8 rollback docs never advise dropping event_details', () {
    final doc = File('${root.path}/docs/db-ops.md').readAsStringSync();
    expect(doc, isNot(contains('DROP TABLE IF EXISTS event_details;')));
    expect(doc, contains('copy of full payloads'));
    expect(doc, contains('pre-056'));
  });

  test('backup warns when BACKUP_DEST is empty', () async {
    final tmp = Directory.systemTemp.createTempSync('scout-bak-warn');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final dump = File('${tmp.path}/dump.sh')
      ..writeAsStringSync('#!/usr/bin/env bash\nprintf dump >"\$1"\n');
    await Process.run('chmod', ['+x', dump.path]);
    final result = await Process.run(
      'bash',
      ['${root.path}/scripts/backup-db.sh'],
      environment: {
        ...Platform.environment,
        'BACKUP_DIR': tmp.path,
        'BACKUP_DATE': '20261214',
        'BACKUP_LABEL': 'pre-deploy-abc1234',
        'BACKUP_DUMP_CMD': dump.path,
        'BACKUP_SKIP_COMPOSE': '1',
        'BACKUP_DEST': '',
      },
    );
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    final out = '${result.stdout}${result.stderr}';
    expect(out, contains('BACKUP_DEST is empty'));
    expect(File('${tmp.path}/daily/scout-pre-deploy-abc1234.dump').existsSync(), isTrue);
  });
}
