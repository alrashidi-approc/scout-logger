@Tags(['db'])
library;

import 'package:scout_server/store/scout_store.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();
  final store = ScoutStore(db);

  test('createProject stores privacy defaults for new projects', () async {
    final project = await store.createProject(name: 'priv-${DateTime.now().microsecondsSinceEpoch}', publicUrl: 'http://localhost');
    final config = await store.getClientConfig(project['id'] as String);
    final sdk = config['sdk'] as Map;
    expect(sdk['networkLogScope'], 'errorsAndSlow');
    expect(sdk['captureSuccessBodies'], isFalse);
  });
}
