@Tags(['db'])
library;

import 'dart:convert';
import 'package:postgres/postgres.dart';
import 'package:scout_server/alerts/alert_runner.dart';
import 'package:scout_server/alerts/alert_store.dart';
import 'package:scout_server/app.dart';
import 'package:scout_server/config/server_config.dart';
import 'package:scout_server/db/scout_db.dart';
import 'package:scout_server/notifications/notification_router.dart';
import 'package:scout_server/store/problem_store.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:scout_models/scout_models.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();

  final store = ScoutStore(db);
  final problems = ProblemStore(db);
  final alerts = AlertStore(db);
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

  var sends = 0;
  Future<void> fakeSend({
    required NotificationJob job,
    required ProjectNotificationConfig config,
    required String projectName,
  }) async {
    sends++;
  }

  AlertRunner runner() => AlertRunner(db, config: config, send: fakeSend);

  Future<Response> api(String method, String path, {Object? body}) {
    return Future.value(createApp(config: config, store: store)(Request(
      method,
      Uri.parse('http://localhost$path'),
      headers: {
        'X-API-Key': config.dashboardApiKey,
        if (body != null) 'Content-Type': 'application/json',
      },
      body: body == null ? null : jsonEncode(body),
    )));
  }

  Future<String> seedFinding(
    String pid, {
    required String detector,
    String severity = 'high',
    Map<String, dynamic>? payload,
    int version = 1,
  }) async {
    final id = await problems.upsert(
      projectId: pid,
      detector: detector,
      fingerprint: '$detector-${payload?['scope'] ?? detector}',
      title: '$detector finding',
      severity: severity,
      payload: payload ??
          {
            'patternId': detector,
            'scope': {'method': 'GET', 'route': '/pay'},
            'signal': {
              'metric': detector,
              'before': 1,
              'after': 9,
              'window': '1h',
            },
            'hint': 'Check the route',
            'action': 'Inspect 5xx',
          },
    );
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        UPDATE detected_problems
        SET pattern_id = @pat, pattern_ver = @ver,
            first_detected_at = now() - interval '15 days',
            last_detected_at = now(), learning = FALSE
        WHERE id = @id
      '''),
      parameters: {'id': id, 'pat': detector, 'ver': version},
    );
    return id;
  }

  Future<void> makeEligible(String pid, String detector, {int version = 1}) async {
    for (var i = 0; i < 10; i++) {
      final id = await seedFinding(pid,
          detector: detector,
          payload: {
            'patternId': detector,
            'scope': {'method': 'GET', 'route': '/elig-$i'},
            'signal': {'window': '1h', 'before': 1, 'after': 4},
          },
          version: version);
      await problems.label(pid, id, 'real');
    }
  }

  test('072 applies on a fresh migrated DB', () async {
    final conn = await db.connect();
    final tables = await conn.execute('''
      SELECT tablename FROM pg_tables
      WHERE tablename IN ('alert_incidents', 'alert_events', 'alert_deliveries')
    ''');
    expect(tables, hasLength(3));
    final version = await conn.execute('SELECT COALESCE(MAX(version),0)::int FROM schema_migrations');
    expect(version.first[0], greaterThanOrEqualTo(72));
  });

  test('072 applies on schema 71', () async {
    final conn = await db.connect();
    await conn.execute('DROP TABLE IF EXISTS alert_deliveries, alert_events, alert_incidents');
    await conn.execute('DELETE FROM schema_migrations WHERE version = 72');
    await runMigrations(db, concurrent: true);
    final tables = await conn.execute('''
      SELECT tablename FROM pg_tables
      WHERE tablename IN ('alert_incidents', 'alert_events', 'alert_deliveries')
    ''');
    expect(tables, hasLength(3));
    final version = await conn.execute('SELECT COALESCE(MAX(version),0)::int FROM schema_migrations');
    expect(version.first[0], 72);
  });

  test('GET alerts settings default preview', () async {
    final project = await store.createProject(name: 'alerts-default', publicUrl: config.publicUrl);
    final pid = project['id'] as String;
    final res = await api('GET', '/api/projects/$pid/alerts/settings');
    expect(res.statusCode, 200);
    final body = jsonDecode(await res.readAsString()) as Map;
    expect(body['settings']['mode'], 'preview');
  });

  test('ineligible live pattern logs not_eligible and does not send', () async {
    sends = 0;
    final project = await store.createProject(name: 'alerts-inelig', publicUrl: config.publicUrl);
    final pid = project['id'] as String;
    await alerts.updateSettings(pid, {
      'mode': 'live',
      'channels': ['telegram'],
    });
    await seedFinding(pid, detector: 'retry_loop', version: 2);
    await runner().runProject(pid);
    await runner().runProject(pid);
    final events = await alerts.history(pid);
    expect(events, isNotEmpty);
    expect(events.any((e) => e['suppressReason'] == 'not_eligible' || e['decision'] == 'preview'), isTrue);
    expect(sends, 0);
    expect(events.any((e) => e['decision'] == 'sent'), isFalse);
  });

  test('eligible preview logs and does not send; live sends once then cooldown', () async {
    sends = 0;
    final project = await store.createProject(name: 'alerts-live', publicUrl: config.publicUrl);
    final pid = project['id'] as String;
    await makeEligible(pid, 'retry_loop', version: 2);
    await seedFinding(pid, detector: 'retry_loop', version: 2, severity: 'high');
    await runner().runProject(pid);
    var events = await alerts.history(pid);
    expect(events.any((e) => e['decision'] == 'preview'), isTrue);
    expect(sends, 0);

    await alerts.updateSettings(pid, {
      'mode': 'live',
      'channels': ['telegram'],
    });
    await runner().runProject(pid);
    expect(sends, greaterThan(0));
    final afterLive = sends;
    await runner().runProject(pid);
    expect(sends, afterLive);
    events = await alerts.history(pid);
    expect(events.any((e) => e['suppressReason'] == 'cooldown'), isTrue);

    final conn = await db.connect();
    await conn.execute(
      Sql.named("UPDATE detected_problems SET severity = 'critical' WHERE project_id = @pid AND detector = 'retry_loop'"),
      parameters: {'pid': pid},
    );
    await runner().runProject(pid);
    expect(sends, greaterThan(afterLive));
    events = await alerts.history(pid);
    expect(events.any((e) => e['kind'] == 'escalated' && e['decision'] == 'sent'), isTrue);
  });

  test('fast path needs 2 runs', () async {
    sends = 0;
    final project = await store.createProject(name: 'alerts-fast', publicUrl: config.publicUrl);
    final pid = project['id'] as String;
    await makeEligible(pid, 'endpoint_broken', version: 1);
    await alerts.updateSettings(pid, {
      'mode': 'live',
      'channels': ['telegram'],
    });
    await seedFinding(pid, detector: 'endpoint_broken', version: 1, severity: 'high');
    await runner().runProject(pid);
    expect(sends, 0);
    var events = await alerts.history(pid);
    expect(events.any((e) => e['suppressReason'] == 'not_confirmed'), isTrue);
    await runner().runProject(pid);
    expect(sends, greaterThan(0));
  });

  test('mute override and expected route respected', () async {
    sends = 0;
    final project = await store.createProject(name: 'alerts-mute', publicUrl: config.publicUrl);
    final pid = project['id'] as String;
    await makeEligible(pid, 'retry_loop', version: 2);
    await alerts.updateSettings(pid, {
      'mode': 'live',
      'channels': ['telegram'],
      'patternOverrides': {'retry_loop': 'mute'},
    });
    await seedFinding(pid, detector: 'retry_loop', version: 2);
    await runner().runProject(pid);
    var events = await alerts.history(pid);
    expect(events.any((e) => e['suppressReason'] == 'muted'), isTrue);
    expect(sends, 0);

    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        UPDATE projects SET settings = jsonb_set(
          COALESCE(settings, '{}'::jsonb),
          '{sdk,expectedNetworkResponses}',
          '[{"method":"GET","path":"/pay","statusCodes":[404]}]'::jsonb,
          true
        ) WHERE id = @id
      '''),
      parameters: {'id': pid},
    );
    await alerts.updateSettings(pid, {'patternOverrides': {'retry_loop': 'auto'}});
    await seedFinding(
      pid,
      detector: 'retry_loop',
      version: 2,
      payload: {
        'patternId': 'retry_loop',
        'scope': {'method': 'GET', 'route': '/pay', 'status': 404},
        'signal': {'window': '1h'},
      },
    );
    await runner().runProject(pid);
    events = await alerts.history(pid);
    expect(events.any((e) => e['suppressReason'] == 'expected_by_settings'), isTrue);
  });

  test('resolve notifies only if an alert was sent', () async {
    sends = 0;
    final project = await store.createProject(name: 'alerts-resolve', publicUrl: config.publicUrl);
    final pid = project['id'] as String;
    await makeEligible(pid, 'retry_loop', version: 2);
    await alerts.updateSettings(pid, {
      'mode': 'live',
      'channels': ['telegram'],
    });
    await seedFinding(pid, detector: 'retry_loop', version: 2, severity: 'high');
    await runner().runProject(pid);
    expect(sends, greaterThan(0));
    final afterOpen = sends;
    final conn = await db.connect();
    await conn.execute(
      Sql.named("UPDATE detected_problems SET status = 'resolved', resolved_at = now() WHERE project_id = @pid AND detector = 'retry_loop'"),
      parameters: {'pid': pid},
    );
    await runner().runProject(pid);
    expect(sends, greaterThan(afterOpen));
    final events = await alerts.history(pid);
    expect(events.any((e) => e['kind'] == 'resolved' && e['decision'] == 'sent'), isTrue);
  });

  test('bulk label writes latest label per finding', () async {
    final project = await store.createProject(name: 'alerts-bulk', publicUrl: config.publicUrl);
    final pid = project['id'] as String;
    final a = await seedFinding(pid, detector: 'retry_loop', version: 2);
    final b = await seedFinding(
      pid,
      detector: 'retry_loop',
      version: 2,
      payload: {
        'patternId': 'retry_loop',
        'scope': {'route': '/other'},
        'signal': {'window': '1h'},
      },
    );
    final res = await api('POST', '/api/projects/$pid/problems/labels', body: {
      'ids': [a, b],
      'label': 'real',
    });
    expect(res.statusCode, 200);
    await problems.label(pid, a, 'real');
    final patterns = await api('GET', '/api/projects/$pid/patterns');
    final body = jsonDecode(await patterns.readAsString()) as Map;
    final row = (body['patterns'] as List).cast<Map>().firstWhere((p) => p['id'] == 'retry_loop');
    expect(row['labeled'], 2);
    expect(row['duplicate'], 0);
  });

  test('payload stored on events has no identity keys', () async {
    final project = await store.createProject(name: 'alerts-payload', publicUrl: config.publicUrl);
    final pid = project['id'] as String;
    await seedFinding(pid, detector: 'retry_loop', version: 2);
    await runner().runProject(pid);
    final events = await alerts.history(pid);
    for (final e in events) {
      final payload = Map<String, dynamic>.from(e['payload'] as Map);
      expect(payload.containsKey('userId'), isFalse);
      expect(payload.containsKey('email'), isFalse);
      expect(payload.containsKey('ip'), isFalse);
      expect(jsonEncode(payload).contains('password'), isFalse);
    }
  });
}
