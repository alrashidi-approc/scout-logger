@Tags(['db'])
library;

import 'dart:convert';

import 'package:postgres/postgres.dart';
import 'package:scout_server/detectors/runner.dart';
import 'package:scout_server/patterns/episode_store.dart';
import 'package:scout_server/patterns/pattern_catalog.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:scout_server/util/ids.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();
  final store = ScoutStore(db);
  final endpointBroken =
      loadStarterPatterns().where((p) => p.id == 'endpoint_broken').toList();

  Future<void> seedRoute({
    required String pid,
    required DateTime hour,
    required int calls,
    required int errors,
    int expected = 0,
  }) async {
    await (await db.connect()).execute(
      Sql.named('''
        INSERT INTO rollup_route_hour (
          project_id, receive_hour, device_hour, method, route, calls, errors, success, expected
        ) VALUES (@pid, @hr, @hr, 'POST', '/pay', @calls, @err, @ok, @exp)
        ON CONFLICT (project_id, receive_hour, device_hour, method, route) DO UPDATE SET
          calls = EXCLUDED.calls, errors = EXCLUDED.errors, success = EXCLUDED.success, expected = EXCLUDED.expected
      '''),
      parameters: {
        'pid': pid,
        'hr': hour,
        'calls': calls,
        'err': errors,
        'ok': calls - errors - expected,
        'exp': expected,
      },
    );
  }

  Future<List<Map<String, Object?>>> episodes(String pid) async {
    final rows = await (await db.connect()).execute(
      Sql.named('''
        SELECT id, status, runs, clear_runs, learning, pattern_id, dedupe_key, resolved_at
        FROM detected_problems
        WHERE project_id = @pid AND pattern_id = 'endpoint_broken'
        ORDER BY detected_at
      '''),
      parameters: {'pid': pid},
    );
    return [
      for (final r in rows)
        {
          'id': r[0],
          'status': r[1],
          'runs': r[2],
          'clear': r[3],
          'learning': r[4],
          'pattern': r[5],
          'dedupe': r[6],
          'resolved': r[7],
        },
    ];
  }

  test('flag off does not write pattern episodes', () async {
    final project = await store.createProject(
        name: 'ep-off', publicUrl: 'http://localhost');
    final pid = project['id'] as String;
    final hour = DateTime.utc(2026, 12, 20, 12);
    for (var d = 1; d <= 8; d++) {
      await seedRoute(
          pid: pid,
          hour: hour.subtract(Duration(days: d)),
          calls: 200,
          errors: 10);
    }
    await seedRoute(pid: pid, hour: hour, calls: 80, errors: 30);
    await DetectionRunner(db)
        .runProject(pid, now: hour.add(const Duration(minutes: 10)));
    expect(await episodes(pid), isEmpty);
  });

  test('same fingerprint across two ticks updates runs and keeps one open row',
      () async {
    final project = await store.createProject(
        name: 'ep-runs', publicUrl: 'http://localhost');
    final pid = project['id'] as String;
    final hour = DateTime.utc(2026, 12, 20, 12);
    for (var d = 1; d <= 8; d++) {
      await seedRoute(
          pid: pid,
          hour: hour.subtract(Duration(days: d)),
          calls: 200,
          errors: 10);
    }
    await seedRoute(pid: pid, hour: hour, calls: 80, errors: 30);
    final runner =
        DetectionRunner(db, patternsEnabled: true, patterns: endpointBroken);
    await runner.runProject(pid, now: hour.add(const Duration(minutes: 10)));
    await runner.runProject(pid, now: hour.add(const Duration(minutes: 15)));
    final rows = await episodes(pid);
    expect(rows.where((r) => r['status'] == 'open'), hasLength(1));
    expect(rows.first['runs'], 2);
  });

  test('three clear runs resolve the episode and cooldown blocks a new one',
      () async {
    final project = await store.createProject(
        name: 'ep-clear', publicUrl: 'http://localhost');
    final pid = project['id'] as String;
    final hour = DateTime.utc(2026, 12, 20, 12);
    for (var d = 1; d <= 8; d++) {
      await seedRoute(
          pid: pid,
          hour: hour.subtract(Duration(days: d)),
          calls: 200,
          errors: 10);
    }
    await seedRoute(pid: pid, hour: hour, calls: 80, errors: 30);
    final runner =
        DetectionRunner(db, patternsEnabled: true, patterns: endpointBroken);
    await runner.runProject(pid, now: hour.add(const Duration(minutes: 10)));
    expect(
        (await episodes(pid)).where((r) => r['status'] == 'open'), isNotEmpty);

    await seedRoute(pid: pid, hour: hour, calls: 80, errors: 2);
    for (var i = 1; i <= 3; i++) {
      await runner.runProject(pid,
          now: hour.add(Duration(minutes: 10 + i * 5)));
    }
    final resolved = await episodes(pid);
    expect(resolved.single['status'], 'resolved');

    await seedRoute(pid: pid, hour: hour, calls: 80, errors: 30);
    await runner.runProject(pid, now: hour.add(const Duration(minutes: 40)));
    expect((await episodes(pid)).where((r) => r['status'] == 'open'), isEmpty);
  });

  test('endpoint_broken skips a route covered by current expected settings',
      () async {
    final project = await store.createProject(
        name: 'ep-expected', publicUrl: 'http://localhost');
    final pid = project['id'] as String;
    await store.updateProjectSettings(pid, {
      'sdk': {
        'expectedNetworkResponses': [
          {
            'method': 'POST',
            'path': '/pay',
            'statusCodes': [500]
          },
        ],
      },
    });
    final hour = DateTime.utc(2026, 12, 20, 12);
    for (var d = 1; d <= 8; d++) {
      await seedRoute(
          pid: pid,
          hour: hour.subtract(Duration(days: d)),
          calls: 200,
          errors: 10);
    }
    await seedRoute(pid: pid, hour: hour, calls: 80, errors: 30);
    await DetectionRunner(db, patternsEnabled: true, patterns: endpointBroken)
        .runProject(pid, now: hour.add(const Duration(minutes: 10)));
    expect(await episodes(pid), isEmpty);
  });

  test(
      'open repeat_request episode on an expected route resolves after one run',
      () async {
    final project = await store.createProject(
        name: 'ep-repeat', publicUrl: 'http://localhost');
    final pid = project['id'] as String;
    await store.updateProjectSettings(pid, {
      'sdk': {
        'expectedNetworkResponses': [
          {
            'method': 'GET',
            'path': '/empCardImageM',
            'statusCodes': [404]
          },
        ],
      },
    });
    final id = newId();
    await (await db.connect()).execute(
      Sql.named('''
        INSERT INTO detected_problems (
          id, project_id, detector, fingerprint, title, severity, status, shadow,
          payload, pattern_id, pattern_ver
        ) VALUES (
          @id, @pid, 'repeat_request', 'GET|/empCardImageM', 'Repeated request', 'medium', 'open', TRUE,
          @payload::jsonb, 'repeat_request', 1
        )
      '''),
      parameters: {
        'id': id,
        'pid': pid,
        'payload': jsonEncode({
          'scope': {
            'method': 'GET',
            'route': '/empCardImageM',
            'network.status': '404'
          },
        }),
      },
    );
    await EpisodeStore(db)
        .resolveExpected(projectId: pid, now: DateTime.utc(2026, 12, 21));
    final row = await (await db.connect()).execute(
      Sql.named('SELECT status FROM detected_problems WHERE id = @id'),
      parameters: {'id': id},
    );
    expect(row.first[0], 'resolved');
  });

  test('old-shape traffic_drop episode resolves as stale_detector_logic',
      () async {
    final project = await store.createProject(
        name: 'ep-stale-drop', publicUrl: 'http://localhost');
    final pid = project['id'] as String;
    final id = newId();
    await (await db.connect()).execute(
      Sql.named('''
        INSERT INTO detected_problems (
          id, project_id, detector, fingerprint, title, severity, status, shadow,
          payload, pattern_id, pattern_ver
        ) VALUES (
          @id, @pid, 'traffic_drop', 'traffic_drop', 'Traffic drop', 'high', 'open', TRUE,
          @payload::jsonb, 'traffic_drop', 1
        )
      '''),
      parameters: {
        'id': id,
        'pid': pid,
        'payload': jsonEncode({
          'signal': {'before': 1, 'after': 1, 'window': '1h'},
          'hint': 'Volume fell to 1.00 of the hour-of-week baseline.',
        }),
      },
    );
    await EpisodeStore(db).resolveStaleTrafficDrop(
        projectId: pid, now: DateTime.utc(2026, 12, 31));
    final row = await (await db.connect()).execute(
      Sql.named('SELECT status, payload FROM detected_problems WHERE id = @id'),
      parameters: {'id': id},
    );
    expect(row.first[0], 'resolved');
    final payload = row.first[1] is Map
        ? Map<String, dynamic>.from(row.first[1] as Map)
        : jsonDecode('${row.first[1]}') as Map;
    expect(payload['resolvedReason'], 'stale_detector_logic');
  });
}
