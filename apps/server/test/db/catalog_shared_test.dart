@Tags(['db'])
library;

import 'dart:convert';

import 'package:postgres/postgres.dart';
import 'package:scout_server/patterns/pattern_catalog.dart';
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
    'match': {
      'steps': [
        {
          'id': 'fail',
          'where': {'type': 'network', 'isError': true, 'network.route': r'$role.payment'},
        },
      ],
    },
  };

  test('trial loads only on the trial project; promoted loads everywhere; bad shape skipped', () async {
    final a = await store.createProject(name: 'shared-a', publicUrl: 'http://localhost');
    final b = await store.createProject(name: 'shared-b', publicUrl: 'http://localhost');
    final aid = a['id'] as String;
    final bid = b['id'] as String;
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        INSERT INTO shared_patterns (id, version, shape, origin_project_count, status)
        VALUES ('shared_pay_fail', 1, @shape::jsonb, 1, 'trial')
      '''),
      parameters: {'shape': jsonEncode(shape)},
    );
    await conn.execute(
      Sql.named('''
        INSERT INTO shared_pattern_trials (shared_id, project_id, status)
        VALUES ('shared_pay_fail', @pid, 'trial')
      '''),
      parameters: {'pid': aid},
    );

    expect((await loadEffectivePatterns(db, aid)).map((p) => p.id), contains('shared_pay_fail'));
    expect((await loadEffectivePatterns(db, bid)).map((p) => p.id), isNot(contains('shared_pay_fail')));

    await conn.execute("UPDATE shared_patterns SET status = 'promoted' WHERE id = 'shared_pay_fail'");
    expect((await loadEffectivePatterns(db, bid)).map((p) => p.id), contains('shared_pay_fail'));

    await conn.execute(
      Sql.named('''
        INSERT INTO shared_patterns (id, version, shape, origin_project_count, status)
        VALUES ('shared_bad', 1, @shape::jsonb, 1, 'promoted')
      '''),
      parameters: {
        'shape': jsonEncode({
          ...shape,
          'id': 'shared_bad',
          'match': {
            'steps': [
              {'id': 'fail', 'where': {'network.route': '/pay'}},
            ],
          },
        }),
      },
    );
    expect((await loadEffectivePatterns(db, aid)).map((p) => p.id), isNot(contains('shared_bad')));
  });
}
