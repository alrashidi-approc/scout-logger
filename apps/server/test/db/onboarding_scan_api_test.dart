@Tags(['db'])
library;

import 'dart:convert';

import 'package:postgres/postgres.dart';
import 'package:scout_server/app.dart';
import 'package:scout_server/config/server_config.dart';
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

  test('POST scan returns id; report omits session; promote unknown 404; flag off 404', () async {
    final project = await store.createProject(name: 'onboard-api', publicUrl: on.publicUrl);
    final pid = project['id'] as String;

    final started = await api(on, 'POST', '/api/projects/$pid/onboarding/scan', body: {'manual': true});
    expect(started.statusCode, 200);
    final startBody = jsonDecode(await started.readAsString()) as Map<String, dynamic>;
    expect(startBody['ok'], isTrue);
    expect(startBody['scanId'], isNotEmpty);

    final status = await api(on, 'GET', '/api/projects/$pid/onboarding/scan');
    expect(status.statusCode, 200);
    final statusRaw = await status.readAsString();
    expect(statusRaw.contains('session_id'), isFalse);
    expect(statusRaw.contains('sessionId'), isFalse);
    final statusBody = jsonDecode(statusRaw) as Map<String, dynamic>;
    expect(statusBody['status'], anyOf('queued', 'running', 'done'));

    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        INSERT INTO onboarding_reports (scan_id, project_id, report)
        VALUES (@id, @pid, @r::jsonb)
        ON CONFLICT (scan_id) DO UPDATE SET report = EXCLUDED.report
      '''),
      parameters: {
        'id': startBody['scanId'],
        'pid': pid,
        'r': jsonEncode({
          'health': {'sessions': 1, 'badRate': 0, 'crashFree': 1, 'topFailingRoutes': []},
          'screens': {'count': 0},
        }),
      },
    );
    final withReport = await api(on, 'GET', '/api/projects/$pid/onboarding/scan');
    expect((jsonDecode(await withReport.readAsString()) as Map)['hasReport'], isTrue);
    final report = await api(on, 'GET', '/api/projects/$pid/onboarding/report');
    expect(report.statusCode, 200);
    final reportRaw = await report.readAsString();
    expect(reportRaw.contains('session_id'), isFalse);
    expect(reportRaw.contains('sessionId'), isFalse);

    final missing = await api(on, 'POST', '/api/projects/$pid/patterns/missing_pat/promote');
    expect(missing.statusCode, 404);

    final disabled = await api(off, 'POST', '/api/projects/$pid/onboarding/scan', body: {'manual': true});
    expect(disabled.statusCode, 404);

    await api(on, 'POST', '/api/projects/$pid/onboarding/scan/cancel');
    await Future<void>.delayed(const Duration(seconds: 8));
  });

  test('noise accept does not write expected settings', () async {
    final project = await store.createProject(name: 'onboard-noise', publicUrl: on.publicUrl);
    final pid = project['id'] as String;
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        INSERT INTO noise_suggestions (project_id, token, stats, status)
        VALUES (@pid, @t, '{}'::jsonb, 'suggested')
      '''),
      parameters: {'pid': pid, 't': 'http:GET /empCardImageM:404'},
    );
    final token = Uri.encodeComponent('http:GET /empCardImageM:404');
    final accepted = await api(on, 'POST', '/api/projects/$pid/noise/$token/accept');
    expect(accepted.statusCode, 200);
    final row = await conn.execute(
      Sql.named('SELECT status FROM noise_suggestions WHERE project_id = @pid'),
      parameters: {'pid': pid},
    );
    expect(row.first[0], 'accepted');
    final settings = await store.getProjectSettings(pid);
    final sdk = settings['sdk'];
    expect(sdk == null || sdk['expectedNetworkResponses'] == null || (sdk['expectedNetworkResponses'] as List).isEmpty, isTrue);
  });
}
