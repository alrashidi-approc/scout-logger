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

  Future<Response> api(String method, String path, {Object? body}) async {
    return createApp(config: config, store: store)(Request(
      method,
      Uri.parse('http://localhost$path'),
      headers: {
        'X-API-Key': config.dashboardApiKey,
        if (body != null) 'Content-Type': 'application/json',
      },
      body: body == null ? null : jsonEncode(body),
    ));
  }

  test('session timeline adds grouping fields and keeps existing ones', () async {
    final project = await store.createProject(name: 'timeline-api', publicUrl: config.publicUrl);
    final pid = project['id'] as String;
    final conn = await db.connect();
    await conn.execute(
      Sql.named('UPDATE projects SET settings = @s::jsonb WHERE id = @id'),
      parameters: {
        'id': pid,
        's': jsonEncode({
          'sdk': {
            'networkSlowThresholdMs': 2500,
            'networkIgnoreStatusCodes': [409],
            'networkFaultByStatusCode': {'404': 'user'},
            'expectedNetworkResponses': [
              {'method': 'GET', 'path': '/api/card', 'statusCodes': [404]},
            ],
          },
          'friction': {'ignoredEndpoints': ['/api/poll']},
          'issueRules': {'ignoreMessageRegexes': ['noisy']},
        }),
      },
    );
    await conn.execute(
      Sql.named("INSERT INTO project_screens (project_id, canonical_key, display_name) VALUES (@pid, '/home', 'Home base')"),
      parameters: {'pid': pid},
    );

    final now = DateTime.now().toUtc();
    String at(int s) => now.subtract(Duration(seconds: s)).toIso8601String();
    final home = {'route': '/home', 'screenName': '/home', 'navigationType': 'push', 'at': at(30), 'durationMs': 100};
    final next = {'route': '/next', 'screenName': '/next', 'navigationType': 'push', 'at': at(10)};
    IngestEvent event(String type, int s, Map<String, dynamic> payload) => IngestEvent(
          type: type,
          timestamp: at(s),
          payload: {'environment': 'production', 'sessionId': 'tl-1', 'user': {'sessionId': 'tl-1'}, ...payload},
        );
    await store.ingestBatch(projectId: pid, keyId: 'k', enrichment: const {}, events: [
      event('session', 31, {'action': 'start'}),
      event('network', 20, {
        'screen': {'currentRoute': '/home', 'screenName': 'Home'},
        'screenTrail': [home],
        'network': {
          'method': 'POST',
          'url': 'https://api.example.com/api/submit',
          'statusCode': 503,
          'durationMs': '1200',
          'traceId': 'tr-1',
          'hasResponse': true,
          'curl': 'curl secret',
          'response': {'headers': {'CONTENT-TYPE': 'application/json'}, 'body': 'body'},
        },
      }),
      event('span', 15, {'action': {'name': 'tap_save'}, 'screenTrail': [home]}),
      event('error', 8, {'message': 'noisy failure', 'level': 'error', 'screenTrail': [home, next]}),
      event('network', 5, {
        'network': {'method': 'GET', 'path': '/legacy', 'statusCode': 200, 'durationMs': 'abc'},
      }),
    ]);

    final res = await api('GET', '/api/projects/$pid/sessions/tl-1/timeline');
    expect(res.statusCode, 200);
    final session = (jsonDecode(await res.readAsString()) as Map)['session'] as Map;
    expect(session.keys, containsAll(['id', 'startedAt', 'timeline', 'friction', 'events', 'eventCount']));
    expect(session['eventsTruncated'], false);

    final events = (session['events'] as List).cast<Map>();
    final post = events.firstWhere((e) => e['method'] == 'POST');
    expect(post['durationMs'], 1200);
    expect(post['contentType'], 'application/json');
    expect(post['traceId'], 'tr-1');
    expect(post['hasResponse'], true);
    expect(post['failureKind'], 'http_error');
    expect(post['screenRoute'], '/home');
    expect(post['screenName'], 'Home');
    expect(post.containsKey('payload'), isFalse);
    expect(jsonEncode(post), isNot(contains('curl')));

    final legacy = events.firstWhere((e) => e['method'] == 'GET');
    expect(legacy['networkUrl'], '/legacy');
    expect(legacy['durationMs'], isNull);
    expect(events.firstWhere((e) => e['type'] == 'span')['actionName'], 'tap_save');
    expect(events.firstWhere((e) => e['type'] == 'session')['sessionAction'], 'start');
    expect(events.firstWhere((e) => e['type'] == 'error')['ignoredByProject'], true);

    final trail = (session['screenTrail'] as List).cast<Map>();
    expect(trail.map((t) => t['route']), ['/home', '/next']);
    expect(trail.first.keys.toSet(), {'route', 'screenName', 'navigationType', 'at'});

    expect((session['screens'] as List).single, {
      'canonicalKey': '/home',
      'displayName': 'Home base',
      'aliasOf': null,
      'aliasConfirmed': false,
    });
    final cfg = session['timelineConfig'] as Map;
    expect(cfg.keys.toSet(), {
      'expectedNetworkResponses',
      'networkFaultByStatusCode',
      'networkIgnoreStatusCodes',
      'networkSlowThresholdMs',
      'ignoredEndpoints',
    });
    expect(cfg['networkSlowThresholdMs'], 2500);
    expect(cfg['networkIgnoreStatusCodes'], [409]);
    expect(cfg['ignoredEndpoints'], ['/api/poll']);

    final limited = await store.sessionTimelineEvents(pid, 'tl-1', limit: 2);
    expect(limited.events, hasLength(2));
    expect(limited.truncated, true);
  });

  test('screen trail falls back to navigation breadcrumbs', () async {
    final project = await store.createProject(name: 'timeline-crumbs', publicUrl: config.publicUrl);
    final pid = project['id'] as String;
    final now = DateTime.now().toUtc().toIso8601String();
    await store.ingestBatch(projectId: pid, keyId: 'k', enrichment: const {}, events: [
      IngestEvent(type: 'log', timestamp: now, payload: {
        'sessionId': 'tl-2',
        'message': 'hi',
        'breadcrumbs': [
          {'type': 'navigation', 'route': '/a', 'timestamp': now, 'navigationType': 'push'},
          {'type': 'log', 'route': '/a', 'timestamp': now},
        ],
      }),
    ]);
    final detail = await store.sessionTimelineEvents(pid, 'tl-2');
    expect(detail.screenTrail.map((t) => t['route']), ['/a']);
  });

  test('redacts secrets on ingest and on legacy read', () async {
    final project = await store.createProject(name: 'timeline-redact', publicUrl: config.publicUrl);
    final pid = project['id'] as String;
    final conn = await db.connect();
    await conn.execute(
      Sql.named('UPDATE projects SET settings = @s::jsonb WHERE id = @id'),
      parameters: {
        'id': pid,
        's': jsonEncode({
          'redaction': {
            'extraKeys': ['employeeBadge'],
          },
        }),
      },
    );
    const secretUrl =
        'https://api.example.com/outbox?securityPassword=SYNTH_PASS_1&civilId=SYNTH_CIVIL_1&employeeBadge=SYNTH_BADGE_1';
    final now = DateTime.now().toUtc().toIso8601String();
    await store.ingestBatch(projectId: pid, keyId: 'k', enrichment: const {}, events: [
      IngestEvent(type: 'session', timestamp: now, payload: {
        'action': 'start',
        'sessionId': 'tl-redact',
        'user': {'sessionId': 'tl-redact'},
        'screen': {'currentRoute': secretUrl},
      }),
      IngestEvent(type: 'network', timestamp: now, payload: {
        'sessionId': 'tl-redact',
        'user': {'sessionId': 'tl-redact'},
        'message': 'GET $secretUrl',
        'network': {'method': 'GET', 'url': secretUrl, 'statusCode': 200, 'durationMs': 10},
        'breadcrumbs': [
          {
            'type': 'http',
            'url': secretUrl,
            'message': 'GET $secretUrl',
            'label': 'GET $secretUrl',
            'name': 'GET $secretUrl',
          },
        ],
        'screenTrail': [
          {'route': secretUrl, 'at': now, 'navigationType': 'push'},
        ],
      }),
    ]);

    Future<void> expectMasked(String body) async {
      expect(body, isNot(contains('SYNTH_PASS_1')));
      expect(body, isNot(contains('SYNTH_CIVIL_1')));
      expect(body, isNot(contains('SYNTH_BADGE_1')));
    }

    final timeline = await api('GET', '/api/projects/$pid/sessions/tl-redact/timeline');
    expect(timeline.statusCode, 200);
    await expectMasked(await timeline.readAsString());

    final eventId = (await (await db.connect()).execute(
      Sql.named("SELECT id FROM events WHERE project_id = @pid AND type = 'network' LIMIT 1"),
      parameters: {'pid': pid},
    ))
        .first[0] as String;
    final detail = await api('GET', '/api/projects/$pid/events/$eventId');
    expect(detail.statusCode, 200);
    await expectMasked(await detail.readAsString());

    final leak = {
      'message': 'GET $secretUrl',
      'network': {'url': secretUrl, 'method': 'GET'},
      'breadcrumbs': [
        {'url': secretUrl, 'message': secretUrl, 'label': secretUrl, 'name': secretUrl},
      ],
      'screenTrail': [
        {'route': secretUrl},
      ],
      'redaction': {'v': 1, 'n': 1},
    };
    await conn.execute(
      Sql.named('UPDATE events SET message = @m, payload = @p::jsonb, route = @r WHERE id = @id'),
      parameters: {'m': 'GET $secretUrl', 'p': jsonEncode(leak), 'r': secretUrl, 'id': eventId},
    );
    await conn.execute(
      Sql.named('UPDATE event_details SET payload = @p::jsonb WHERE event_id = @id'),
      parameters: {'p': jsonEncode(leak), 'id': eventId},
    );

    final timeline2 = await api('GET', '/api/projects/$pid/sessions/tl-redact/timeline');
    await expectMasked(await timeline2.readAsString());
    final detail2 = await api('GET', '/api/projects/$pid/events/$eventId');
    await expectMasked(await detail2.readAsString());
  });
}
