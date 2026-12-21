@Tags(['db'])
library;

import 'package:scout_models/scout_models.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:scout_server/util/dates.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();
  final store = ScoutStore(db);
  const pid = 'user-events';
  final now = DateTime.now().toUtc();
  final window = TimeWindow.lastDays(7);

  IngestEvent event({
    required String type,
    required int minutesAgo,
    required String userId,
    required String installId,
    Map<String, dynamic> payload = const {},
  }) =>
      IngestEvent(
        type: type,
        timestamp: now.subtract(Duration(minutes: minutesAgo)).toIso8601String(),
        payload: {
          'environment': 'production',
          'release': '1.0.0',
          'user': {'id': userId, 'sessionId': 's-$userId'},
          'device': {'installId': installId, 'platform': 'ios'},
          'sessionId': 's-$userId',
          ...payload,
        },
      );

  setUpAll(() async {
    await (await db.connect()).execute(
      "INSERT INTO projects (id, name, slug) VALUES ('user-events', 'user-events', 'user-events')",
    );
    await store.ingestBatch(projectId: pid, keyId: 'k', enrichment: const {}, events: [
      event(type: 'log', minutesAgo: 12, userId: 'install-alice', installId: 'install-alice', payload: {
        'message': 'guest before login',
        'level': 'info',
      }),
      event(
        type: 'network',
        minutesAgo: 10,
        userId: 'install-alice',
        installId: 'install-alice',
        payload: {
          'network': {'statusCode': 200, 'url': 'https://api.x/guest', 'method': 'GET'},
        },
      ),
      event(type: 'error', minutesAgo: 8, userId: 'alice', installId: 'install-alice', payload: {
        'message': 'alice boom',
        'level': 'error',
      }),
      event(
        type: 'network',
        minutesAgo: 6,
        userId: 'alice',
        installId: 'install-alice',
        payload: {
          'network': {'statusCode': 500, 'url': 'https://api.x/alice-fail', 'method': 'POST'},
        },
      ),
      event(
        type: 'network',
        minutesAgo: 4,
        userId: 'alice',
        installId: 'install-alice',
        payload: {
          'network': {'statusCode': 200, 'url': 'https://api.x/alice-ok', 'method': 'GET'},
        },
      ),
      event(type: 'log', minutesAgo: 2, userId: 'alice', installId: 'install-alice', payload: {
        'message': 'alice ping',
        'level': 'info',
      }),
      event(
        type: 'network',
        minutesAgo: 3,
        userId: 'bob',
        installId: 'install-bob',
        payload: {
          'network': {'statusCode': 200, 'url': 'https://api.x/bob', 'method': 'GET'},
        },
      ),
    ]);
  });

  List<Map<String, dynamic>> rows(Map<String, dynamic> page) =>
      (page['events'] as List).cast<Map<String, dynamic>>();

  test('listEvents userId returns that user and merged guest activity only', () async {
    final page = await store.listEvents(pid, window: window, view: 'all', userId: 'alice');
    final events = rows(page);
    expect(events, isNotEmpty);
    expect(events.every((e) => e['userId'] == 'alice' || e['userId'] == 'install-alice'), isTrue);
    expect(events.any((e) => e['userId'] == 'bob'), isFalse);
    expect(events.any((e) => (e['message'] as String?) == 'guest before login'), isTrue);
    expect(events.any((e) => (e['networkUrl'] as String?)?.contains('/bob') == true), isFalse);
  });

  test('listEvents userId with type network returns every request for that user', () async {
    final page = await store.listEvents(pid, window: window, view: 'all', type: 'network', userId: 'alice');
    final events = rows(page);
    expect(events, isNotEmpty);
    expect(events.every((e) => e['type'] == 'network'), isTrue);
    expect(events.map((e) => e['networkUrl']).toSet(), containsAll(['https://api.x/alice-fail', 'https://api.x/alice-ok', 'https://api.x/guest']));
    expect(events.any((e) => (e['networkUrl'] as String?)?.contains('/bob') == true), isFalse);
  });

  test('listEvents userId pages with a cursor without leaking another user', () async {
    final first = await store.listEvents(pid, window: window, view: 'all', userId: 'alice', limit: 2);
    expect(rows(first), hasLength(2));
    expect(first['hasMore'], isTrue);
    final cursor = first['nextCursor'] as String?;
    expect(cursor, isNotNull);
    final second = await store.listEvents(pid, window: window, view: 'all', userId: 'alice', limit: 2, cursor: cursor);
    final ids = {...rows(first).map((e) => e['id']), ...rows(second).map((e) => e['id'])};
    expect(ids.length, rows(first).length + rows(second).length);
    expect([...rows(first), ...rows(second)].any((e) => e['userId'] == 'bob'), isFalse);
  });
}
