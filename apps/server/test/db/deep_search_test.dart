@Tags(['db'])
library;

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:scout_server/util/dates.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();
  final store = ScoutStore(db);

  test('advanced search matches message, route, and user id', () async {
    await (await db.connect()).execute("INSERT INTO projects (id, name, slug) VALUES ('deep', 'deep', 'deep')");
    final now = DateTime.now().toUtc();
    await store.ingestBatch(projectId: 'deep', keyId: 'k', enrichment: const {}, events: [
      IngestEvent(
        type: 'network',
        timestamp: now.toIso8601String(),
        payload: {
          'message': 'POST /orders',
          'level': 'info',
          'user': {'id': 'user-9', 'phone': '+966511122233', 'email': 'alice@example.com'},
          'screen': {'currentRoute': '/checkout'},
          'network': {
            'url': 'https://api.test/orders',
            'method': 'POST',
            'statusCode': 201,
            'request': {'body': '{"sku":"ORD-7781-JSON"}'},
            'response': {'body': '{"ref":"REF-4412-JSON"}'},
          },
        },
      ),
    ]);

    final window = TimeWindow.lastDays(7);
    final message = await store.searchLogs('deep', q: 'POST /orders', window: window);
    final route = await store.searchLogs('deep', q: '/checkout', window: window);
    final user = await store.searchLogs('deep', q: 'user-9', window: window);
    final body = await store.searchLogs('deep', q: 'ORD-7781-JSON', window: window);
    final phone = await store.searchLogs('deep', q: '511122233', window: window);
    final miss = await store.searchLogs('deep', q: 'zzznomatch', window: window);

    expect((message['events'] as List).single['matchSnippet'], contains('POST /orders'));
    expect((route['events'] as List), isNotEmpty);
    expect((user['events'] as List).single['userId'], 'user-9');
    expect(body['events'], isEmpty);
    expect(phone['events'], isEmpty);
    expect(miss['events'], isEmpty);

    final plan = await db.pool.runTx((tx) async {
      await tx.execute('SET LOCAL enable_seqscan = off');
      final rows = await tx.execute(
        Sql.named("EXPLAIN SELECT 1 FROM events WHERE search_text ILIKE '%' || @q::text || '%'"),
        parameters: {'q': 'zzznomatch'},
      );
      return rows.map((r) => r[0]).join('\n');
    });
    expect(plan, contains('events_search_text_trgm'));
  });
}
