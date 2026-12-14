@Tags(['db'])
library;

import 'dart:io';

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';
import 'package:scout_server/db/backfill_rollups.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:scout_server/util/event_filters.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();
  final store = ScoutStore(db);
  var n = 0;

  Future<String> newProject() async {
    final id = 'r${n++}';
    await (await db.connect()).execute(
      Sql.named('INSERT INTO projects (id, name, slug) VALUES (@id, @id, @id)'),
      parameters: {'id': id},
    );
    return id;
  }

  Future<List<ResultRow>> rows(String sql, String pid) async =>
      (await db.connect()).execute(Sql.named(sql), parameters: {'pid': pid});

  Future<int> count(String sql, String pid) async => (await rows(sql, pid)).first[0] as int;

  final received = DateTime.utc(2026, 12, 13, 10, 15, 30);
  final occurred = DateTime.utc(2026, 12, 13, 9, 40);
  Map<String, dynamic> enrich() => {
        'receivedAt': received.toIso8601String(),
        'geo': {'country': 'KW'},
      };

  IngestEvent event(String type, Map<String, dynamic> payload) => IngestEvent(
        type: type,
        timestamp: occurred.toIso8601String(),
        payload: payload,
      );

  test('migration creates the S2-5 rollup tables', () async {
    final names = {
      for (final r in await (await db.connect()).execute('''
        SELECT tablename FROM pg_tables
        WHERE schemaname = 'public'
          AND tablename IN (
            'rollup_project_minute', 'rollup_project_hour', 'rollup_issue_hour',
            'rollup_route_hour', 'facet_values_day', 'issue_actors'
          )
      '''))
        r[0] as String,
    };
    expect(names, {
      'rollup_project_minute',
      'rollup_project_hour',
      'rollup_issue_hour',
      'rollup_route_hour',
      'facet_values_day',
      'issue_actors',
    });
  });

  test('fixture ingest writes receive-time rollups and matches daily_stats', () async {
    final pid = await newProject();
    await store.ingestBatch(
      projectId: pid,
      keyId: 'k',
      enrichment: enrich(),
      events: [
        event('network', {
          'level': 'info',
          'environment': 'production',
          'user': {'id': 'u1', 'sessionId': 's1'},
          'device': {'platform': 'android', 'appVersion': '1.0.0', 'installId': 'i1', 'deviceName': 'Pixel'},
          'network': {'method': 'GET', 'url': 'https://api.test/orders', 'statusCode': 200, 'durationMs': 80},
        }),
        event('network', {
          'level': 'error',
          'environment': 'production',
          'user': {'id': 'u1', 'sessionId': 's1'},
          'device': {'platform': 'android', 'appVersion': '1.0.0', 'installId': 'i1', 'deviceName': 'Pixel'},
          'network': {'method': 'GET', 'url': 'https://api.test/orders', 'statusCode': 500, 'durationMs': 400},
        }),
        event('error', {
          'message': 'boom',
          'level': 'error',
          'environment': 'production',
          'user': {'id': 'u1'},
          'device': {'platform': 'android', 'appVersion': '1.0.0', 'installId': 'i1', 'deviceName': 'Pixel'},
        }),
        event('error', {
          'message': 'boom',
          'level': 'error',
          'environment': 'production',
          'user': {'id': 'u1'},
          'device': {'platform': 'android', 'appVersion': '1.0.0', 'installId': 'i1', 'deviceName': 'Pixel'},
        }),
        event('crash', {
          'message': 'Fatal crash',
          'level': 'fatal',
          'environment': 'production',
          'user': {'id': 'u2'},
          'device': {'platform': 'ios', 'appVersion': '1.0.0', 'installId': 'i2'},
        }),
        event('session', {
          'action': 'start',
          'environment': 'production',
          'user': {'id': 'u1', 'sessionId': 's1'},
          'device': {'platform': 'android', 'installId': 'i1'},
        }),
        event('session', {
          'action': 'heartbeat',
          'environment': 'production',
          'user': {'id': 'u1', 'sessionId': 's1'},
          'device': {'platform': 'android', 'installId': 'i1'},
        }),
      ],
    );

    final minute = (await rows('''
      SELECT events, errors, crashes, network_total, network_success, network_error, sessions,
             receive_minute, device_hour
      FROM rollup_project_minute WHERE project_id = @pid
    ''', pid)).single;
    expect(minute[0], 6);
    expect(minute[1], 4); // 500, two errors, crash
    expect(minute[2], 1);
    expect(minute[3], 2);
    expect(minute[4], 1);
    expect(minute[5], 1);
    expect(minute[6], 1);
    expect((minute[7] as DateTime).toUtc(), DateTime.utc(2026, 12, 13, 10, 15));
    expect((minute[8] as DateTime).toUtc(), DateTime.utc(2026, 12, 13, 9));

    final hour = (await rows('''
      SELECT events, errors, crashes, network_total, sessions, receive_hour, device_hour
      FROM rollup_project_hour WHERE project_id = @pid
    ''', pid)).single;
    expect(hour.sublist(0, 5), [6, 4, 1, 2, 1]);
    expect((hour[5] as DateTime).toUtc(), DateTime.utc(2026, 12, 13, 10));
    expect((hour[6] as DateTime).toUtc(), DateTime.utc(2026, 12, 13, 9));

    expect(
      await count('SELECT COALESCE(SUM(events),0)::int FROM rollup_project_hour WHERE project_id = @pid', pid),
      await count('SELECT COALESCE(SUM(events_total),0)::int FROM daily_stats WHERE project_id = @pid', pid),
    );
    expect(
      await count('SELECT COALESCE(SUM(errors),0)::int FROM rollup_project_hour WHERE project_id = @pid', pid),
      await count('SELECT COALESCE(SUM(errors),0)::int FROM daily_stats WHERE project_id = @pid', pid),
    );
    expect(
      await count('SELECT COALESCE(SUM(crashes),0)::int FROM rollup_project_hour WHERE project_id = @pid', pid),
      await count('SELECT COALESCE(SUM(crashes),0)::int FROM daily_stats WHERE project_id = @pid', pid),
    );
    expect(
      await count('SELECT COALESCE(SUM(network_total),0)::int FROM rollup_project_hour WHERE project_id = @pid', pid),
      await count('SELECT COALESCE(SUM(network_total),0)::int FROM daily_stats WHERE project_id = @pid', pid),
    );
    expect(
      await count('SELECT COALESCE(SUM(sessions),0)::int FROM rollup_project_hour WHERE project_id = @pid', pid),
      await count('SELECT COALESCE(SUM(session_total),0)::int FROM daily_stats WHERE project_id = @pid', pid),
    );

    final issueHour = await rows('''
      SELECT events, errors, crashes FROM rollup_issue_hour WHERE project_id = @pid ORDER BY events DESC
    ''', pid);
    expect(issueHour, isNotEmpty);
    expect(issueHour.fold<int>(0, (n, r) => n + (r[0] as int)), 4);

    expect(await count('SELECT count(*)::int FROM issue_actors a JOIN issues i ON i.id = a.issue_id WHERE i.project_id = @pid', pid), 3);

    final route = (await rows('''
      SELECT calls, errors, lat_lt100, lat_lt1000, duration_count, duration_sum_ms, route
      FROM rollup_route_hour WHERE project_id = @pid
    ''', pid)).single;
    expect(route[0], 2);
    expect(route[1], 1);
    expect(route[2], 1);
    expect(route[3], 1);
    expect(route[4], 2);
    expect(route[5], 480);
    expect(
      route[6],
      networkHitRoute({
        'network': {'url': 'https://api.test/orders'},
      }),
    );

    final facets = {
      for (final r in await rows('SELECT facet, value FROM facet_values_day WHERE project_id = @pid', pid))
        '${r[0]}=${r[1]}',
    };
    expect(facets, containsAll(['environment=production', 'app_version=1.0.0', 'device_name=Pixel']));
  });

  test('backfill --dry-run writes nothing; apply fills rollups from retained events', () async {
    final pid = await newProject();
    await (await db.connect()).execute(
      Sql.named('''
        INSERT INTO events (
          id, project_id, type, occurred_at, received_at, user_id, install_id,
          environment, platform, app_version, country, message, payload
        ) VALUES (
          'e1', @pid, 'error', @at, @recv, 'u1', 'i1',
          'production', 'android', '1.0.0', 'KW', 'backfill boom',
          '{"message":"backfill boom","level":"error","environment":"production"}'::jsonb
        )
      '''),
      parameters: {'pid': pid, 'at': occurred, 'recv': received},
    );
    await (await db.connect()).execute(
      Sql.named('''
        INSERT INTO daily_stats (project_id, date, country, events_total, errors, crashes)
        VALUES (@pid, '2026-12-13', 'KW', 1, 1, 0)
      '''),
      parameters: {'pid': pid},
    );

    final dry = await backfillRollups(db, dryRun: true);
    expect(dry.events, greaterThanOrEqualTo(1));
    expect(await count('SELECT count(*)::int FROM rollup_project_hour WHERE project_id = @pid', pid), 0);

    final applied = await backfillRollups(db, dryRun: false);
    expect(applied.events, greaterThanOrEqualTo(1));
    expect(
      await count('SELECT COALESCE(SUM(events),0)::int FROM rollup_project_hour WHERE project_id = @pid', pid),
      1,
    );
    expect(
      await count('SELECT COALESCE(SUM(events),0)::int FROM rollup_project_hour WHERE project_id = @pid', pid),
      await count('SELECT COALESCE(SUM(events_total),0)::int FROM daily_stats WHERE project_id = @pid', pid),
    );

    await backfillRollups(db, dryRun: false);
    expect(
      await count('SELECT COALESCE(SUM(events),0)::int FROM rollup_project_hour WHERE project_id = @pid', pid),
      1,
    );
  });

  test('backfill CLI is a dry-run capable entrypoint', () {
    final cli = File(
      Directory.current.path.endsWith('apps/server')
          ? 'bin/backfill_rollups.dart'
          : 'apps/server/bin/backfill_rollups.dart',
    ).readAsStringSync();
    expect(cli, contains('--dry-run'));
    expect(cli, contains('backfillRollups'));
  });
}
