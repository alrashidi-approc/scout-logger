@Tags(['db'])
library;

import 'package:scout_server/scan/chunk_reader.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();

  test('reads one hour of non-heartbeat events and omits identity fields', () async {
    final conn = await db.connect();
    await conn.execute("INSERT INTO projects (id, name, slug) VALUES ('scan_chunk', 'scan_chunk', 'scan_chunk')");
    await conn.execute('''
      INSERT INTO events (id, project_id, type, occurred_at, session_id, payload, is_heartbeat)
      VALUES ('e1', 'scan_chunk', 'network', '2026-12-20T10:05:00Z', 's1',
              '{"screen":{"currentRoute":"/pay"},"network":{"method":"GET","url":"/pay"},
                "breadcrumbs":[{"type":"log","message":"noise"},{"type":"lifecycle","message":"background"},
                               {"type":"action","message":"tap"},{"type":"net","message":"Went offline"}]}', false)
    ''');
    final chunk = await readEventChunk(
      db: db,
      projectId: 'scan_chunk',
      from: DateTime.utc(2026, 12, 20, 10),
      to: DateTime.utc(2026, 12, 20, 11),
    );
    expect(chunk.events, hasLength(1));
    expect(chunk.events.single.containsKey('userId'), isFalse);
    expect(chunk.events.single['sessionId'], 's1');
    final crumbs = (chunk.events.single['payload'] as Map)['breadcrumbs'] as List;
    expect(crumbs.map((c) => (c as Map)['message']), ['background', 'tap', 'Went offline']);

    final screens = await readEventChunk(
      db: db,
      projectId: 'scan_chunk',
      from: DateTime.utc(2026, 12, 20, 10),
      to: DateTime.utc(2026, 12, 20, 11),
      screensOnly: true,
    );
    expect(screens.events.single['payload'], {
      'screen': {'currentRoute': '/pay'},
    });
  });
}
