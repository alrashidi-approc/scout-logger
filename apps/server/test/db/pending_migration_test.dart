@Tags(['db'])
library;

import 'dart:convert';

import 'package:postgres/postgres.dart';
import 'package:scout_server/app.dart';
import 'package:scout_server/config/server_config.dart';
import 'package:scout_server/db/scout_db.dart';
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

  Future<void> rollback044() async {
    final conn = await db.connect();
    await conn.execute('DROP INDEX IF EXISTS app_sessions_friction_stale');
    await conn.execute('''
      ALTER TABLE app_sessions
        DROP COLUMN IF EXISTS friction_kinds,
        DROP COLUMN IF EXISTS friction_signals,
        DROP COLUMN IF EXISTS friction_threshold_ms,
        DROP COLUMN IF EXISTS friction_rev,
        DROP COLUMN IF EXISTS friction_stale
    ''');
    await conn.execute('DELETE FROM schema_migrations WHERE version = 44');
    await db.ensureSchema(refresh: true);
  }

  test('044 rollback leaves friction unready and 044 pending', () async {
    await rollback044();
    final schema = await db.ensureSchema();
    expect(schema.frictionReady, isFalse);
    expect(schema.pendingMigrations, contains('044_session_friction.sql'));
    expect(schema.schemaVersion, greaterThanOrEqualTo(44));
  });

  test('friction and sessions return 503 pending_migration; ingest still 202', () async {
    await rollback044();
    final project = await store.createProject(name: 'pending', publicUrl: config.publicUrl);
    final handler = createApp(config: config, store: store);
    final pid = project['id'] as String;
    final key = project['ingestKey'] as String;

    Future<Response> get(String path) async => handler(Request(
          'GET',
          Uri.parse('http://localhost$path'),
          headers: {'X-API-Key': config.dashboardApiKey},
        ));

    final friction = await get('/api/projects/$pid/analytics/friction');
    expect(friction.statusCode, 503);
    final frictionBody = jsonDecode(await friction.readAsString()) as Map;
    expect(frictionBody['error'], 'pending_migration');
    expect(frictionBody['migration'], '044');

    final sessions = await get('/api/projects/$pid/sessions');
    expect(sessions.statusCode, 503);
    final sessionsBody = jsonDecode(await sessions.readAsString()) as Map;
    expect(sessionsBody['error'], 'pending_migration');
    expect(sessionsBody['migration'], '044');

    final health = await handler(Request('GET', Uri.parse('http://localhost/health')));
    expect(health.statusCode, 200);
    final healthBody = jsonDecode(await health.readAsString()) as Map;
    expect(healthBody['ok'], isTrue);
    expect(healthBody['schemaVersion'], isA<int>());
    expect(healthBody['pendingMigrations'], contains('044_session_friction.sql'));

    final ingest = await handler(Request(
      'POST',
      Uri.parse('http://localhost/v1/events/batch'),
      headers: {'authorization': 'Bearer $key', 'content-type': 'application/json'},
      body: jsonEncode({
        'events': [
          {
            'type': 'session',
            'timestamp': DateTime.now().toUtc().toIso8601String(),
            'payload': {
              'action': 'start',
              'sessionId': 's-pending',
              'environment': 'production',
              'user': {'id': 'u', 'sessionId': 's-pending'},
              'device': {'installId': 'i', 'platform': 'ios'},
            },
          },
          {
            'type': 'log',
            'timestamp': DateTime.now().toUtc().toIso8601String(),
            'payload': {
              'message': 'after start',
              'level': 'info',
              'sessionId': 's-pending',
              'environment': 'production',
              'user': {'id': 'u', 'sessionId': 's-pending'},
              'device': {'installId': 'i', 'platform': 'ios'},
            },
          },
        ],
      }),
    ));
    expect(ingest.statusCode, 202);

    final rows = await (await db.connect()).execute(
      Sql.named("SELECT count(*)::int FROM events WHERE project_id = @pid"),
      parameters: {'pid': pid},
    );
    expect(rows.first[0], 2);
  });
}