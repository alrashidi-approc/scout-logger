@Tags(['db'])
library;

import 'package:scout_server/detectors/backtest.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();
  final store = ScoutStore(db);

  test('incident_labels and detection_runs exist; seed writes both prod incidents', () async {
    final conn = await db.connect();
    for (final table in ['incident_labels', 'detection_runs']) {
      final rows = await conn.execute("SELECT 1 FROM information_schema.tables WHERE table_name = '$table'");
      expect(rows, isNotEmpty, reason: table);
    }

    final project = await store.createProject(name: 's4-backtest', publicUrl: 'http://localhost');
    final pid = project['id'] as String;
    await seedProdIncidentLabels(db, pid);
    final labels = await conn.execute("SELECT kind FROM incident_labels WHERE project_id = '$pid' ORDER BY kind");
    expect([for (final r in labels) r[0]], ['egypt_peak', 'epa_crash_rise']);

    await recordDetectionRun(db, projectId: pid, report: const BacktestReport(precision: 1, recall: 0.5, timeToDetect: Duration(minutes: 30), notes: ['epa_crash_rise']));
    final runs = await conn.execute("SELECT precision, recall FROM detection_runs WHERE project_id = '$pid'");
    expect(runs, hasLength(1));
  });
}
