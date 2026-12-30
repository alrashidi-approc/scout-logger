@Tags(['db'])
library;

import 'dart:convert';

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';
import 'package:scout_server/app.dart';
import 'package:scout_server/config/server_config.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();
  final store = ScoutStore(db);
  final config = ServerConfig(
    host: '127.0.0.1',
    port: 8080,
    dbConfig: db.config,
    dashboardApiKey: 'k' * 32,
    publicUrl: 'http://localhost:8080',
    geoEnabled: false,
    dashboardWebDir: '',
    dashboardWebPath: 'scout/dashboard',
    jwtSecret: 'a' * 64,
    jwtSessionTtlDays: 1,
    jwtRememberTtlDays: 30,
    smtpHost: '',
    smtpPort: 587,
    smtpUser: '',
    smtpPassword: '',
    smtpFrom: '',
    smtpAllowInsecure: false,
    encryptionKey: 'b' * 64,
    platformOwnerEmail: 'owner@test.com',
    slackSigningSecret: '',
  );

  Future<Response> api(String path) async =>
      createApp(config: config, store: store)(
        Request(
          'GET',
          Uri.parse('http://localhost$path'),
          headers: {'X-API-Key': config.dashboardApiKey},
        ),
      );

  Future<Map<String, dynamic>> body(Response res) async =>
      jsonDecode(await res.readAsString()) as Map<String, dynamic>;

  final now = DateTime.now().toUtc();
  String at(Duration ago) => now.subtract(ago).toIso8601String();

  IngestEvent ev(String sid, String type, Duration ago,
          Map<String, dynamic> payload) =>
      IngestEvent(
        type: type,
        timestamp: at(ago),
        payload: {
          'environment': 'production',
          'sessionId': sid,
          'user': {'sessionId': sid, 'id': 'synth-user'},
          ...payload,
        },
      );

  Future<String> project(String name) async {
    final p =
        await store.createProject(name: name, publicUrl: config.publicUrl);
    return p['id'] as String;
  }

  test('filters sessions by screen, display name, endpoint, and id prefix',
      () async {
    final pid = await project('sess-filter');
    final other = await project('sess-other');
    final conn = await db.connect();
    await conn.execute(
      Sql.named(
          "INSERT INTO project_screens (project_id, canonical_key, display_name) VALUES (@pid, '/ViewLeavePermission', 'View Leave Permission')"),
      parameters: {'pid': pid},
    );

    Future<void> seed(String projectId, String sid, String screen, String path,
        {String method = 'POST', int status = 200, String? userEmail}) async {
      await store.ingestBatch(
        projectId: projectId,
        keyId: 'k',
        enrichment: const {},
        events: [
          ev(sid, 'session', const Duration(minutes: 8), {'action': 'start'}),
          ev(sid, 'log', const Duration(minutes: 7), {
            'message': 'opened $screen',
            'level': 'info',
            'screen': {'currentRoute': screen},
          }),
          ev(sid, 'network', const Duration(minutes: 6), {
            'screen': {'currentRoute': screen},
            'network': {
              'method': method,
              'url': 'https://api.example.com$path',
              'statusCode': status,
            },
            if (userEmail != null)
              'user': {'email': userEmail, 'id': 'synth-user'},
          }),
          ev(sid, 'session', const Duration(minutes: 5), {'action': 'end'}),
        ],
      );
    }

    await seed(
        pid, 'sess-leave-01', '/ViewLeavePermission', '/api/leave/submit');
    await seed(pid, 'sess-home-02', '/home_screen', '/api/orders',
        method: 'GET');
    await seed(pid, 'pct_session', '/home_screen', '/api/pct_under');
    await seed(
        other, 'other-leave-01', '/ViewLeavePermission', '/api/leave/submit');
    await seed(pid, 'sess-secret', '/home_screen', '/api/ok',
        userEmail: 'hidden.person@example.test');
    await store.ingestBatch(
      projectId: pid,
      keyId: 'k',
      enrichment: const {},
      events: [
        ev('sess-msg', 'session', const Duration(minutes: 4),
            {'action': 'start'}),
        ev('sess-msg', 'log', const Duration(minutes: 3), {
          'message': 'token /secret-only-in-message',
          'level': 'info',
          'screen': {'currentRoute': '/home_screen'},
        }),
        ev('sess-msg', 'session', const Duration(minutes: 2),
            {'action': 'end'}),
      ],
    );

    Future<List<String>> ids(String q) async {
      final res = await api('/api/projects/$pid/sessions?days=7&$q');
      final raw = await res.readAsString();
      expect(res.statusCode, 200, reason: raw);
      final data = jsonDecode(raw) as Map<String, dynamic>;
      return [
        for (final s in data['sessions'] as List) s['id'] as String,
      ];
    }

    expect(await ids('screen=ViewLeavePermission'), ['sess-leave-01']);
    expect(await ids('screen=View Leave Permission'), ['sess-leave-01']);
    expect(await ids('endpoint=/api/leave'), ['sess-leave-01']);
    expect(await ids('endpoint=POST /api/leave'), ['sess-leave-01']);
    expect(await ids('endpoint=GET /api/leave'), isEmpty);
    expect(await ids('session=sess-leave'), ['sess-leave-01']);
    expect(
        await ids('screen=home_screen&endpoint=/api/orders'), ['sess-home-02']);
    expect(await ids('screen=ab%zz'), isEmpty);
    expect(await ids('endpoint=/api/pct_under'), ['pct_session']);
    expect(await ids('screen=hidden.person'), isEmpty);
    expect(await ids('endpoint=secret-only-in-message'), isEmpty);
    expect(await ids('session=hidden'), isEmpty);

    final isolated = await api(
        '/api/projects/$other/sessions?days=7&screen=ViewLeavePermission');
    expect(
        [for (final s in (await body(isolated))['sessions'] as List) s['id']],
        ['other-leave-01']);

    expect(
        (await api('/api/projects/$pid/sessions?days=8&screen=home'))
            .statusCode,
        422);
    expect(
        ((await body(await api(
                    '/api/projects/$pid/sessions?days=8&screen=home')))['error']
                as String)
            .contains('7 days'),
        isTrue);
    expect(
        (await api('/api/projects/$pid/sessions?screen=ab')).statusCode, 422);

    final def =
        await api('/api/projects/$pid/sessions?screen=ViewLeavePermission');
    expect(def.statusCode, 200);
  });

  test('filtered pagination walks candidate batches without gaps', () async {
    final pid = await project('sess-page');
    final events = <IngestEvent>[];
    for (var i = 0; i < 210; i++) {
      final sid = 'pg-${i.toString().padLeft(3, '0')}';
      final ago = Duration(minutes: 210 - i);
      events.add(ev(sid, 'session', ago, {'action': 'start'}));
      events.add(ev(sid, 'log', ago - const Duration(seconds: 1), {
        'message': 'nav',
        'level': 'info',
        'screen': {
          'currentRoute': i < 10 ? '/target_screen' : '/other_screen',
        },
      }));
      events.add(ev(
          sid, 'session', ago - const Duration(seconds: 2), {'action': 'end'}));
    }
    for (var i = 0; i < events.length; i += 100) {
      await store.ingestBatch(
          projectId: pid,
          keyId: 'k',
          enrichment: const {},
          events: events.sublist(
              i, i + 100 > events.length ? events.length : i + 100));
    }

    final first = await api(
        '/api/projects/$pid/sessions?days=7&screen=target_screen&limit=50');
    expect(first.statusCode, 200);
    final a = await body(first);
    expect(a['sessions'], isEmpty);
    expect(a['pagination']['hasMore'], isTrue);
    expect(a['pagination']['nextCursor'], startsWith('f:'));

    final second = await api(
        '/api/projects/$pid/sessions?days=7&screen=target_screen&limit=50&cursor=${Uri.encodeQueryComponent(a['pagination']['nextCursor'] as String)}');
    final b = await body(second);
    final ids = [for (final s in b['sessions'] as List) s['id'] as String];
    expect(ids, hasLength(10));
    expect(ids.toSet(), hasLength(10));
    expect(ids, containsAll(['pg-000', 'pg-009']));
  });

  test('scanLimited when a session has more than 100 events', () async {
    final pid = await project('sess-trunc');
    await store.ingestBatch(
      projectId: pid,
      keyId: 'k',
      enrichment: const {},
      events: [
        ev('trunc-1', 'session', const Duration(minutes: 5),
            {'action': 'start'}),
        for (var i = 0; i < 101; i++)
          ev('trunc-1', 'log', Duration(minutes: 4, seconds: i), {
            'message': 'n$i',
            'level': 'info',
            'screen': {'currentRoute': '/home_screen'},
          }),
        ev('trunc-1', 'session', const Duration(minutes: 1), {'action': 'end'}),
      ],
    );
    final res =
        await api('/api/projects/$pid/sessions?days=7&screen=home_screen');
    expect(res.statusCode, 200);
    expect((await body(res))['scanLimited'], isTrue);
  });

  test('hideEmpty keeps errors, open sessions, and stale stored 0s', () async {
    final pid = await project('sess-empty');
    final conn = await db.connect();
    await store.ingestBatch(
      projectId: pid,
      keyId: 'k',
      enrichment: const {},
      events: [
        ev('empty-0', 'session', const Duration(seconds: 30),
            {'action': 'start'}),
        ev('empty-0', 'session', const Duration(seconds: 30),
            {'action': 'end'}),
        ev('stale-0', 'session', const Duration(minutes: 3),
            {'action': 'start'}),
        ev('stale-0', 'log', const Duration(minutes: 2), {
          'message': 'later',
          'level': 'info',
          'screen': {'currentRoute': '/home_screen'},
        }),
        ev('stale-0', 'session', const Duration(minutes: 2), {'action': 'end'}),
        ev('err-0', 'session', const Duration(seconds: 20),
            {'action': 'start'}),
        ev('err-0', 'error', const Duration(seconds: 20), {
          'message': 'boom',
          'level': 'error',
        }),
        ev('err-0', 'session', const Duration(seconds: 20), {'action': 'end'}),
        ev('open-0', 'session', const Duration(seconds: 10),
            {'action': 'start'}),
      ],
    );
    await conn.execute(
      Sql.named(
          "UPDATE app_sessions SET duration_ms = 0, ended_at = started_at WHERE project_id = @pid AND id IN ('empty-0','stale-0','err-0')"),
      parameters: {'pid': pid},
    );

    Future<Set<String>> ids({required bool hide}) async {
      final res = await api(
          '/api/projects/$pid/sessions?days=7${hide ? '&hideEmpty=true' : ''}');
      expect(res.statusCode, 200);
      return {
        for (final s in (await body(res))['sessions'] as List)
          s['id'] as String,
      };
    }

    expect(await ids(hide: false),
        containsAll(['empty-0', 'stale-0', 'err-0', 'open-0']));
    final hidden = await ids(hide: true);
    expect(hidden.contains('empty-0'), isFalse);
    expect(hidden, containsAll(['stale-0', 'err-0', 'open-0']));

    final stale = ((await body(await api(
                '/api/projects/$pid/sessions?days=7&hideEmpty=true')))[
            'sessions'] as List)
        .cast<Map>()
        .firstWhere((s) => s['id'] == 'stale-0');
    expect((stale['durationMs'] as num) >= 1000, isTrue);
  });

  test('EXPLAIN uses session and event indexes', () async {
    final conn = await db.connect();
    final sessions = await conn.execute('''
      EXPLAIN (ANALYZE, BUFFERS)
      SELECT s.id FROM app_sessions s
      WHERE s.project_id = 'explain'
        AND s.started_at >= now() - interval '7 days'
        AND s.started_at < now()
      ORDER BY s.started_at DESC, s.id DESC
      LIMIT 100
    ''');
    final events = await conn.execute('''
      EXPLAIN (ANALYZE, BUFFERS)
      SELECT e.type FROM unnest(ARRAY['s1']::text[]) AS c(sid)
      CROSS JOIN LATERAL (
        SELECT type FROM events
        WHERE project_id = 'explain' AND session_id = c.sid
        ORDER BY occurred_at DESC
        LIMIT 101
      ) e
    ''');
    final sessionPlan = sessions.map((r) => r[0]).join('\n');
    final eventPlan = events.map((r) => r[0]).join('\n');
    expect(
        sessionPlan.contains('app_sessions_project_started') ||
            sessionPlan.contains('Index'),
        isTrue,
        reason: sessionPlan);
    expect(
        eventPlan.contains('events_project_session') ||
            eventPlan.contains('Index'),
        isTrue,
        reason: eventPlan);
  });

  test('default mainAction skips expected, ignored, and media writes',
      () async {
    final pid = await project('sess-action');
    await store.updateProjectSettings(pid, {
      'sdk': {
        'expectedNetworkResponses': [
          {
            'method': 'POST',
            'path': '/EPAMobileAppServices/api/empCardImageM',
            'statusCodes': [404],
          },
          {
            'method': 'POST',
            'path': 'empCardShort',
            'statusCodes': [404],
          },
          {
            'method': 'POST',
            'path':
                'https://api.example.com/EPAMobileAppServices/api/empCardUrl',
            'statusCodes': [404],
          },
        ],
        'networkIgnoreStatusCodes': [418],
      },
      'friction': {
        'ignoredEndpoints': ['/api/sync'],
      },
    });

    Future<void> seed(String sid, List<IngestEvent> extra) => store.ingestBatch(
          projectId: pid,
          keyId: 'k',
          enrichment: const {},
          events: [
            ev(sid, 'session', const Duration(minutes: 8), {'action': 'start'}),
            ev(sid, 'log', const Duration(minutes: 7), {
              'message': 'open',
              'level': 'info',
              'screen': {'currentRoute': '/home_screen'},
            }),
            ...extra,
            ev(sid, 'session', const Duration(minutes: 5), {'action': 'end'}),
          ],
        );

    IngestEvent net(String sid, String path,
            {String method = 'GET',
            int status = 200,
            String? contentType,
            Duration ago = const Duration(minutes: 6)}) =>
        ev(sid, 'network', ago, {
          'screen': {'currentRoute': '/home_screen'},
          'network': {
            'method': method,
            'url': 'https://api.example.com$path',
            'statusCode': status,
            if (contentType != null) 'contentType': contentType,
          },
        });

    await seed('card-full', [
      net('card-full', '/EPAMobileAppServices/api/empCardImageM',
          method: 'POST', status: 404),
      net('card-full', '/api/profile',
          method: 'POST', ago: const Duration(minutes: 6, seconds: 10)),
    ]);
    await seed('card-short', [
      net('card-short', '/api/empCardShort', method: 'POST', status: 404),
      net('card-short', '/api/profile',
          method: 'POST', ago: const Duration(minutes: 6, seconds: 10)),
    ]);
    await seed('card-url', [
      net('card-url', '/EPAMobileAppServices/api/empCardUrl',
          method: 'POST', status: 404),
      net('card-url', '/api/profile',
          method: 'POST', ago: const Duration(minutes: 6, seconds: 10)),
    ]);
    await seed('card-503', [
      net('card-503', '/EPAMobileAppServices/api/empCardImageM',
          method: 'POST', status: 404),
      net('card-503', '/EPAMobileAppServices/api/empCardImageM',
          method: 'POST',
          status: 503,
          ago: const Duration(minutes: 6, seconds: 5)),
    ]);
    await seed('card-only', [
      net('card-only', '/EPAMobileAppServices/api/empCardImageM',
          method: 'POST', status: 404),
    ]);
    await seed('ignored-ep', [
      net('ignored-ep', '/api/sync', method: 'POST', status: 503),
      net('ignored-ep', '/api/profile',
          method: 'POST', ago: const Duration(minutes: 6, seconds: 10)),
    ]);
    await seed('ignored-st', [
      net('ignored-st', '/api/tea', method: 'POST', status: 418),
      net('ignored-st', '/api/profile',
          method: 'POST', ago: const Duration(minutes: 6, seconds: 10)),
    ]);
    await seed('media-1', [
      net('media-1', '/static/banner.png',
          method: 'POST', contentType: 'image/png'),
      net('media-1', '/api/profile',
          method: 'POST', ago: const Duration(minutes: 6, seconds: 10)),
    ]);

    final conn = await db.connect();
    final stored = await conn.execute(
      Sql.named(
          "SELECT route FROM events WHERE project_id = @pid AND session_id = 'card-full' AND type = 'network' AND status_code = 404"),
      parameters: {'pid': pid},
    );
    final storedRoute = stored.first[0].toString();
    expect(storedRoute.contains('://'), isFalse);
    expect(storedRoute.contains('empCardImageM'), isTrue);

    final detail = await store.sessionTimelineEvents(pid, 'card-full');
    final visits = groupSessionTimeline(
      events: detail.events,
      screenTrail: detail.screenTrail,
      config: SessionTimelineConfig.fromJson(detail.timelineConfig),
    );
    final card = [
      for (final v in visits)
        for (final i in v.items)
          if ((i.url ?? i.path ?? '').contains('empCardImageM')) i
    ].single;
    expect(card.isExpected, isTrue);

    Future<Map<String, dynamic>> actionOf(String sid) async {
      final res = await api('/api/projects/$pid/sessions?days=7');
      expect(res.statusCode, 200);
      final row = ((await body(res))['sessions'] as List)
          .cast<Map>()
          .firstWhere((s) => s['id'] == sid);
      return Map<String, dynamic>.from(row['mainAction'] as Map);
    }

    for (final sid in ['card-full', 'card-short', 'card-url']) {
      final action = await actionOf(sid);
      expect(action['label'], 'profile', reason: sid);
      expect(action['result'], isNot('failed'), reason: sid);
    }
    final failed = await actionOf('card-503');
    expect(failed['label'], contains('empCardImageM'));
    expect(failed['result'], 'failed');
    expect(failed['statusCode'], 503);
    final fallback = await actionOf('card-only');
    expect(fallback['result'], 'screen');
    for (final sid in ['ignored-ep', 'ignored-st', 'media-1']) {
      expect((await actionOf(sid))['label'], 'profile', reason: sid);
    }
  });

  test('endpoint filter summarizes the matched request', () async {
    final pid = await project('sess-endpoint-sum');
    await store.updateProjectSettings(pid, {
      'sdk': {
        'expectedNetworkResponses': [
          {
            'method': 'GET',
            'path': '/api/empCardImageM',
            'statusCodes': [404],
          },
        ],
      },
    });

    Future<void> seed(String sid, Map<String, dynamic> network) =>
        store.ingestBatch(
          projectId: pid,
          keyId: 'k',
          enrichment: const {},
          events: [
            ev(sid, 'session', const Duration(minutes: 4), {'action': 'start'}),
            ev(sid, 'log', const Duration(minutes: 3), {
              'message': 'open',
              'level': 'info',
              'screen': {'currentRoute': '/home_screen'},
            }),
            ev(sid, 'network', const Duration(minutes: 2), {
              'screen': {'currentRoute': '/home_screen'},
              'network': network,
            }),
            ev(sid, 'session', const Duration(minutes: 1), {'action': 'end'}),
          ],
        );

    await seed('ep-write', {
      'method': 'POST',
      'url': 'https://api.example.com/api/leave/submit',
      'statusCode': 200,
    });
    await seed('ep-get', {
      'method': 'GET',
      'url': 'https://api.example.com/api/orders',
      'statusCode': 200,
    });
    await seed('ep-expected', {
      'method': 'GET',
      'url': 'https://api.example.com/api/empCardImageM',
      'statusCode': 404,
    });
    await seed('ep-post-card', {
      'method': 'POST',
      'url': 'https://api.example.com/api/empCardImageM',
      'statusCode': 200,
    });

    Future<Map<String, dynamic>> row(String q, String sid) async {
      final res = await api('/api/projects/$pid/sessions?days=7&$q');
      expect(res.statusCode, 200);
      return Map<String, dynamic>.from(((await body(res))['sessions'] as List)
          .cast<Map>()
          .firstWhere((s) => s['id'] == sid));
    }

    final write = await row('endpoint=/api/leave', 'ep-write');
    expect(write['mainAction']['label'], 'submit');
    final get = await row('endpoint=/api/orders', 'ep-get');
    expect(get['mainAction']['label'], 'orders');
    expect(get['mainAction']['statusCode'], 200);
    final expected = await row('endpoint=empCardImageM', 'ep-expected');
    expect(expected['mainAction']['result'], 'expected');
    expect(expected['mainAction']['statusCode'], 404);
    final prefixed = await api(
        '/api/projects/$pid/sessions?days=7&endpoint=POST /api/orders');
    expect((await body(prefixed))['sessions'], isEmpty);
    final methodHit = await row('endpoint=POST /api/leave', 'ep-write');
    expect(methodHit['id'], 'ep-write');
  });
}
