import 'package:test/test.dart';

import 'package:scout_server/config/env_file.dart';
import 'package:scout_server/config/server_config.dart';

void main() {
  final jwt = 'a' * 64;
  final enc = 'b' * 64;

  ServerConfig load(Map<String, String> env) => ServerConfig.load(env: EnvFile(env));

  test('throws when secrets are missing', () {
    expect(() => load({'ENCRYPTION_KEY': enc}), throwsStateError);
    expect(() => load({'JWT_SECRET': jwt}), throwsStateError);
  });

  test('throws for short or placeholder secrets', () {
    expect(() => load({'JWT_SECRET': 'short', 'ENCRYPTION_KEY': enc}), throwsStateError);
    expect(() => load({'JWT_SECRET': 'change-me-jwt-secret-min-32-chars', 'ENCRYPTION_KEY': enc}), throwsStateError);
  });

  test('throws when secrets are equal', () {
    expect(() => load({'JWT_SECRET': jwt, 'ENCRYPTION_KEY': jwt}), throwsStateError);
  });

  test('loads two valid distinct secrets', () {
    final config = load({'JWT_SECRET': jwt, 'ENCRYPTION_KEY': enc, 'DATABASE_URL': 'postgres://u:p@localhost/scout'});
    expect(config.jwtSecret, jwt);
    expect(config.encryptionKey, enc);
  });

  final base = {'JWT_SECRET': jwt, 'ENCRYPTION_KEY': enc, 'DATABASE_URL': 'postgres://u:p@localhost/scout'};

  test('SIGNUP_ENABLED defaults to false', () {
    expect(load(base).signupEnabled, isFalse);
    expect(load({...base, 'SIGNUP_ENABLED': 'true'}).signupEnabled, isTrue);
  });

  test('corsOrigins = PUBLIC_URL origin + CORS_ORIGINS', () {
    expect(load({...base, 'PUBLIC_URL': 'https://scout.example.com/'}).corsOrigins, {'https://scout.example.com'});
    final config = load({
      ...base,
      'PUBLIC_URL': 'https://scout.example.com',
      'CORS_ORIGINS': 'http://localhost:8081/, ,https://a.example.com',
    });
    expect(config.corsOrigins, {'https://scout.example.com', 'http://localhost:8081', 'https://a.example.com'});
  });

  test('DASHBOARD_API_KEY optional but strong when set', () {
    expect(load(base).dashboardApiKey, '');
    expect(load({...base, 'DASHBOARD_API_KEY': '  '}).dashboardApiKey, '');
    expect(() => load({...base, 'DASHBOARD_API_KEY': 'short'}), throwsStateError);
    expect(load({...base, 'DASHBOARD_API_KEY': 'c' * 32}).dashboardApiKey, 'c' * 32);
  });

  test('ROLLUP_READS defaults on and can roll back', () {
    expect(load(base).rollupReads, isTrue);
    expect(load({...base, 'ROLLUP_READS': 'false'}).rollupReads, isFalse);
    expect(load({...base, 'ROLLUP_READS': '0'}).rollupReads, isFalse);
    expect(load({...base, 'ROLLUP_READS': 'true'}).rollupReads, isTrue);
  });

  test('INGEST_V2 defaults on and can roll back', () {
    expect(load(base).ingestV2, isTrue);
    expect(load({...base, 'INGEST_V2': 'false'}).ingestV2, isFalse);
    expect(load({...base, 'INGEST_V2': '0'}).ingestV2, isFalse);
    expect(load({...base, 'INGEST_V2': 'true'}).ingestV2, isTrue);
  });

  test('PAYLOAD_SPLIT defaults on and can roll back', () {
    expect(load(base).payloadSplit, isTrue);
    expect(load({...base, 'PAYLOAD_SPLIT': 'false'}).payloadSplit, isFalse);
    expect(load({...base, 'PAYLOAD_SPLIT': '0'}).payloadSplit, isFalse);
    expect(load({...base, 'PAYLOAD_SPLIT': 'true'}).payloadSplit, isTrue);
  });

  test('PAYLOAD_SPLIT=false warns when schema >= 056', () {
    final on = load(base);
    expect(on.payloadSplitOffWarning(schemaVersion: 63), isNull);
    final off = load({...base, 'PAYLOAD_SPLIT': 'false'});
    expect(off.payloadSplitOffWarning(schemaVersion: 55), isNull);
    final warn = off.payloadSplitOffWarning(schemaVersion: 56);
    expect(warn, isNotNull);
    expect(warn, contains('summaries only'));
    expect(off.payloadSplitOffWarning(schemaVersion: 63), contains('event_details'));
  });

  test('EVENTS_PARTITIONS defaults on and can roll back', () {
    expect(load(base).eventsPartitions, isTrue);
    expect(load({...base, 'EVENTS_PARTITIONS': 'false'}).eventsPartitions, isFalse);
    expect(load({...base, 'EVENTS_PARTITIONS': '0'}).eventsPartitions, isFalse);
    expect(load({...base, 'EVENTS_PARTITIONS': 'true'}).eventsPartitions, isTrue);
  });

  test('S2-10 table retention day defaults and overrides', () {
    final defaults = load(base);
    expect(defaults.uptimeProbeDays, 30);
    expect(defaults.notificationDeliveryDays, 90);
    expect(defaults.healthCheckRunDays, 90);
    expect(defaults.dashboardLogDays, 30);
    expect(defaults.identityDailyStatsDays, 0);
    final custom = load({
      ...base,
      'UPTIME_PROBE_DAYS': '14',
      'NOTIFICATION_DELIVERY_DAYS': '60',
      'HEALTH_CHECK_RUN_DAYS': '45',
      'DASHBOARD_LOG_DAYS': '7',
      'IDENTITY_DAILY_STATS_DAYS': '120',
    });
    expect(custom.uptimeProbeDays, 14);
    expect(custom.notificationDeliveryDays, 60);
    expect(custom.healthCheckRunDays, 45);
    expect(custom.dashboardLogDays, 7);
    expect(custom.identityDailyStatsDays, 120);
  });

  test('rate-limit and trusted-proxy env defaults and overrides', () {
    final defaults = load(base);
    expect(defaults.trustedProxy, '');
    expect(defaults.ingestKeyLimitPerMin, 20000);
    expect(defaults.ingestInstallLimitPerMin, 120);
    expect(defaults.authIpLimitPerMin, 30);
    final custom = load({
      ...base,
      'TRUSTED_PROXY': 'cloudflare',
      'INGEST_KEY_LIMIT_PER_MIN': '50000',
      'INGEST_INSTALL_LIMIT_PER_MIN': '80',
      'AUTH_IP_LIMIT_PER_MIN': '10',
    });
    expect(custom.trustedProxy, 'cloudflare');
    expect(custom.ingestKeyLimitPerMin, 50000);
    expect(custom.ingestInstallLimitPerMin, 80);
    expect(custom.authIpLimitPerMin, 10);
  });
}
