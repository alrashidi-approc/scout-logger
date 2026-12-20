@Tags(['db'])
library;

import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();

  test('069 creates role and shared-library tables', () async {
    final conn = await db.connect();
    final tables = await conn.execute('''
      SELECT tablename FROM pg_tables
      WHERE schemaname = 'public'
        AND tablename IN ('project_roles', 'shared_patterns', 'shared_pattern_trials')
    ''');
    expect({for (final r in tables) r[0] as String}, {
      'project_roles',
      'shared_patterns',
      'shared_pattern_trials',
    });
    final cols = await conn.execute('''
      SELECT column_name FROM information_schema.columns
      WHERE table_name = 'shared_patterns'
        AND column_name IN ('id', 'version', 'shape', 'origin_project_count', 'status', 'created_at')
    ''');
    expect(cols.length, 6);
    final schema = await db.ensureSchema();
    expect(schema.rolesReady, isTrue);
  });
}
