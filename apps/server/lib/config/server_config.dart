import 'dart:io';

import 'package:scout_server/db/scout_db.dart';

import 'env_file.dart';

class ServerConfig {
  ServerConfig({
    required this.host,
    required this.port,
    required this.dbConfig,
    required this.dashboardApiKey,
    required this.publicUrl,
    required this.geoEnabled,
    required this.dashboardWebDir,
    required this.dashboardWebPath,
    required this.jwtSecret,
    required this.jwtSessionTtlDays,
    required this.jwtRememberTtlDays,
    required this.smtpHost,
    required this.smtpPort,
    required this.smtpUser,
    required this.smtpPassword,
    required this.smtpFrom,
    required this.smtpAllowInsecure,
    required this.encryptionKey,
    required this.platformOwnerEmail,
    required this.slackSigningSecret,
    this.telegramBotToken = '',
    this.telegramBotUsername = '',
    this.telegramWebhookSecret = '',
    this.signupEnabled = false,
    this.corsOrigins = const {},
    this.trustedProxy = '',
    this.ingestKeyLimitPerMin = 20000,
    this.ingestInstallLimitPerMin = 120,
    this.authIpLimitPerMin = 30,
    this.rollupReads = true,
    this.ingestV2 = true,
    this.payloadSplit = true,
    this.eventsPartitions = true,
    this.uptimeProbeDays = 30,
    this.notificationDeliveryDays = 90,
    this.healthCheckRunDays = 90,
    this.dashboardLogDays = 30,
    this.identityDailyStatsDays = 0,
    this.patternsEnabled = false,
    this.patternsDir = '',
    this.scanHourStart = 1,
    this.scanHourEnd = 6,
  });

  factory ServerConfig.load({EnvFile? env}) {
    final e = env ?? EnvFile.load();
    final port = int.tryParse(e['PORT'] ?? '') ?? 8080;
    final host = e['HOST'] ?? '0.0.0.0';
    final webPath = _normalizeWebPath(e['DASHBOARD_WEB_PATH'] ?? 'scout/dashboard');
    final jwtSecret = _secret(e, 'JWT_SECRET');
    final encryptionKey = _secret(e, 'ENCRYPTION_KEY');
    if (jwtSecret == encryptionKey) throw StateError('JWT_SECRET and ENCRYPTION_KEY must differ');
    final dashboardApiKey = e['DASHBOARD_API_KEY']?.trim() ?? '';
    if (dashboardApiKey.isNotEmpty) _secret(e, 'DASHBOARD_API_KEY');
    final publicUrl = (e['PUBLIC_URL'] ?? 'http://localhost:$port').replaceAll(RegExp(r'/+$'), '');
    return ServerConfig(
      host: host,
      port: port,
      dbConfig: DbConfig.fromEnv(e),
      dashboardApiKey: dashboardApiKey,
      publicUrl: publicUrl,
      geoEnabled: _bool(e['GEO_ENABLED'], defaultValue: true),
      dashboardWebDir: e['DASHBOARD_WEB_DIR'] ?? _defaultDashboardDir(e),
      dashboardWebPath: webPath,
      jwtSecret: jwtSecret,
      jwtSessionTtlDays: int.tryParse(e['JWT_SESSION_TTL_DAYS'] ?? '') ?? 1,
      jwtRememberTtlDays: int.tryParse(e['JWT_REMEMBER_TTL_DAYS'] ?? '') ?? 30,
      smtpHost: e['SMTP_HOST'] ?? '',
      smtpPort: int.tryParse(e['SMTP_PORT'] ?? '') ?? 587,
      smtpUser: e['SMTP_USER'] ?? '',
      smtpPassword: e['SMTP_PASSWORD'] ?? '',
      smtpFrom: e['SMTP_FROM'] ?? e['SMTP_USER'] ?? 'noreply@scout.local',
      smtpAllowInsecure: _bool(e['SMTP_ALLOW_INSECURE'], defaultValue: false),
      encryptionKey: encryptionKey,
      platformOwnerEmail: (e['PLATFORM_OWNER_EMAIL'] ?? 'mohaalrashidi4@gmail.com').trim().toLowerCase(),
      slackSigningSecret: (e['SLACK_SIGNING_SECRET'] ?? '').trim(),
      telegramBotToken: (e['TELEGRAM_BOT_TOKEN'] ?? '').trim(),
      telegramBotUsername: (e['TELEGRAM_BOT_USERNAME'] ?? '').trim().replaceFirst(RegExp(r'^@'), ''),
      telegramWebhookSecret: (e['TELEGRAM_WEBHOOK_SECRET'] ?? '').trim(),
      signupEnabled: _bool(e['SIGNUP_ENABLED'], defaultValue: false),
      trustedProxy: (e['TRUSTED_PROXY'] ?? '').trim().toLowerCase(),
      ingestKeyLimitPerMin: int.tryParse(e['INGEST_KEY_LIMIT_PER_MIN'] ?? '') ?? 20000,
      ingestInstallLimitPerMin: int.tryParse(e['INGEST_INSTALL_LIMIT_PER_MIN'] ?? '') ?? 120,
      authIpLimitPerMin: int.tryParse(e['AUTH_IP_LIMIT_PER_MIN'] ?? '') ?? 30,
      rollupReads: _bool(e['ROLLUP_READS'], defaultValue: true),
      ingestV2: _bool(e['INGEST_V2'], defaultValue: true),
      payloadSplit: _bool(e['PAYLOAD_SPLIT'], defaultValue: true),
      eventsPartitions: _bool(e['EVENTS_PARTITIONS'], defaultValue: true),
      uptimeProbeDays: _days(e['UPTIME_PROBE_DAYS'], 30, min: 1),
      notificationDeliveryDays: _days(e['NOTIFICATION_DELIVERY_DAYS'], 90, min: 1),
      healthCheckRunDays: _days(e['HEALTH_CHECK_RUN_DAYS'], 90, min: 1),
      dashboardLogDays: _days(e['DASHBOARD_LOG_DAYS'], 30, min: 1),
      identityDailyStatsDays: _days(e['IDENTITY_DAILY_STATS_DAYS'], 0, min: 0),
      patternsEnabled: _bool(e['PATTERNS_ENABLED'], defaultValue: false),
      patternsDir: (e['PATTERNS_DIR'] ?? '').trim(),
      scanHourStart: int.tryParse(e['SCAN_HOUR_START'] ?? '') ?? 1,
      scanHourEnd: int.tryParse(e['SCAN_HOUR_END'] ?? '') ?? 6,
      corsOrigins: {
        Uri.parse(publicUrl).origin,
        for (final o in (e['CORS_ORIGINS'] ?? '').split(','))
          if (o.trim().isNotEmpty) o.trim().replaceAll(RegExp(r'/+$'), ''),
      },
    );
  }

