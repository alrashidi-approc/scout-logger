@Tags(['db'])
library;

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';
import 'package:scout_server/config/server_config.dart';
import 'package:scout_server/db/scout_db.dart';
import 'package:scout_server/health_check/uptime_monitor.dart';
import 'package:scout_server/notifications/notification_dispatcher.dart';
import 'package:scout_server/notifications/notification_service.dart';
import 'package:scout_server/store/health_check_store.dart';
import 'package:scout_server/store/notification_store.dart';
import 'package:scout_server/store/platform_store.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:test/test.dart';

import 'test_db.dart';

ServerConfig _cfg() => ServerConfig(
      host: '0.0.0.0',
      port: 8080,
      dbConfig: DbConfig(host: 'localhost', port: 5434, database: 'scout', username: 'scout', password: 'x'),
      dashboardApiKey: 'k',
      publicUrl: 'http://localhost:8080',
      geoEnabled: false,
      dashboardWebDir: '',
      dashboardWebPath: 'scout/dashboard',
      jwtSecret: 's',
      jwtSessionTtlDays: 1,
      jwtRememberTtlDays: 30,
      smtpHost: '',
      smtpPort: 587,
      smtpUser: '',
      smtpPassword: '',
      smtpFrom: '',
      smtpAllowInsecure: false,
      encryptionKey: 's',
      platformOwnerEmail: 'a@b.com',
      slackSigningSecret: '',
    );

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();
  final store = ScoutStore(db);
  final health = HealthCheckStore(db);
  final notifications = NotificationStore(db);
  final platform = PlatformStore(db);
  final alerts = <String>[];
  final monitor = UptimeMonitorScheduler(
    healthStore: health,
    notificationStore: notifications,
    platformStore: platform,
    notifications: NotificationService(
      store: notifications,
      platformStore: platform,
      dispatcher: NotificationDispatcher(),
      config: _cfg(),
    ),
    config: _cfg(),
    scout: store,
    confirmRetry1: Duration.zero,
    confirmRetry2: Duration.zero,
    probe: (url) async => {
      'host': Uri.parse(url).host,
      'sampleUrl': url,
      'status': 'timeout',
      'latencyMs': 10000,
      'detail': 'TimeoutException after 10s (no response from this server)',
    },
    onDownAlert: ({required url}) async => alerts.add(url),
  );

  Future<String> newProject() async {
    final id = 's17${DateTime.now().microsecondsSinceEpoch}';
    await db.pool.execute(
      Sql.named('INSERT INTO projects (id, name, slug) VALUES (@id, @id, @id)'),
      parameters: {'id': id},
    );
    return id;
  }

  Future<void> saveTarget(String pid, {String reachability = kUptimeReachabilityPublic}) async {
    await health.saveUptime(
      pid,
      UptimeMonitorConfig(
        enabled: true,
        targets: [
          UptimeTarget(
            url: 'https://mobileserver.epa.gov.kw',
            expectedReachability: reachability,
          ),
        ],
      ),
    );
  }

  IngestEvent okCall() => IngestEvent(
        type: 'network',
        timestamp: DateTime.now().toUtc().toIso8601String(),
        payload: {
          'level': 'info',
          'network': {
            'method': 'GET',
            'url': 'https://mobileserver.epa.gov.kw/EPAChatbotAPIs-context-root',
            'statusCode': 200,
            'hasResponse': true,
          },
        },
      );

  IngestEvent failCall({required String installId, int? statusCode}) => IngestEvent(
        type: 'network',
        timestamp: DateTime.now().toUtc().toIso8601String(),
        payload: {
          'device': {'installId': installId},
          'network': {
            'method': 'GET',
            'url': 'https://mobileserver.epa.gov.kw/inbox',
            if (statusCode != null) 'statusCode': statusCode,
            'hasResponse': statusCode != null,
            if (statusCode == null) 'error': 'TimeoutException',
            if (statusCode == null) 'errorType': 'TimeoutException',
          },
        },
      );

  test('EPA probe timeouts + 500 device successes mark unreachable from probe and do not alert', () async {
    final pid = await newProject();
    await saveTarget(pid);
    await store.ingestBatch(
      projectId: pid,
      keyId: 'k',
      enrichment: const {},
      events: [for (var i = 0; i < 500; i++) okCall()],
    );

    final after = await monitor.checkProject(
      projectId: pid,
      projectName: pid,
      uptime: await health.getUptime(pid),
    );
    await monitor.lastConfirm;
    expect(after.targets.single.lastStatus, kUptimeStatusProbeUnreachable);
    expect((await health.getUptime(pid)).targets.single.lastStatus, kUptimeStatusProbeUnreachable);
    expect(alerts, isEmpty);
    expect(await store.recentNetworkSuccesses(pid, 'mobileserver.epa.gov.kw'), 500);
  });

  test('probe timeouts with no device successes confirm DOWN as today', () async {
    final pid = await newProject();
    await saveTarget(pid);
    alerts.clear();

    await monitor.checkProject(
      projectId: pid,
      projectName: pid,
      uptime: await health.getUptime(pid),
    );
    await monitor.lastConfirm;
    expect((await health.getUptime(pid)).targets.single.lastStatus, 'down');
    expect(alerts, ['https://mobileserver.epa.gov.kw']);
  });

  test('geo-restricted host with employee successes stays expected and does not alert', () async {
    final pid = await newProject();
    await saveTarget(pid, reachability: kUptimeReachabilityGeoRestricted);
    alerts.clear();
    await store.ingestBatch(
      projectId: pid,
      keyId: 'k',
      enrichment: const {},
      events: [for (var i = 0; i < 20; i++) okCall()],
    );

    await monitor.checkProject(
      projectId: pid,
      projectName: pid,
      uptime: await health.getUptime(pid),
    );
    await monitor.lastConfirm;
    expect((await health.getUptime(pid)).targets.single.lastStatus, kUptimeStatusProbeUnreachable);
    expect(alerts, isEmpty);
  });

  test('geo-restricted 4xx-only traffic stays expected and does not alert', () async {
    final pid = await newProject();
    await saveTarget(pid, reachability: kUptimeReachabilityGeoRestricted);
    alerts.clear();
    await store.ingestBatch(
      projectId: pid,
      keyId: 'k',
      enrichment: const {},
      events: [
        for (var i = 0; i < 12; i++) failCall(installId: 'a$i', statusCode: 404),
      ],
    );

    await monitor.checkProject(
      projectId: pid,
      projectName: pid,
      uptime: await health.getUptime(pid),
    );
    await monitor.lastConfirm;
    expect((await health.getUptime(pid)).targets.single.lastStatus, kUptimeStatusProbeUnreachable);
    expect(alerts, isEmpty);
  });

  test('geo-restricted no employee traffic stays expected and does not alert', () async {
    final pid = await newProject();
    await saveTarget(pid, reachability: kUptimeReachabilityGeoRestricted);
    alerts.clear();

    await monitor.checkProject(
      projectId: pid,
      projectName: pid,
      uptime: await health.getUptime(pid),
    );
    await monitor.lastConfirm;
    expect((await health.getUptime(pid)).targets.single.lastStatus, kUptimeStatusProbeUnreachable);
    expect(alerts, isEmpty);
  });

  test('geo-restricted 5xx storm across devices confirms DOWN and alerts', () async {
    final pid = await newProject();
    await saveTarget(pid, reachability: kUptimeReachabilityGeoRestricted);
    alerts.clear();
    await store.ingestBatch(
      projectId: pid,
      keyId: 'k',
      enrichment: const {},
      events: [
        for (var i = 0; i < 6; i++) failCall(installId: 'phone-a', statusCode: 503),
        for (var i = 0; i < 6; i++) failCall(installId: 'phone-b', statusCode: 503),
      ],
    );

    await monitor.checkProject(
      projectId: pid,
      projectName: pid,
      uptime: await health.getUptime(pid),
    );
    await monitor.lastConfirm;
    expect((await health.getUptime(pid)).targets.single.lastStatus, 'down');
    expect(alerts, ['https://mobileserver.epa.gov.kw']);
  });

  test('disabled target is skipped and does not alert', () async {
    final pid = await newProject();
    await saveTarget(pid, reachability: kUptimeReachabilityDisabled);
    alerts.clear();
    await monitor.checkProject(
      projectId: pid,
      projectName: pid,
      uptime: await health.getUptime(pid),
    );
    await monitor.lastConfirm;
    expect((await health.getUptime(pid)).targets.single.lastStatus, isNot('down'));
    expect(alerts, isEmpty);
  });
}
