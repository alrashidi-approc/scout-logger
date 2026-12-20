@Tags(['db'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';
import 'package:scout_server/patterns/shared_library.dart';
import 'package:test/test.dart';

import 'test_db.dart';

void main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();

  test('export writes promoted shapes without project ids', () async {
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
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        INSERT INTO shared_patterns (id, version, shape, origin_project_count, status)
        VALUES ('shared_pay_fail', 1, @shape::jsonb, 3, 'promoted')
      '''),
      parameters: {'shape': jsonEncode(shape)},
    );
    final out = Directory.systemTemp.createTempSync('shared-export');
    addTearDown(() => out.deleteSync(recursive: true));
    final n = await exportSharedPatterns(db, out.path);
    expect(n, 1);
    final file = File('${out.path}/shared_pay_fail.json');
    expect(file.existsSync(), isTrue);
    final text = file.readAsStringSync();
    expect(text.contains('project_id'), isFalse);
    final decoded = jsonDecode(text) as Map<String, dynamic>;
    expect(validateSharedShape(decoded), isNull);
  });
}
