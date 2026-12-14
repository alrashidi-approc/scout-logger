@Tags(['db'])
library;

import 'package:postgres/postgres.dart';
import 'package:scout_server/detectors/runner.dart';
import 'package:scout_server/store/problem_store.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();
  final store = ScoutStore(db);

  test('shadow runner writes detected_problems and sends nothing', () async {
    final project = await store.createProject(name: 's4-runner', publicUrl: 'http://localhost');
    final pid = project['id'] as String;
    final hour = DateTime.now().toUtc();
    final hr = DateTime.utc(hour.year, hour.month, hour.day, hour.hour);
    final conn = await db.connect();
    for (var w = 1; w <= 6; w++) {
      await conn.execute(
        Sql.named('''
          INSERT INTO rollup_project_hour (project_id, receive_hour, device_hour, country, events, errors, crashes, sessions)
          VALUES (@pid, @hr, @hr, 'KW', 400, 8, 1, 40)
        '''),
        parameters: {'pid': pid, 'hr': hr.subtract(Duration(days: 7 * w))},
      );
    }
    await conn.execute(
      Sql.named('''
        INSERT INTO rollup_project_hour (project_id, receive_hour, device_hour, country, events, errors, crashes, sessions)
        VALUES (@pid, @hr, @hr, 'KW', 420, 90, 12, 40)
      '''),
      parameters: {'pid': pid, 'hr': hr},
    );

    final n = await DetectionRunner(db).runProject(pid, now: hr.add(const Duration(minutes: 10)));
    expect(n, greaterThan(0));
    final listed = await ProblemStore(db).list(pid);
    expect(listed, isNotEmpty);
    expect(listed.every((p) => p['shadow'] == true), isTrue);
    final deliveries = await conn.execute(
      Sql.named('SELECT count(*)::int FROM notification_deliveries WHERE project_id = @pid'),
      parameters: {'pid': pid},
    );
    expect(deliveries.first[0], 0);
  });

  test('traffic drop still fires when another project proves ingest is alive', () async {
    final quiet = await store.createProject(name: 's4-drop', publicUrl: 'http://localhost');
    final alive = await store.createProject(name: 's4-ingest', publicUrl: 'http://localhost');
    final pid = quiet['id'] as String;
    final hour = DateTime.now().toUtc();
    final hr = DateTime.utc(hour.year, hour.month, hour.day, hour.hour);
    final conn = await db.connect();
    for (var w = 1; w <= 6; w++) {
      await conn.execute(
        Sql.named('''
          INSERT INTO rollup_project_hour (project_id, receive_hour, device_hour, country, events, errors, crashes, sessions)
          VALUES (@pid, @hr, @hr, 'KW', 400, 8, 1, 40)
        '''),
        parameters: {'pid': pid, 'hr': hr.subtract(Duration(days: 7 * w))},
      );
      await conn.execute(
        Sql.named('''
          INSERT INTO rollup_project_hour (project_id, receive_hour, device_hour, country, events, errors, crashes, sessions)
          VALUES (@pid, @hr, @hr, 'KW', 400, 8, 1, 40)
        '''),
        parameters: {'pid': pid, 'hr': hr.subtract(Duration(hours: 1, days: 7 * w))},
      );
    }
    await conn.execute(
      Sql.named('''
        INSERT INTO rollup_project_hour (project_id, receive_hour, device_hour, country, events, errors, crashes, sessions)
        VALUES (@pid, @prev, @prev, 'KW', 90, 2, 0, 8), (@pid, @hr, @hr, 'KW', 80, 2, 0, 7)
      '''),
      parameters: {'pid': pid, 'prev': hr.subtract(const Duration(hours: 1)), 'hr': hr},
    );
    await conn.execute(
      Sql.named('''
        INSERT INTO rollup_project_minute (project_id, receive_minute, device_hour, country, events, errors, crashes, sessions)
        VALUES (@pid, @min, @hr, 'EG', 500, 4, 0, 20)
      '''),
      parameters: {'pid': alive['id'], 'min': hr.add(const Duration(minutes: 5)), 'hr': hr},
    );

    await DetectionRunner(db).runProject(pid, now: hr.add(const Duration(minutes: 10)));
    final listed = await ProblemStore(db).list(pid);
    expect(listed.any((p) => p['detector'] == 'traffic_drop'), isTrue);
  });

  test('older-release late events do not write a regression problem', () async {
    final project = await store.createProject(name: 's4-reg', publicUrl: 'http://localhost');
    final pid = project['id'] as String;
    final now = DateTime.now().toUtc();
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        INSERT INTO issues (
          id, project_id, fingerprint, type, title, status, first_seen_at, last_seen_at,
          resolved_at, resolved_in_release, first_release, last_release, event_count
        ) VALUES (
          'iss-old', @pid, 'v3:late', 'error', 'Late event', 'resolved', @first, @last,
          @resolved, '1.1.1+136', '1.0.4+134', '1.0.4+134', 4
        )
      '''),
      parameters: {
        'pid': pid,
        'first': now.subtract(const Duration(days: 10)),
        'last': now.subtract(const Duration(hours: 2)),
        'resolved': now.subtract(const Duration(days: 1)),
      },
    );

    await DetectionRunner(db).runProject(pid, now: now);
    final listed = await ProblemStore(db).list(pid);
    expect(listed.where((p) => p['detector'] == 'issue_lifecycle'), isEmpty);
  });

  test('release health compares crash-free installs in the same adoption window', () async {
    final project = await store.createProject(name: 's4-rel', publicUrl: 'http://localhost');
    final pid = project['id'] as String;
    final now = DateTime.utc(2026, 12, 14, 12);
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        INSERT INTO releases (project_id, release, environment, first_seen_at, last_seen_at, event_count, crash_count)
        VALUES
          (@pid, '1.1.1+136', 'production', @cur, @now, 2000, 200),
          (@pid, '1.0.4+134', 'production', @prev, @now, 8000, 400)
      '''),
      parameters: {
        'pid': pid,
        'cur': DateTime.utc(2026, 12, 7),
        'prev': DateTime.utc(2026, 11, 1),
        'now': now,
      },
    );
    for (var i = 0; i < 400; i++) {
      await conn.execute(
        Sql.named('INSERT INTO app_sessions (id, project_id, started_at) VALUES (@id, @pid, @at)'),
        parameters: {'id': 'cur-$i', 'pid': pid, 'at': DateTime.utc(2026, 12, 8).add(Duration(minutes: i))},
      );
      await conn.execute(
        Sql.named('INSERT INTO app_sessions (id, project_id, started_at) VALUES (@id, @pid, @at)'),
        parameters: {'id': 'prev-$i', 'pid': pid, 'at': DateTime.utc(2026, 11, 2).add(Duration(minutes: i))},
      );
    }
    for (var i = 0; i < 80; i++) {
      await conn.execute(
        Sql.named('''
          INSERT INTO device_stats (project_id, install_id, first_seen_at, last_seen_at, app_version)
          VALUES (@pid, @id, @seen, @now, '1.1.1+136')
        '''),
        parameters: {'pid': pid, 'id': 'cur-dev-$i', 'seen': DateTime.utc(2026, 12, 8), 'now': now},
      );
      await conn.execute(
        Sql.named('''
          INSERT INTO device_daily_stats (project_id, install_id, date, event_count, error_count, crash_count)
          VALUES (@pid, @id, '2026-12-08', 10, 2, @crash)
        '''),
        parameters: {'pid': pid, 'id': 'cur-dev-$i', 'crash': i < 20 ? 1 : 0},
      );
      await conn.execute(
        Sql.named('''
          INSERT INTO device_stats (project_id, install_id, first_seen_at, last_seen_at, app_version)
          VALUES (@pid, @id, @seen, @now, '1.0.4+134')
        '''),
        parameters: {'pid': pid, 'id': 'prev-dev-$i', 'seen': DateTime.utc(2026, 11, 2), 'now': now},
      );
      await conn.execute(
        Sql.named('''
          INSERT INTO device_daily_stats (project_id, install_id, date, event_count, error_count, crash_count)
          VALUES (@pid, @id, '2026-11-02', 10, 1, 0), (@pid, @id, '2026-12-10', 10, 8, 1)
        '''),
        parameters: {'pid': pid, 'id': 'prev-dev-$i'},
      );
    }

    await DetectionRunner(db).runProject(pid, now: now);
    final listed = await ProblemStore(db).list(pid);
    expect(listed.any((p) => p['detector'] == 'release_health'), isTrue);
  });
}
