@Tags(['db'])
library;

import 'dart:convert';

import 'package:scout_models/scout_models.dart';
import 'package:scout_server/app.dart';
import 'package:scout_server/config/server_config.dart';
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
    await AnalyticsStore(db, patternsEnabled: true).backfillSessionFriction();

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
}
