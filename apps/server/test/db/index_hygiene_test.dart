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

  Future<Object?> one(String sql, [Map<String, dynamic>? params]) async {
    final rows = params == null
        ? await (await db.connect()).execute(sql)
        : await (await db.connect()).execute(Sql.named(sql), parameters: params);
    return rows.firstOrNull?[0];
  }

  test('events.received_at exists, defaults, and matches created_at on ingest', () async {
    expect(
      await one("""
        SELECT 1 FROM information_schema.columns
        WHERE table_name = 'events' AND column_name = 'received_at'
      """),
      isNotNull,
    );
    await (await db.connect()).execute("INSERT INTO projects (id, name, slug) VALUES ('hygiene', 'hygiene', 'hygiene')");
    await store.ingestBatch(projectId: 'hygiene', keyId: 'k', enrichment: const {}, events: [
      IngestEvent(
        type: 'log',
        timestamp: DateTime.now().toUtc().toIso8601String(),
        payload: {
          'message': 'hygiene ping',
          'level': 'info',
          'user': {'id': 'u-hygiene'},
          'network': {'url': 'https://api.test/hygiene', 'method': 'GET'},
        },
      ),
    ]);
    final row = (await (await db.connect()).execute(
      Sql.named('''
        SELECT received_at, created_at, search_text
        FROM events WHERE project_id = @pid
      '''),
      parameters: {'pid': 'hygiene'},
    )).first;
    expect(row[0], isNotNull);
    expect((row[0] as DateTime).difference(row[1] as DateTime).inSeconds.abs(), lessThan(2));
    final search = row[2] as String;
    expect(search.length, lessThanOrEqualTo(1024));
    expect(search, contains('hygiene ping'));
    expect(search, contains('u-hygiene'));
  });

  test('keeps one events trigram GIN and a received_at BRIN', () async {
    expect(await one("SELECT to_regclass('events_search_text_trgm')::text"), 'events_search_text_trgm');
    expect(await one("SELECT to_regclass('events_search_trgm')::text"), isNull);
    expect(await one("SELECT to_regclass('events_received_at_brin')::text"), 'events_received_at_brin');
    final method = await one('''
      SELECT am.amname
      FROM pg_class c
      JOIN pg_am am ON am.oid = c.relam
      WHERE c.relname = 'events_received_at_brin'
    ''');
    expect(method, 'brin');
  });

  test('listEvents still finds message, route, and user id', () async {
    final window = TimeWindow.lastDays(7);
    for (final q in ['hygiene ping', 'api.test/hygiene', 'u-hygiene']) {
      final page = await store.listEvents('hygiene', q: q, window: window);
      expect(page['events'], isNotEmpty, reason: q);
    }
  });

  test('backfill rewrites a fat legacy search_text document', () async {
    await (await db.connect()).execute(
      Sql.named('''
        UPDATE events
        SET search_text = @fat
        WHERE project_id = @pid
      '''),
      parameters: {
        'pid': 'hygiene',
        'fat': '{"sku":"ORD-LEGACY-BODY","email":"alice@example.com"}${'x' * 2000}',
      },
    );
    await (await db.connect()).execute("DELETE FROM backfills WHERE name IN ('event_search_text', 'event_search_text_narrow')");
    expect(await store.searchTextBackfillPending(), isTrue);
    var n = 0;
    for (var i = 0; i < 20; i++) {
      n = await store.backfillSearchText();
      if (n <= 0) break;
    }
    expect(n, 0);
    await store.markSearchTextBackfillDone();
    final text = await one(
      'SELECT search_text FROM events WHERE project_id = @pid',
      {'pid': 'hygiene'},
    ) as String;
    expect(text, contains('hygiene ping'));
    expect(text, isNot(contains('ORD-LEGACY-BODY')));
    expect(text, isNot(contains('alice@example.com')));
    expect(text.length, lessThanOrEqualTo(1024));
  });
}
