@Tags(['db'])
library;

import 'dart:convert';

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';
import 'package:scout_server/app.dart';
import 'package:scout_server/config/server_config.dart';
import 'package:scout_server/store/analytics_store.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'test_db.dart';

ServerConfig _config(dynamic db, {required bool patternsEnabled}) => ServerConfig(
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
      patternsEnabled: patternsEnabled,
    );

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();
  final store = ScoutStore(db);
  final on = _config(db, patternsEnabled: true);
  final off = _config(db, patternsEnabled: false);

  Future<Response> api(ServerConfig config, String method, String path, {Object? body}) async {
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

  test('roles list, confirm, unknown key 400, flag off 404', () async {
    final project = await store.createProject(name: 'roles-api', publicUrl: on.publicUrl);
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
      event('role-1', 'session', 20, {'action': 'start', 'screen': {'currentRoute': '/login'}}),
      event('role-1', 'session', 5, {'action': 'end'}),
    ]);
    final analytics = AnalyticsStore(db, patternsEnabled: true);
    await analytics.backfillSessionFriction();
    await analytics.backfillJourneyHits();

    final conn = await db.connect();
    final hour = DateTime.now().toUtc();
    await conn.execute(
      Sql.named('''
        INSERT INTO rollup_route_hour (project_id, receive_hour, device_hour, route, calls)
        VALUES (@pid, @hr, @hr, '/pay', 3)
      '''),
      parameters: {'pid': pid, 'hr': DateTime.utc(hour.year, hour.month, hour.day, hour.hour)},
    );

    final listed = await api(on, 'GET', '/api/projects/$pid/roles');
    expect(listed.statusCode, 200);
    final body = jsonDecode(await listed.readAsString()) as Map<String, dynamic>;
    expect(jsonEncode(body).contains('session'), isFalse);
    final roles = (body['roles'] as List).cast<Map>();
    expect(roles.any((r) => r['key'] == '/login' && r['role'] == 'auth'), isTrue);
    expect(roles.any((r) => r['kind'] == 'endpoint' && r['key'] == '/pay' && r['role'] == 'payment'), isTrue);

    final bad = await api(on, 'PUT', '/api/projects/$pid/roles', body: {
      'roles': [
        {'kind': 'screen', 'key': '/not-in-catalog', 'role': 'auth'},
      ],
    });
    expect(bad.statusCode, 400);

    final ok = await api(on, 'PUT', '/api/projects/$pid/roles', body: {
      'roles': [
        {'kind': 'screen', 'key': '/login', 'role': 'auth'},
      ],
    });
    expect(ok.statusCode, 200);

    final offRes = await api(off, 'GET', '/api/projects/$pid/roles');
    expect(offRes.statusCode, 404);
  });
}
