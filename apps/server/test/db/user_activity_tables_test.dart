@Tags(['db'])
library;

import 'package:scout_models/scout_models.dart';
import 'package:scout_server/store/analytics_store.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:scout_server/util/dates.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();
  final store = ScoutStore(db);
  final analytics = AnalyticsStore(db);
  const pid = 'user-activity';
  final now = DateTime.now().toUtc();
  final window = TimeWindow.lastDays(7);

  IngestEvent event({
    required String type,
    required int minutesAgo,
    required String userId,
    required String installId,
    required String sessionId,
    Map<String, dynamic> payload = const {},
  }) =>
      IngestEvent(
        type: type,
        timestamp: now.subtract(Duration(minutes: minutesAgo)).toIso8601String(),
        payload: {
          'environment': 'production',
          'release': '1.0.0',
          'user': {'id': userId, 'sessionId': sessionId},
          'device': {'installId': installId, 'platform': 'ios'},
          'sessionId': sessionId,
          ...payload,
        },
      );

  setUpAll(() async {
    await (await db.connect()).execute(
      "INSERT INTO projects (id, name, slug) VALUES ('user-activity', 'user-activity', 'user-activity')",
    );
    await store.ingestBatch(projectId: pid, keyId: 'k', enrichment: const {}, events: [
      event(
        type: 'session',
        minutesAgo: 20,
        userId: 'install-alice',
        installId: 'install-alice',
        sessionId: 'sess-guest',
        payload: {
          'action': 'start',
          'screen': {'currentRoute': '/login'},
        },
      ),
      event(
        type: 'session',
        minutesAgo: 12,
        userId: 'alice',
        installId: 'install-alice',
        sessionId: 'sess-alice',
        payload: {
          'action': 'start',
          'screen': {'currentRoute': '/home'},
        },
      ),
      event(
        type: 'network',
        minutesAgo: 10,
        userId: 'alice',
        installId: 'install-alice',
        sessionId: 'sess-alice',
        payload: {
          'screen': {'currentRoute': '/home'},
          'network': {'statusCode': 200, 'url': 'https://api.x/me', 'method': 'GET'},
        },
      ),
      event(
        type: 'error',
        minutesAgo: 8,
        userId: 'alice',
        installId: 'install-alice',
        sessionId: 'sess-alice',
        payload: {
          'message': 'home boom',
          'level': 'error',
          'screen': {'currentRoute': '/home'},
        },
      ),
      event(
        type: 'session',
        minutesAgo: 6,
        userId: 'bob',
        installId: 'install-bob',
        sessionId: 'sess-bob',
        payload: {
          'action': 'start',
          'screen': {'currentRoute': '/cart'},
        },
      ),
      event(
        type: 'network',
        minutesAgo: 5,
        userId: 'bob',
        installId: 'install-bob',
        sessionId: 'sess-bob',
        payload: {
          'screen': {'currentRoute': '/cart'},
          'network': {'statusCode': 200, 'url': 'https://api.x/cart', 'method': 'GET'},
        },
      ),
    ]);
  });

  test('listSessions userId returns that user and merged guest sessions only', () async {
    final sessions = await analytics.listSessions(pid, window: window, userId: 'alice', limit: 20);
    final ids = {for (final s in sessions) s['id']};
    expect(ids, containsAll(['sess-alice', 'sess-guest']));
    expect(ids, isNot(contains('sess-bob')));
  });

  test('listUserScreens groups this user visits by screen', () async {
    final screens = await analytics.listUserScreens(pid, 'alice', window: window);
    final byRoute = {for (final s in screens) s['route']: s};
    expect(byRoute.keys, containsAll(['/home', '/login']));
    expect(byRoute.keys, isNot(contains('/cart')));
    expect(byRoute['/home']?['eventCount'], greaterThanOrEqualTo(2));
    expect(byRoute['/home']?['errorCount'], 1);
    expect(byRoute['/home']?['requestCount'], 1);
  });

  test('getUser merges guest events and keeps the profile for an empty window', () async {
    final user = await analytics.getUser(pid, 'alice', window: window);
    expect(user?['eventCount'], 4);
    expect(user?['guestEventCount'], 1);

    final idle = await analytics.getUser(
      pid,
      'alice',
      window: TimeWindow(since: now.add(const Duration(days: 1)).toIso8601String()),
    );
    expect(idle?['eventCount'], 0);
    expect(idle?['firstSeenAt'], isNull);
    expect(idle?['installId'], 'install-alice');
    expect(idle?['platform'], 'ios');

    expect(await analytics.getUser(pid, 'nobody', window: window), isNull);
  });

  test('listEvents userId includes merged guest events', () async {
    final page = await store.listEvents(pid, userId: 'alice', window: window);
    final users = {for (final e in page['events'] as List) (e as Map)['userId']};
    expect(users, {'alice', 'install-alice'});
  });
}
