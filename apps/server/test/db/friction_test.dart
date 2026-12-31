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

  IngestEvent event(String sessionId, String type, int minutesAgo,
          Map<String, dynamic> payload) =>
      IngestEvent(
        type: type,
        timestamp:
            now.subtract(Duration(minutes: minutesAgo)).toIso8601String(),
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
    await store
        .ingestBatch(projectId: pid, keyId: 'k', enrichment: const {}, events: [
      event('loop', 'session', 40, {'action': 'start'}),
      event('loop', 'log', 39, {
        'message': 'nav',
        'level': 'info',
        'screenTrail': [
          {
            'route': '/pay',
            'navigationType': 'push',
            'durationMs': 800,
            'at': now
                .subtract(const Duration(minutes: 39, seconds: 8))
                .toIso8601String()
          },
          {
            'route': '/otp',
            'navigationType': 'push',
            'durationMs': 800,
            'at': now
                .subtract(const Duration(minutes: 39, seconds: 7))
                .toIso8601String()
          },
          {
            'route': '/pay',
            'navigationType': 'pop',
            'durationMs': 800,
            'at': now
                .subtract(const Duration(minutes: 39, seconds: 6))
                .toIso8601String()
          },
          {
            'route': '/otp',
            'navigationType': 'push',
            'durationMs': 800,
            'at': now
                .subtract(const Duration(minutes: 39, seconds: 5))
                .toIso8601String()
          },
          {
            'route': '/pay',
            'navigationType': 'pop',
            'durationMs': 800,
            'at': now
                .subtract(const Duration(minutes: 39, seconds: 4))
                .toIso8601String()
          },
        ],
      }),
      IngestEvent(
        type: 'network',
        timestamp: now
            .subtract(const Duration(minutes: 39, seconds: 6))
            .toIso8601String(),
        payload: {
          'environment': 'production',
          'release': '1.0.0',
          'user': {'id': 'alice', 'sessionId': 'loop'},
          'device': {'installId': 'i1', 'platform': 'ios'},
          'sessionId': 'loop',
          'network': {
            'url': 'https://api.x/pay',
            'method': 'POST',
            'statusCode': 500,
            'durationMs': 80,
            'hasResponse': true,
          },
        },
      ),
      event('loop', 'session', 38, {'action': 'end', 'durationMs': 120000}),
      event('drop', 'session', 30, {'action': 'start'}),
      event('drop', 'error', 29, {
        'message': 'checkout failed',
        'level': 'error',
        'screen': {'currentRoute': '/checkout'}
      }),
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
        'network': {
          'url': 'https://api.x/search',
          'method': 'GET',
          'statusCode': 200,
          'durationMs': 80,
          'hasResponse': true
        },
      }),
      event('ok', 'session', 17, {'action': 'end', 'durationMs': 40000}),
      for (var i = 0; i < 8; i++)
        event('ok$i', 'session', 15, {'action': 'start'}),
      for (var i = 0; i < 8; i++)
        event('ok$i', 'log', 14, {
          'message': 'nav',
          'level': 'info',
          'screenTrail': [
            {
              'route': '/home',
              'navigationType': 'push',
              'durationMs': 900,
              'at': now.subtract(const Duration(minutes: 14)).toIso8601String()
            },
          ],
        }),
      for (var i = 0; i < 8; i++)
        event('ok$i', 'session', 13, {'action': 'end', 'durationMs': 20000}),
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
    await analytics.backfillSessionFriction(limit: 200);
    final summary =
        await analytics.frictionSummary(pid, window: TimeWindow.lastDays(7));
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
    final loop = [
      for (final s in (summary['sessions'] as List))
        if (s is Map && s['id'] == 'loop') s,
    ].single;
    expect(loop['startedAt'], isNotEmpty);
    expect(loop.containsKey('durationMs'), isTrue);
    expect(loop.containsKey('isActive'), isTrue);
    expect(loop.containsKey('userId'), isFalse);
    final groups = [
      for (final g in (summary['groups'] as List? ?? const []))
        if (g is Map) g,
    ];
    expect(groups, isNotEmpty);
    expect(groups.first['severity'], isNotEmpty);
    expect(groups.first['diagnosis'], isNotEmpty);
    final loopGroup = groups.firstWhere((g) => g['kind'] == 'nav_loop');
    expect('${loopGroup['diagnosis']}', isNot(contains('no response')));
  });

  test('friction summary stores kinds on the session row', () async {
    await analytics.backfillSessionFriction(limit: 200);
    final rows = await (await db.connect()).execute(
      Sql.named(
          'SELECT id, friction_kinds, friction_stale FROM app_sessions WHERE project_id = @pid ORDER BY id'),
      parameters: {'pid': pid},
    );
    final byId = {
      for (final r in rows)
        r[0] as String: (
          kinds: List<String>.from(r[1] as List),
          stale: r[2] as bool
        ),
    };
    expect(byId['loop']?.kinds, contains('nav_loop'));
    expect(byId['drop']?.kinds, contains('drop_off'));
    expect(byId['ok']?.kinds, isEmpty);
    expect(byId.values.every((s) => s.stale == false), isTrue);
  });

  test('a later event restales the session and the next summary picks it up',
      () async {
    await analytics.backfillSessionFriction(limit: 200);
    await store
        .ingestBatch(projectId: pid, keyId: 'k', enrichment: const {}, events: [
      event('ok', 'log', 16, {
        'message': 'nav',
        'level': 'info',
        'screenTrail': [
          {'route': '/home', 'navigationType': 'push', 'durationMs': 900},
          {'route': '/search', 'navigationType': 'push', 'durationMs': 16000},
        ],
      }),
    ]);
    final dirty = await (await db.connect()).execute(
      Sql.named(
          "SELECT 1 FROM session_dirty WHERE project_id = @pid AND session_id = 'ok'"),
      parameters: {'pid': pid},
    );
    expect(dirty, isNotEmpty);

    final pending =
        await analytics.frictionSummary(pid, window: TimeWindow.lastDays(7));
    expect((pending['pendingRecompute'] as num) > 0, isTrue);
    await analytics.backfillSessionFriction(limit: 200);
    final summary =
        await analytics.frictionSummary(pid, window: TimeWindow.lastDays(7));
    expect(summary['frictionSessions'], 2);
    final byKind = Map<String, dynamic>.from(summary['byKind'] as Map);
    expect(byKind['long_dwell'], isNull);
    final ok = [
      for (final s in (summary['sessions'] as List))
        if (s is Map && s['id'] == 'ok') s,
    ];
    expect(ok, isEmpty);
  });

  test('session timeline and friction summary agree on kinds', () async {
    await analytics.backfillSessionFriction(limit: 200);
    final summary =
        await analytics.frictionSummary(pid, window: TimeWindow.lastDays(7));
    for (final id in ['loop', 'drop', 'ok']) {
      final timeline = await analytics.sessionTimeline(pid, id);
      final timelineKinds = {
        for (final s in (timeline?['friction'] as List? ?? const []))
          if (s is Map) '${s['kind']}',
      };
      final stored = [
        for (final s in (summary['sessions'] as List))
          if (s is Map && s['id'] == id) s,
      ];
      final summaryKinds = stored.isEmpty
          ? <String>{}
          : {
              for (final k in (stored.single['kinds'] as List? ?? const []))
                '$k'
            };
      expect(timelineKinds, summaryKinds, reason: id);
    }
  });

  test('stored rows with detector version 3 are recomputed to version 4',
      () async {
    await analytics.backfillSessionFriction(limit: 200);
    await (await db.connect()).execute(
      Sql.named('''
        UPDATE app_sessions
        SET friction_detector_version = 3, friction_stale = false
        WHERE project_id = @pid AND id = 'loop'
      '''),
      parameters: {'pid': pid},
    );
    final pending =
        await analytics.frictionSummary(pid, window: TimeWindow.lastDays(7));
    expect((pending['pendingRecompute'] as num) > 0, isTrue);
    await analytics.backfillSessionFriction(limit: 200);
    final rows = await (await db.connect()).execute(
      Sql.named(
          "SELECT friction_detector_version, friction_kinds FROM app_sessions WHERE project_id = @pid AND id = 'loop'"),
      parameters: {'pid': pid},
    );
    expect(rows.first[0], 4);
    expect(List<String>.from(rows.first[1] as List), contains('nav_loop'));
  });

  test(
      'changing expected-network settings restales sessions and the next summary reflects it',
      () async {
    const dropPid = 'fr-exp';
    await (await db.connect()).execute(
      Sql.named('INSERT INTO projects (id, name, slug) VALUES (@id, @id, @id)'),
      parameters: {'id': dropPid},
    );
    await store.ingestBatch(
        projectId: dropPid,
        keyId: 'k',
        enrichment: const {},
        events: [
          event('img', 'session', 12, {'action': 'start'}),
          event('img', 'network', 11, {
            'network': {
              'url': 'https://api.x/pay',
              'method': 'POST',
              'statusCode': 500,
              'durationMs': 40,
              'hasResponse': true,
            },
          }),
          event('img', 'session', 10, {'action': 'end', 'durationMs': 20000}),
        ]);
    await analytics.backfillSessionFriction(limit: 200);
    final before = await analytics.frictionSummary(dropPid,
        window: TimeWindow.lastDays(7));
    expect(before['frictionSessions'], 1);

    await store.updateProjectSettings(dropPid, {
      'sdk': {
        'expectedNetworkResponses': [
          {
            'method': 'POST',
            'path': '/pay',
            'statusCodes': [500],
            'label': 'Pay 500 is expected'
          },
        ],
      },
    });
    await store.lastReclassify;
    final stale = await (await db.connect()).execute(
      Sql.named(
          "SELECT friction_stale FROM app_sessions WHERE project_id = @pid AND id = 'img'"),
      parameters: {'pid': dropPid},
    );
    expect(stale.first[0], isTrue);

    await analytics.backfillSessionFriction(limit: 200);
    final after = await analytics.frictionSummary(dropPid,
        window: TimeWindow.lastDays(7));
    expect(after['frictionSessions'], 0);
    final kinds = [
      for (final s in ((await analytics.sessionTimeline(
              dropPid, 'img'))?['friction'] as List? ??
          const []))
        if (s is Map) s['kind'],
    ];
    expect(kinds, isNot(contains('drop_off')));
  });

  test(
      'settings.friction ignoredEndpoints and hubScreens persist and restale friction',
      () async {
    const hubPid = 'fr-hub';
    await (await db.connect()).execute(
      Sql.named('INSERT INTO projects (id, name, slug) VALUES (@id, @id, @id)'),
      parameters: {'id': hubPid},
    );
    await store.ingestBatch(
        projectId: hubPid,
        keyId: 'k',
        enrichment: const {},
        events: [
          event('slow', 'session', 9, {'action': 'start'}),
          event('slow', 'network', 8, {
            'network': {
              'url': 'https://api.x/ssn-details',
              'method': 'GET',
              'statusCode': 200,
              'durationMs': 22000,
              'hasResponse': true,
            },
          }),
          event('slow', 'network', 8, {
            'network': {
              'url': 'https://api.x/ssn-details',
              'method': 'GET',
              'statusCode': 200,
              'durationMs': 40,
              'hasResponse': true,
            },
          }),
          event('slow', 'session', 7, {'action': 'end', 'durationMs': 20000}),
        ]);
    await analytics.backfillSessionFriction(limit: 200);
    final before =
        await analytics.frictionSummary(hubPid, window: TimeWindow.lastDays(7));
    expect(before['frictionSessions'], 1);

    final saved = await store.updateProjectSettings(hubPid, {
      'friction': {
        'ignoredEndpoints': ['/ssn-details'],
        'hubScreens': ['/list'],
      },
    });
    expect((saved['friction'] as Map)['ignoredEndpoints'],
        contains('/ssn-details'));
    expect((saved['friction'] as Map)['hubScreens'], contains('/list'));
    final got = await store.getProjectSettings(hubPid);
    expect(
        (got['friction'] as Map)['ignoredEndpoints'], contains('/ssn-details'));
    expect((got['friction'] as Map)['hubScreens'], contains('/list'));

    final stale = await (await db.connect()).execute(
      Sql.named(
          "SELECT friction_stale FROM app_sessions WHERE project_id = @pid AND id = 'slow'"),
      parameters: {'pid': hubPid},
    );
    expect(stale.first[0], isTrue);

    await analytics.backfillSessionFriction(limit: 200);
    final after =
        await analytics.frictionSummary(hubPid, window: TimeWindow.lastDays(7));
    expect(after['frictionSessions'], 0);
  });
}
