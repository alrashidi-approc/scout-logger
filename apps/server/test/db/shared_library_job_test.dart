@Tags(['db'])
library;

import 'dart:convert';

import 'package:postgres/postgres.dart';
import 'package:scout_server/patterns/shared_library.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:test/test.dart';

import 'test_db.dart';

void main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();
  final store = ScoutStore(db);

  final local = {
    'id': 'pay_retry',
    'version': 1,
    'family': 'journey',
    'kind': 'journey.sequence',
    'status': 'eligible',
    'origin': 'project',
    'title': 'Users retrying POST /pay after failures',
    'hint': 'Timeouts on /pay',
    'action': 'Check /pay',
    'scope': {
      'groupBy': ['network.method', 'network.route'],
    },
    'match': {
      'steps': [
        {
          'id': 'fail',
          'where': {'type': 'network', 'isError': true, 'network.route': '/pay', 'screen': '/checkout'},
          'count': 3,
          'within': '60s',
        },
      ],
    },
    'minSample': {'sessions': 10, 'exposure': 50},
    'coldStart': {'minSessions': 10, 'minShare': 0.03},
  };

  test('eligible pattern generalizes and trials on projects with confirmed roles', () async {
    final a = await store.createProject(name: 'lib-a', publicUrl: 'http://localhost');
    final b = await store.createProject(name: 'lib-b', publicUrl: 'http://localhost');
    final c = await store.createProject(name: 'lib-c', publicUrl: 'http://localhost');
    final aid = a['id'] as String;
    final bid = b['id'] as String;
    final cid = c['id'] as String;
    final conn = await db.connect();

    for (final pid in [aid, bid]) {
      await conn.execute(
        Sql.named('''
          INSERT INTO project_screens (project_id, canonical_key, display_name)
          VALUES (@pid, '/checkout', 'Checkout')
        '''),
        parameters: {'pid': pid},
      );
      await conn.execute(
        Sql.named('''
          INSERT INTO project_roles (project_id, kind, key, role, source, confidence, confirmed)
          VALUES
            (@pid, 'screen', '/checkout', 'checkout', 'owner', 1, TRUE),
            (@pid, 'endpoint', '/pay', 'payment', 'owner', 1, TRUE)
        '''),
        parameters: {'pid': pid},
      );
    }

    await conn.execute(
      Sql.named('''
        INSERT INTO project_patterns (project_id, pattern_id, version, status, origin, definition)
        VALUES (@pid, 'pay_retry', 1, 'eligible', 'project', @def::jsonb)
      '''),
      parameters: {'pid': aid, 'def': jsonEncode(local)},
    );

    for (var i = 0; i < 10; i++) {
      await conn.execute(
        Sql.named('''
          INSERT INTO detected_problems (
            id, project_id, detector, fingerprint, title, pattern_id, pattern_ver, first_detected_at
          ) VALUES (
            @id, @pid, 'pay_retry', @fp, 'pay retry', 'pay_retry', 1,
            now() - interval '15 days'
          )
        '''),
        parameters: {'id': 'prob-pay-$i', 'pid': aid, 'fp': 'pay_retry|/pay|$i'},
      );
      await conn.execute(
        Sql.named('''
          INSERT INTO problem_feedback (id, project_id, problem_id, pattern_id, pattern_ver, label)
          VALUES (@id, @pid, @prob, 'pay_retry', 1, 'real')
        '''),
        parameters: {'id': 'fb-$i', 'pid': aid, 'prob': 'prob-pay-$i'},
      );
    }

    await SharedLibraryJob(db).runAll();

    final shapes = await conn.execute('SELECT shape::text FROM shared_patterns');
    expect(shapes, isNotEmpty);
    expect(shapes.first[0].toString().contains('/pay'), isFalse);
    expect(shapes.first[0].toString().contains('/checkout'), isFalse);
    expect(shapes.first[0].toString().contains('session_id'), isFalse);

    final trialsB = await conn.execute(
      Sql.named('SELECT 1 FROM shared_pattern_trials WHERE project_id = @pid'),
      parameters: {'pid': bid},
    );
    expect(trialsB, isNotEmpty);

    final trialsC = await conn.execute(
      Sql.named('SELECT 1 FROM shared_pattern_trials WHERE project_id = @pid'),
      parameters: {'pid': cid},
    );
    expect(trialsC, isEmpty);
  });
}
