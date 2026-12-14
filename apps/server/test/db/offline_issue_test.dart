@Tags(['db'])
library;

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();
  final store = ScoutStore(db);

  test('offline-flagged network events do not open an issue', () async {
    await (await db.connect()).execute(
      "INSERT INTO projects (id, name, slug) VALUES ('off', 'off', 'off')",
    );
    await store.ingestBatch(
      projectId: 'off',
      keyId: 'k',
      enrichment: const {},
      events: [
        IngestEvent(
          type: 'network',
          timestamp: DateTime.now().toUtc().toIso8601String(),
          payload: {
            'level': 'error',
            'device': {'isOnline': false, 'connectivity': 'none', 'installId': 'd1'},
            'network': {
              'method': 'GET',
              'url': 'https://api.test/pay',
              'hasResponse': false,
              'error': 'SocketException',
              'failure': {
                'kind': 'device_offline',
                'connectivity': {'type': 'none', 'isOnline': false},
              },
            },
          },
        ),
      ],
    );
    final issues = await (await db.connect()).execute("SELECT id FROM issues WHERE project_id = 'off'");
    expect(issues, isEmpty);
  });
}
