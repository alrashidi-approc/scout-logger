@Tags(['db'])
library;

import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();

  test('067 creates pattern_session_hits and project_screens', () async {
    final conn = await db.connect();
    final tables = await conn.execute('''
      SELECT tablename FROM pg_tables
      WHERE schemaname = 'public'
        AND tablename IN ('pattern_session_hits', 'project_screens', 'problem_feedback',
                          'project_patterns', 'project_capabilities')
    ''');
    expect({for (final r in tables) r[0] as String}, {
      'pattern_session_hits',
      'project_screens',
      'problem_feedback',
      'project_patterns',
      'project_capabilities',
    });
    final schema = await db.ensureSchema();
    expect(schema.patternsReady, isTrue);
  });

  test('detected_problems has episode columns and open unique index', () async {
    final conn = await db.connect();
    final cols = await conn.execute('''
      SELECT column_name FROM information_schema.columns
      WHERE table_name = 'detected_problems'
        AND column_name IN ('pattern_id', 'pattern_ver', 'def_hash', 'origin', 'dedupe_key',
                            'first_detected_at', 'last_detected_at', 'resolved_at',
                            'runs', 'clear_runs', 'learning', 'suppressed_by')
    ''');
    expect(cols.length, 12);
  });
}
