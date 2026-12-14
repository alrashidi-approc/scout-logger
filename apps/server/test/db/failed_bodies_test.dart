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

  test('success body is dropped on ingest when the project disallows it', () async {
    await (await db.connect()).execute(
      Sql.named("INSERT INTO projects (id, name, slug, settings) VALUES ('fb', 'fb', 'fb', @s::jsonb)"),
      parameters: {
        's': '{"sdk":{"captureSuccessBodies":false,"captureFailedBodies":true,"maxFailedBodyBytes":2048}}',
      },
    );
    await store.ingestBatch(
      projectId: 'fb',
      keyId: 'k',
      enrichment: const {},
      events: [
        IngestEvent(
          type: 'network',
          timestamp: DateTime.now().toUtc().toIso8601String(),
          payload: {
            'network': {
              'method': 'GET',
              'url': 'https://api.test/ok',
              'statusCode': 200,
              'hasResponse': true,
              'response': {'body': '{"email":"keep@example.com"}'},
            },
          },
        ),
        IngestEvent(
          type: 'network',
          timestamp: DateTime.now().toUtc().toIso8601String(),
          payload: {
            'network': {
              'method': 'POST',
              'url': 'https://api.test/fail',
              'statusCode': 500,
              'hasResponse': true,
              'response': {'body': '{"email":"fail@example.com","pad":"${'z' * 3000}"}'},
            },
          },
        ),
      ],
    );

    final rows = await (await db.connect()).execute(
      '''
        SELECT d.payload FROM events e
        JOIN event_details d ON d.event_id = e.id
        WHERE e.project_id = 'fb'
        ORDER BY e.status_code
      ''',
    );
    Map asMap(dynamic v) => v is Map ? Map<String, dynamic>.from(v) : {};
    final success = asMap(rows.first[0]);
    final failed = asMap(rows.last[0]);
    expect(((success['network'] as Map)['response'] as Map?)?['body'], isNull);
    final failedBody = ((failed['network'] as Map)['response'] as Map)['body'] as String;
    expect(failedBody.length, lessThanOrEqualTo(2048));
    expect(failedBody, isNot(contains('fail@example.com')));
  });

  test('client config exposes failed-body defaults', () async {
    final config = await store.getClientConfig('fb');
    final sdk = config['sdk'] as Map;
    expect(sdk['captureFailedBodies'], isTrue);
    expect(sdk['captureSuccessBodies'], isFalse);
    expect(sdk['maxFailedBodyBytes'], 2048);
  });
}
