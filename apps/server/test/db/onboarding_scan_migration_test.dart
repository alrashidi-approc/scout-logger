@Tags(['db'])
library;

import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();

  test('068 creates scan tables and incident_labels columns', () async {
    final conn = await db.connect();
    final tables = await conn.execute('''
      SELECT tablename FROM pg_tables
      WHERE schemaname = 'public'
        AND tablename IN (
          'project_flows', 'onboarding_scans', 'onboarding_reports',
          'pattern_baselines', 'error_clusters', 'noise_suggestions'
        )
    ''');
    expect({for (final r in tables) r[0] as String}, {
      'project_flows',
      'onboarding_scans',
      'onboarding_reports',
      'pattern_baselines',
      'error_clusters',
      'noise_suggestions',
    });
    final cols = await conn.execute('''
      SELECT column_name FROM information_schema.columns
      WHERE table_name = 'incident_labels'
        AND column_name IN ('source', 'confirmed', 'metric')
    ''');
    expect(cols.length, 3);
    final schema = await db.ensureSchema();
    expect(schema.scanReady, isTrue);
  });
}
