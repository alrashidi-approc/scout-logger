import 'dart:convert';

import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'config/server_config.dart';
import 'middleware/auth_middleware.dart';
import 'middleware/http_utils.dart';
import 'middleware/rollup_cache.dart';
import 'middleware/rate_limit.dart';
import 'routes/api_routes.dart';
import 'routes/auth_routes.dart';
import 'routes/client_config_routes.dart';
import 'routes/ingest_routes.dart';
import 'routes/share_routes.dart';
import 'routes/slack_routes.dart';
import 'routes/telegram_routes.dart';
import 'routes/web_routes.dart';
import 'services/email_service.dart';
import 'services/geo_enricher.dart';
import 'services/jwt_service.dart';
import 'services/ingest_crypto.dart';
import 'services/key_cipher.dart';
import 'store/analytics_store.dart';
import 'store/auth_store.dart';
import 'store/notification_store.dart';
import 'notifications/notification_service.dart';
import 'store/scout_store.dart';

Handler createApp({
  required ServerConfig config,
  required ScoutStore store,
  AnalyticsStore? analytics,
  AuthStore? authStore,
  JwtService? jwt,
  EmailService? email,
  NotificationService? notifications,
  NotificationStore? notificationStore,
}) {
  final cipher = KeyCipher(config.encryptionKey);
  final auth = authStore ?? AuthStore(store.db, cipher: cipher);
  final tokens = jwt ??
      JwtService(
        secret: config.jwtSecret,
        sessionTtlDays: config.jwtSessionTtlDays,
        rememberTtlDays: config.jwtRememberTtlDays,
      );
  final mail = email ?? EmailService(config);
  final router = Router();
  final geo = GeoEnricher(enabled: config.geoEnabled, trustedProxy: config.trustedProxy, hashSalt: config.encryptionKey);
  final web = dashboardWebHandler(config);
  final api = apiRoutes(
    config,
    store,
    analytics ?? AnalyticsStore(store.db, rollupReads: config.rollupReads, payloadSplit: config.payloadSplit, patternsEnabled: config.patternsEnabled),
    auth,
    notifications: notifications,
    notificationStore: notificationStore,
  );
  final dash = config.dashboardWebPath;
  final keyClient = rateLimit(RateLimiter(config.ingestKeyLimitPerMin, const Duration(minutes: 1)), bearerToken);
  final installClient = RateLimiter(config.ingestInstallLimitPerMin, const Duration(minutes: 1));
  final ipAuth = rateLimit(
    RateLimiter(config.authIpLimitPerMin, const Duration(minutes: 1)),
    (req) => clientIp(req, trustedProxy: config.trustedProxy),
  );

  router.get('/health', (_) async {
    final schema = await store.db.ensureSchema();
    return Response.ok(
      jsonEncode({'ok': true, ...schema.toJson()}),
      headers: {'Content-Type': 'application/json'},
    );
  });
  router.get('/', (_) => Response.found('${config.dashboardUrlPath}/'));
  router.get('/scout', (_) => Response.found('${config.dashboardUrlPath}/'));
  final ingestCrypto = IngestCrypto(store.db, cipher);
  router.post('/v1/events/batch', keyClient(ingestRoutes(store, geo, installLimiter: installClient, crypto: ingestCrypto)));
  router.get('/v1/client/config', keyClient(clientConfigRoutes(store, crypto: ingestCrypto)));
  router.mount('/v1/share/', shareRoutes(store));
  router.post('/slack/interactions', slackRoutes(config, store));
  router.post('/telegram/webhook', telegramWebhook(config, notificationStore, store, analytics ?? AnalyticsStore(store.db, rollupReads: config.rollupReads, payloadSplit: config.payloadSplit, patternsEnabled: config.patternsEnabled)));

  router.get('/api/dashboard/config', (_) async {
    return Response.ok(
      jsonEncode({
        'ok': true,
        'apiBaseUrl': '',
        'publicUrl': config.publicUrl,
        'dashboardPath': config.dashboardUrlPath,
        'authRequired': true,
        'emailVerification': mail.enabled,
        'signupEnabled': config.signupEnabled || await auth.userCount() == 0,
      }),
      headers: {'Content-Type': 'application/json'},
    );
  });

  router.mount('/api/auth/', ipAuth(authRoutes(config: config, auth: auth, jwt: tokens, email: mail)));
  router.mount('/api/', requireAuth(config, tokens, auth)(Pipeline().addMiddleware(rollupCacheMiddleware()).addHandler(api)));

  if (web != null) {
    router.get('/$dash', (_) => Response.found('/$dash/'));
    router.mount('/$dash/', web);
  } else {
    router.get('/$dash', dashboardFallback(config, null));
    router.get('/$dash/', dashboardFallback(config, null));
  }

  return Pipeline().addMiddleware(corsMiddleware(config)).addHandler(router.call);
}
