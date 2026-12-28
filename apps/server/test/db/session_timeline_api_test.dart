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
}