  final String host;
  final int port;
  final DbConfig dbConfig;
  final String dashboardApiKey;
  final String publicUrl;
  final bool geoEnabled;
  final String dashboardWebDir;
  /// URL path without leading slash, e.g. `scout/dashboard`.
  final String dashboardWebPath;
  final String jwtSecret;
  final int jwtSessionTtlDays;
  final int jwtRememberTtlDays;
  final String smtpHost;
  final int smtpPort;
  final String smtpUser;
  final String smtpPassword;
  final String smtpFrom;
  final bool smtpAllowInsecure;
  final String encryptionKey;
  final String platformOwnerEmail;

  /// Slack app signing secret for verifying interactive button callbacks.
  final String slackSigningSecret;

  /// Platform Telegram bot. Empty hides the channel and disables the webhook.
  final String telegramBotToken;
  final String telegramBotUsername;
  final String telegramWebhookSecret;

  bool get telegramBotConfigured => telegramBotToken.isNotEmpty && telegramBotUsername.isNotEmpty;

  final bool signupEnabled;

  /// Origins allowed to call non-`/v1/*` routes cross-origin: PUBLIC_URL's origin + `CORS_ORIGINS`.
  final Set<String> corsOrigins;

  /// `cloudflare` trusts `CF-Connecting-IP` from a loopback peer. Empty keeps the socket IP.
  final String trustedProxy;
  final int ingestKeyLimitPerMin;
  final int ingestInstallLimitPerMin;
  final int authIpLimitPerMin;

  /// Dashboard/job reads use ingest rollups. `ROLLUP_READS=false` restores raw-event scans.
  final bool rollupReads;

  /// Short ingest transactions. `INGEST_V2=false` restores the previous write path.
  final bool ingestV2;

  /// Full payload lives in `event_details`. `PAYLOAD_SPLIT=false` keeps it on `events.payload`.
  final bool payloadSplit;

  /// When split is off after migration 056, reads only see summary payloads.
  String? payloadSplitOffWarning({required int schemaVersion}) {
    if (payloadSplit || schemaVersion < 56) return null;
    return 'PAYLOAD_SPLIT=false with schema >= 056: reads will show summaries only '
        '(full payloads live in event_details; restore a pre-056 backup to undo the split)';
  }

  /// Dual-write + partition retention. `EVENTS_PARTITIONS=false` keeps heap-only writes.
  final bool eventsPartitions;

  /// Days to keep uptime probe rows. Default 30.
  final int uptimeProbeDays;

  /// Days to keep notification delivery rows. Default 90.
  final int notificationDeliveryDays;

  /// Days to keep health-check run rows. Default 90.
  final int healthCheckRunDays;

  /// Days to keep dashboard log rows. Default 30.
  final int dashboardLogDays;

  /// Days to keep user/device daily stats. 0 keeps them forever.
  final int identityDailyStatsDays;

  /// Shadow pattern engine. Default off; legacy detectors keep writing.
  final bool patternsEnabled;

  /// Directory of starter pattern JSON. Empty uses PATTERNS_DIR / ./patterns.
  final String patternsDir;

  /// Onboarding scan off-peak window, Asia/Kuwait hours.
  final int scanHourStart;
  final int scanHourEnd;

  String get dashboardUrlPath => '/$dashboardWebPath';

  String get dashboardPublicUrl => '$publicUrl$dashboardUrlPath/';

  static String _secret(EnvFile e, String key) {
    final v = e[key]?.trim() ?? '';
    if (v.length < 32 || v.startsWith('change-me')) {
      throw StateError('$key must be set to >= 32 random chars (use `openssl rand -hex 32`)');
    }
    return v;
  }

  static bool _bool(String? v, {required bool defaultValue}) {
    if (v == null) return defaultValue;
    return v == '1' || v.toLowerCase() == 'true' || v.toLowerCase() == 'yes';
  }

  static int _days(String? v, int fallback, {required int min, int max = 730}) {
    final n = int.tryParse(v ?? '');
    if (n == null || n < min) return fallback;
    return n > max ? max : n;
  }

  static String _normalizeWebPath(String raw) {
    return raw.replaceAll(RegExp(r'^/+|/+$'), '');
  }

  static String _defaultDashboardDir(EnvFile e) {
    final root = projectRootFromEnv();
    final cwd = Directory.current.path;
    final candidates = [
      if (root != null) '$root/apps/dashboard/build/web',
      '$cwd/apps/dashboard/build/web',
      '$cwd/../dashboard/build/web',
      '$cwd/dashboard/build/web',
    ];
    for (final path in candidates) {
      if (Directory(path).existsSync()) return path;
    }
    return candidates.first;
  }
}
