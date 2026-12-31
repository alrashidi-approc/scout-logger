@Tags(['db'])
library;

import 'dart:convert';

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';
import 'package:scout_server/app.dart';
import 'package:scout_server/config/server_config.dart';
import 'package:scout_server/patterns/journey_runner.dart';
import 'package:scout_server/store/analytics_store.dart';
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

  test('GET catalog after ingest, merge, unmerge, and PUT unknown critical screen', () async {
    final project = await store.createProject(name: 'screens-api', publicUrl: config.publicUrl);
    final pid = project['id'] as String;
    final now = DateTime.now().toUtc();
    IngestEvent event(String sid, String type, int secondsAgo, Map<String, dynamic> payload) => IngestEvent(
          type: type,
          timestamp: now.subtract(Duration(seconds: secondsAgo)).toIso8601String(),
          payload: {
            'environment': 'production',
            'sessionId': sid,
            'user': {'sessionId': sid},
            ...payload,
          },
        );
    await store.ingestBatch(projectId: pid, keyId: 'k', enrichment: const {}, events: [
      event('scr-1', 'session', 20, {'action': 'start', 'screen': {'currentRoute': '/login'}}),
      event('scr-1', 'log', 15, {
        'message': 'nav',
        'level': 'info',
        'screen': {'currentRoute': '/login_screen'},
      }),
      event('scr-1', 'session', 5, {'action': 'end'}),
    ]);
    final analytics = AnalyticsStore(db, patternsEnabled: true);
    await analytics.backfillSessionFriction();
    await analytics.backfillJourneyHits();

    final listed = await api('GET', '/api/projects/$pid/screens');
    expect(listed.statusCode, 200);
    final body = jsonDecode(await listed.readAsString()) as Map<String, dynamic>;
    final screens = (body['screens'] as List).cast<Map>();
    expect(screens.map((s) => s['canonicalKey']), containsAll(['/login', '/login_screen']));
    expect(jsonEncode(body).contains('scr-1'), isFalse);
    final suggestions = (body['suggestions'] as List).cast<Map>();
    expect(suggestions, isNotEmpty);

    final merged = await api('POST', '/api/projects/$pid/screens/merge', body: {'keep': '/login', 'alias': '/login_screen'});
    expect(merged.statusCode, 200);
    final afterMerge = jsonDecode(await (await api('GET', '/api/projects/$pid/screens')).readAsString()) as Map;
    final alias = (afterMerge['screens'] as List).cast<Map>().firstWhere((s) => s['canonicalKey'] == '/login_screen');
    expect(alias['aliasOf'], '/login');

    final unmerged = await api('POST', '/api/projects/$pid/screens/unmerge', body: {'alias': '/login_screen'});
    expect(unmerged.statusCode, 200);

    final bad = await api('PUT', '/api/projects/$pid/patterns/critical-screens', body: {
      'criticalScreens': ['/not-in-catalog'],
    });
    expect(bad.statusCode, 400);

    final ok = await api('PUT', '/api/projects/$pid/patterns/critical-screens', body: {
      'criticalScreens': ['/login'],
    });
    expect(ok.statusCode, 200);
    final got = jsonDecode(await (await api('GET', '/api/projects/$pid/patterns/critical-screens')).readAsString()) as Map;
    expect(got['criticalScreens'], ['/login']);
  });

  test('GET screens omits unnamed routes and critical screens reject them', () async {
    final project = await store.createProject(name: 'screens-junk', publicUrl: config.publicUrl);
    final pid = project['id'] as String;
    await (await db.connect()).execute(
      Sql.named('''
        INSERT INTO project_screens (project_id, canonical_key, display_name) VALUES
          (@pid, '/home', '/home'),
          (@pid, \$\$instance of 'dialogroute<dynamic>'\$\$, \$\$instance of 'dialogroute<dynamic>'\$\$),
          (@pid, '/settings', 'DialogRoute'),
          (@pid, 'aya<ka>', 'Aya<ka>'),
          (@pid, 'ayb<ka>', 'Ayb<ka>'),
          (@pid, 'zqa<void>', 'Zqa<void>'),
          (@pid, '_wr<xha>', '_wR<xha>')
      '''),
      parameters: {'pid': pid},
    );
    expect(screenMergeSuggestions(['aya<ka>', 'ayb<ka>']), isNotEmpty);
    final listed = await api('GET', '/api/projects/$pid/screens');
    expect(listed.statusCode, 200);
    final body = jsonDecode(await listed.readAsString()) as Map<String, dynamic>;
    expect((body['screens'] as List).map((s) => (s as Map)['canonicalKey']), ['/home']);
    expect(body['suggestions'], isEmpty);

    final bad = await api('PUT', '/api/projects/$pid/patterns/critical-screens', body: {
      'criticalScreens': ["instance of 'dialogroute<dynamic>'", 'aya<ka>'],
    });
    expect(bad.statusCode, 400);
  });

  test('journey runner skips unnamed routes from events and route trails', () async {
    final project = await store.createProject(name: 'screens-journey', publicUrl: config.publicUrl);
    final pid = project['id'] as String;
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        INSERT INTO app_sessions (id, project_id, started_at, last_seen_at, route_trail)
        VALUES ('jr-1', @pid, now(), now(), ARRAY['_DropdownRoute', 'Zqa<void>', '/profile'])
      '''),
      parameters: {'pid': pid},
    );
    await JourneyRunner(db, patterns: const []).runBatch(
      projectId: pid,
      eventsById: {
        'jr-1': [
          {
            'type': 'log',
            'occurredAt': DateTime.now().toUtc().toIso8601String(),
            'payload': {
              'screen': {'currentRoute': "Instance of 'MaterialPageRoute<dynamic>'"},
              'screenTrail': [
                {'route': 'DialogRoute'},
                {'route': 'Aya<ka>'},
                {'route': '/checkout'},
              ],
            },
          },
        ],
      },
      endedById: const {},
      slowThresholdMs: 3000,
    );
    final rows = await conn.execute(
      Sql.named('SELECT canonical_key FROM project_screens WHERE project_id = @pid'),
      parameters: {'pid': pid},
    );
    expect(rows.map((r) => r[0]), unorderedEquals(['/checkout', '/profile']));
  });
}
