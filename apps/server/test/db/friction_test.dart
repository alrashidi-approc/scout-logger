@Tags(['db'])
library;

import 'package:postgres/postgres.dart';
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
  const pid = 'fr';
  final now = DateTime.now().toUtc();

  IngestEvent event(String sessionId, String type, int minutesAgo, Map<String, dynamic> payload) => IngestEvent(
        type: type,
        timestamp: now.subtract(Duration(minutes: minutesAgo)).toIso8601String(),
        payload: {
          'environment': 'production',
          'release': '1.0.0',
          'user': {'id': 'alice', 'sessionId': sessionId},
          'device': {'installId': 'i1', 'platform': 'ios'},
          'sessionId': sessionId,
          ...payload,
        },
      );

  setUpAll(() async {
    await (await db.connect()).execute(
      Sql.named('INSERT INTO projects (id, name, slug) VALUES (@id, @id, @id)'),
      parameters: {'id': pid},
    );
    await store.ingestBatch(projectId: pid, keyId: 'k', enrichment: const {}, events: [
      event('loop', 'session', 40, {'action': 'start'}),
      event('loop', 'log', 39, {
        'message': 'nav',
        'level': 'info',
        'screenTrail': [
          {'route': '/pay', 'navigationType': 'push', 'durationMs': 800},
          {'route': '/otp', 'navigationType': 'push', 'durationMs': 800},
          {'route': '/pay', 'navigationType': 'pop', 'durationMs': 800},
          {'route': '/otp', 'navigationType': 'push', 'durationMs': 800},
          {'route': '/pay', 'navigationType': 'pop', 'durationMs': 800},
        ],
      }),
      event('loop', 'session', 38, {'action': 'end', 'durationMs': 120000}),
      event('drop', 'session', 30, {'action': 'start'}),
      event('drop', 'error', 29, {'message': 'checkout failed', 'level': 'error', 'screen': {'currentRoute': '/checkout'}}),
      event('drop', 'session', 28, {'action': 'end', 'durationMs': 60000}),
      event('ok', 'session', 20, {'action': 'start'}),
      event('ok', 'log', 19, {
        'message': 'nav',
        'level': 'info',
        'screenTrail': [
          {'route': '/home', 'navigationType': 'push', 'durationMs': 900},
          {'route': '/search', 'navigationType': 'push', 'durationMs': 900},
        ],
      }),
      event('ok', 'network', 18, {
        'network': {'url': 'https://api.x/search', 'method': 'GET', 'statusCode': 200, 'durationMs': 80, 'hasResponse': true},
      }),
      event('ok', 'session', 17, {'action': 'end', 'durationMs': 40000}),
    ]);
  });

  test('session timeline reports a navigation loop', () async {
    final session = await analytics.sessionTimeline(pid, 'loop');
    expect(session, isNotNull);
    final kinds = [
      for (final s in (session!['friction'] as List? ?? const []))
        if (s is Map) s['kind'],
    ];
    expect(kinds, contains('nav_loop'));
  });

  test('session timeline reports drop-off after an error', () async {
    final session = await analytics.sessionTimeline(pid, 'drop');
    expect(session, isNotNull);
    final kinds = [
      for (final s in (session!['friction'] as List? ?? const []))
        if (s is Map) s['kind'],
    ];
    expect(kinds, contains('drop_off'));
  });

  test('healthy session has no friction signals', () async {
    final session = await analytics.sessionTimeline(pid, 'ok');
    expect(session, isNotNull);
    expect(session!['friction'], isEmpty);
  });

  test('friction summary counts affected sessions by kind', () async {
    final summary = await analytics.frictionSummary(pid, window: TimeWindow.lastDays(7));
    expect(summary['frictionSessions'], 2);
    final byKind = Map<String, dynamic>.from(summary['byKind'] as Map);
    expect(byKind['nav_loop'], 1);
    expect(byKind['drop_off'], 1);
    final ids = [
      for (final s in (summary['sessions'] as List))
        if (s is Map) s['id'],
    ];
    expect(ids, containsAll(['loop', 'drop']));
    expect(ids, isNot(contains('ok')));
  });

  test('friction summary stores kinds on the session row', () async {
    await analytics.frictionSummary(pid, window: TimeWindow.lastDays(7));
    final rows = await (await db.connect()).execute(
      Sql.named('SELECT id, friction_kinds, friction_stale FROM app_sessions WHERE project_id = @pid ORDER BY id'),
      parameters: {'pid': pid},
    );
    final byId = {
      for (final r in rows) r[0] as String: (kinds: (r[1] as List).cast<String>(), stale: r[2] as bool),
    };
    expect(byId['loop']?.kinds, contains('nav_loop'));
    expect(byId['drop']?.kinds, contains('drop_off'));
    expect(byId['ok']?.kinds, isEmpty);
    expect(byId.values.every((s) => s.stale == false), isTrue);
  });

  test('a later event restales the session and the next summary picks it up', () async {
    await analytics.frictionSummary(pid, window: TimeWindow.lastDays(7));
    await store.ingestBatch(projectId: pid, keyId: 'k', enrichment: const {}, events: [
      event('ok', 'log', 16, {
        'message': 'nav',
        'level': 'info',
        'screenTrail': [
          {'route': '/home', 'navigationType': 'push', 'durationMs': 900},
          {'route': '/search', 'navigationType': 'push', 'durationMs': 16000},
        ],
      }),
    ]);
    final stale = await (await db.connect()).execute(
      Sql.named("SELECT friction_stale FROM app_sessions WHERE project_id = @pid AND id = 'ok'"),
      parameters: {'pid': pid},
    );
    expect(stale.first[0], isTrue);

    final summary = await analytics.frictionSummary(pid, window: TimeWindow.lastDays(7));
    expect(summary['frictionSessions'], 3);
    final byKind = Map<String, dynamic>.from(summary['byKind'] as Map);
    expect(byKind['long_dwell'], 1);
    final ok = [
      for (final s in (summary['sessions'] as List))
        if (s is Map && s['id'] == 'ok') s,
    ].single;
    expect(ok['kinds'], contains('long_dwell'));
  });
}
