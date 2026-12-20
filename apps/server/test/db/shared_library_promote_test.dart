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

  final shape = {
    'id': 'shared_pay_fail',
    'version': 1,
    'family': 'journey',
    'kind': 'journey.sequence',
    'status': 'shadow',
    'origin': 'shared',
    'title_en': 'Failures on payment',
    'title_ar': 'إخفاقات على الدفع',
    'hint_en': 'Payment failures',
    'hint_ar': 'إخفاقات الدفع',
    'action_en': 'Check payment',
    'action_ar': 'تحقق من الدفع',
    'match': {
      'steps': [
        {
          'id': 'fail',
          'where': {'type': 'network', 'isError': true, 'network.route': r'$role.payment'},
        },
      ],
    },
  };

  Future<void> seedEligible(Session conn, String pid, {required int real, required int falseAlarm}) async {
    await conn.execute(
      Sql.named('''
        INSERT INTO project_roles (project_id, kind, key, role, source, confidence, confirmed)
        VALUES (@pid, 'endpoint', '/pay', 'payment', 'owner', 1, TRUE)
        ON CONFLICT DO NOTHING
      '''),
      parameters: {'pid': pid},
    );
    await conn.execute(
      Sql.named('''
        INSERT INTO shared_pattern_trials (shared_id, project_id, status)
        VALUES ('shared_pay_fail', @pid, 'trial')
        ON CONFLICT DO NOTHING
      '''),
      parameters: {'pid': pid},
    );
    await conn.execute(
      Sql.named('''
        INSERT INTO detected_problems (
          id, project_id, detector, fingerprint, title, pattern_id, pattern_ver, first_detected_at
        ) VALUES (
          @id, @pid, 'shared_pay_fail', @fp, 'pay fail', 'shared_pay_fail', 1,
          now() - interval '15 days'
        )
        ON CONFLICT DO NOTHING
      '''),
      parameters: {'id': 'prob-$pid', 'pid': pid, 'fp': 'shared_pay_fail|$pid'},
    );
    await conn.execute(
      Sql.named('DELETE FROM problem_feedback WHERE project_id = @pid AND pattern_id = @pat'),
      parameters: {'pid': pid, 'pat': 'shared_pay_fail'},
    );
    var n = 0;
    for (var i = 0; i < real; i++) {
      await conn.execute(
        Sql.named('''
          INSERT INTO problem_feedback (id, project_id, problem_id, pattern_id, pattern_ver, label)
          VALUES (@id, @pid, @prob, 'shared_pay_fail', 1, 'real')
        '''),
        parameters: {'id': 'fb-$pid-${n++}', 'pid': pid, 'prob': 'prob-$pid'},
      );
    }
    for (var i = 0; i < falseAlarm; i++) {
      await conn.execute(
        Sql.named('''
          INSERT INTO problem_feedback (id, project_id, problem_id, pattern_id, pattern_ver, label)
          VALUES (@id, @pid, @prob, 'shared_pay_fail', 1, 'false_alarm')
        '''),
        parameters: {'id': 'fb-$pid-${n++}', 'pid': pid, 'prob': 'prob-$pid'},
      );
    }
  }

  Future<String> status(Session conn) async {
    final rows = await conn.execute("SELECT status FROM shared_patterns WHERE id = 'shared_pay_fail'");
    return rows.first[0] as String;
  }

  test('two eligible stay trial; three promote; two low precision demote', () async {
    final a = await store.createProject(name: 'promo-a', publicUrl: 'http://localhost');
    final b = await store.createProject(name: 'promo-b', publicUrl: 'http://localhost');
    final c = await store.createProject(name: 'promo-c', publicUrl: 'http://localhost');
    final aid = a['id'] as String;
    final bid = b['id'] as String;
    final cid = c['id'] as String;
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        INSERT INTO shared_patterns (id, version, shape, origin_project_count, status)
        VALUES ('shared_pay_fail', 1, @shape::jsonb, 1, 'trial')
      '''),
      parameters: {'shape': jsonEncode(shape)},
    );

    await seedEligible(conn, aid, real: 10, falseAlarm: 0);
    await seedEligible(conn, bid, real: 10, falseAlarm: 0);
    await SharedLibraryJob(db).runAll();
    expect(await status(conn), 'trial');

    await seedEligible(conn, cid, real: 10, falseAlarm: 0);
    await SharedLibraryJob(db).runAll();
    expect(await status(conn), 'promoted');

    await seedEligible(conn, aid, real: 5, falseAlarm: 5);
    await seedEligible(conn, bid, real: 5, falseAlarm: 5);
    await SharedLibraryJob(db).runAll();
    expect(await status(conn), 'demoted');
  });
}
