import 'dart:async';
import 'dart:convert';

import 'package:postgres/postgres.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'package:scout_models/scout_models.dart';

import '../config/server_config.dart';
import '../db/schema_requirements.dart';
import '../db/scout_db.dart';
import '../middleware/auth_middleware.dart';
import '../middleware/http_utils.dart';
import '../store/analytics_store.dart';
import '../store/auth_store.dart';
import '../store/notification_store.dart';
import '../store/platform_store.dart';
import '../store/scout_store.dart';
import '../notifications/notification_service.dart';
import '../notifications/notification_router.dart';
import '../reports/report_service.dart';
import '../store/health_check_store.dart';
import '../store/problem_store.dart';
import '../alerts/alert_runner.dart';
import '../alerts/alert_store.dart';
import '../notifications/notification_dispatcher.dart';
import '../patterns/eligibility.dart';
import '../store/role_store.dart';
import '../store/screen_store.dart';
import '../patterns/capabilities.dart';
import '../patterns/pattern_catalog.dart';
import '../patterns/precision.dart';
import '../patterns/shared_library.dart';
import '../scan/onboarding_scan.dart';
import '../health_check/health_check_runner.dart';
import '../health_check/uptime_monitor.dart';
import '../util/dates.dart';
import '../util/rollup_reads.dart';
import '../util/dashboard_links.dart';
import '../util/redaction.dart';
import '../util/session_list_filter.dart';
import 'admin_routes.dart';

Set<String> _shapeRoles(dynamic node) {
  final out = <String>{};
  void walk(dynamic n) {
    final role = roleToken(n);
    if (role != null) out.add(role);
    if (n is Map) {
      for (final v in n.values) {
        walk(v);
      }
    } else if (n is List) {
      for (final v in n) {
        walk(v);
      }
    }
  }

  walk(node);
  return out;
}

TimeWindow _window(Map<String, String> q, {int defaultDays = 7}) =>
    TimeWindow.fromQuery(q, defaultDays: defaultDays);

TimeWindow? _optionalWindow(Map<String, String> q) {
  if (q['from'] != null && q['from']!.isNotEmpty)
    return TimeWindow.fromQuery(q);
  if (q['days'] != null && q['days']!.isNotEmpty)
    return TimeWindow.fromQuery(q);
  return null;
}

/// Searches without an explicit period cover 7 days instead of [defaultDays].
TimeWindow _searchWindow(Map<String, String> q, {required int defaultDays}) =>
    _optionalWindow(q) ??
    _window(q, defaultDays: (q['q'] ?? '').trim().isEmpty ? defaultDays : 7);

/// Shorter searches can't use the trigram indexes and would scan every row.
Response? _searchTooShort(Map<String, String> q) {
  final s = (q['q'] ?? '').trim();
  return s.isNotEmpty && s.length < 3
      ? jsonErr('Search needs at least 3 characters')
      : null;
}

Future<Response> _api(Future<Response> Function() run) async {
  try {
    return await run();
  } on SearchTimeoutException catch (e) {
    return jsonErr('$e', status: 503);
  } on SessionPrefixException catch (e) {
    return jsonErr('$e', status: 422);
  } on PeriodTimeoutException catch (e) {
    return jsonErr('$e', status: 422);
  } on PoolBusyException catch (e) {
    return Response(
      503,
      body: jsonEncode({'ok': false, 'error': '$e', 'retryable': true}),
      headers: {'Content-Type': 'application/json', 'Retry-After': '2'},
    );
  } on FormatException catch (e) {
    return jsonErr(e.message, status: 422);
  } on PendingMigrationException catch (e) {
    return Response(
      503,
      body: jsonEncode({
        'ok': false,
        'error': 'pending_migration',
        'migration': e.migration
      }),
      headers: {'Content-Type': 'application/json', 'Retry-After': '30'},
    );
  } catch (e) {
    return jsonErr('$e', status: 500);
  }
}

Future<Response?> _projectGuard(
    Request request, String projectId, AuthStore auth,
    {bool write = false}) {
  final principal = authFrom(request)!;
  return ensureProjectAccess(
    auth: principal,
    projectId: projectId,
    membership: auth.membershipRole,
    write: write,
  );
}

Handler apiRoutes(
  ServerConfig config,
  ScoutStore store,
  AnalyticsStore analytics,
  AuthStore authStore, {
  NotificationService? notifications,
  NotificationStore? notificationStore,
}) {
  final router = Router();
  final reportService =
      ReportService(store, analytics, notifications: notificationStore);
  final healthCheckStore = HealthCheckStore(store.db);
  final problemStore = ProblemStore(store.db);
  final alertStore = AlertStore(store.db);
  final alertDispatcher = notifications?.dispatcher ??
      NotificationDispatcher(telegramBotToken: config.telegramBotToken);
  final alertRunner = AlertRunner(
    store.db,
    config: config,
    alerts: alertStore,
    problems: problemStore,
    notifications: notificationStore ?? NotificationStore(store.db),
    dispatcher: alertDispatcher,
  );
  final screenStore = ScreenStore(store.db);
  final roleStore = RoleStore(store.db);
  final healthCheckRunner = HealthCheckRunner(healthCheckStore, store, config,
      notifications: notifications);
  final uptimeRunner = (notifications != null && notificationStore != null)
      ? UptimeMonitorScheduler(
          healthStore: healthCheckStore,
          notificationStore: notificationStore,
          platformStore: notifications.platformStore,
          notifications: notifications,
          config: config,
          scout: store,
        )
      : null;

  router.get('/health', (_) async {
    final schema = await store.db.ensureSchema();
    return Response.ok(
      jsonEncode({'ok': true, 'service': 'scout-logger', ...schema.toJson()}),
      headers: {'Content-Type': 'application/json'},
    );
  });
  router.get('/auth/me', meRoute(auth: authStore, config: config));
  router.mount(
      '/admin/',
      adminRoutes(
          auth: authStore,
          config: config,
          platformStore:
              notifications?.platformStore ?? PlatformStore(store.db)));

  router.get('/projects', (Request request) async {
    final auth = authFrom(request)!;
    final q = request.url.queryParameters;
    final windowed =
        ['days', 'hours', 'from', 'to'].any((k) => (q[k] ?? '').isNotEmpty);
    final projects = await store.listProjects(
      userId: auth.userId,
      admin: auth.isAdmin,
      window: windowed ? _window(q) : null,
    );
    return Response.ok(jsonEncode({'ok': true, 'projects': projects}),
        headers: {'Content-Type': 'application/json'});
  });

  router.get('/projects/<id>/access', (Request request, String id) async {
    final auth = authFrom(request)!;
    if (auth.isAdmin) {
      return Response.ok(
        jsonEncode(
            {'ok': true, 'projectId': id, 'role': 'admin', 'access': true}),
        headers: {'Content-Type': 'application/json'},
      );
    }
    final uid = auth.userId;
    if (uid == null) return jsonErr('Unauthorized', status: 401);
    final role = await authStore.membershipRole(uid, id);
    if (role == null) return jsonErr('Project not found', status: 404);
    return Response.ok(
      jsonEncode({'ok': true, 'projectId': id, 'role': role, 'access': true}),
      headers: {'Content-Type': 'application/json'},
    );
  });

  router.post('/projects', (Request request) async {
    final auth = authFrom(request)!;
    if (!auth.canCreateApps)
      return jsonErr('You do not have permission to create projects',
          status: 403);
    final body = jsonDecode(await readBody(request)) as Map<String, dynamic>;
    final name = body['name']?.toString().trim();
    if (name == null || name.isEmpty) return jsonErr('name is required');
    final project =
        await store.createProject(name: name, publicUrl: config.publicUrl);
    if (auth.userId != null && !auth.apiKeyBypass) {
      await authStore.addProjectOwner(auth.userId!, project['id'] as String);
    }
    return Response.ok(jsonEncode({'ok': true, 'project': project}),
        headers: {'Content-Type': 'application/json'});
  });

  router.delete('/projects/<id>', (Request request, String id) async {
    return _api(() async {
      final auth = authFrom(request)!;
      final denied = await ensureProjectDelete(
        auth: auth,
        projectId: id,
        membership: authStore.membershipRole,
      );
      if (denied != null) return denied;
      if (!await store.deleteProject(id))
        return jsonErr('Project not found', status: 404);
      return Response.ok(jsonEncode({'ok': true}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.delete('/projects/<id>/data', (Request request, String id) async {
    return _api(() async {
      final auth = authFrom(request)!;
      final denied = await ensureProjectDelete(
        auth: auth,
        projectId: id,
        membership: authStore.membershipRole,
      );
      if (denied != null) return denied;
      final q = request.url.queryParameters;
      if ((q['from'] == null || q['from']!.isEmpty) &&
          (q['days'] == null || q['days']!.isEmpty)) {
        return jsonErr('from/to or days query required', status: 400);
      }
      final window = TimeWindow.fromQuery(q, defaultDays: 7);
      if (window.since == null)
        return jsonErr('Invalid date range', status: 400);
      final deleted = await store.purgeProjectData(id, window: window);
      return Response.ok(
        jsonEncode({'ok': true, 'deleted': deleted}),
        headers: {'Content-Type': 'application/json'},
      );
    });
  });

  router.get('/projects/<id>/facets', (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final facets = await store.eventFilterFacets(
        id,
        window: _optionalWindow(request.url.queryParameters) ??
            _window(request.url.queryParameters),
        environment: request.url.queryParameters['environment'],
        appVersion: request.url.queryParameters['appVersion'] ??
            request.url.queryParameters['app_version'],
        deviceName: request.url.queryParameters['device'] ??
            request.url.queryParameters['deviceName'],
      );
      return Response.ok(jsonEncode({'ok': true, 'facets': facets}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.get('/projects/<id>/credentials', (Request request, String id) async {
    return _api(() async {
      final auth = authFrom(request)!;
      final denied = await ensureCredentialsAccess(
        auth: auth,
        projectId: id,
        membership: authStore.membershipRole,
      );
      if (denied != null) return denied;
      if (!auth.isAdmin && !await store.projectExists(id))
        return jsonErr('Project not found', status: 404);
      if (!auth.isAdmin) {
        final guard = await _projectGuard(request, id, authStore);
        if (guard != null) return guard;
      }
      final creds =
          await store.getProjectCredentials(id, publicUrl: config.publicUrl);
      if (creds == null) return jsonErr('Project not found', status: 404);
      return Response.ok(jsonEncode({'ok': true, 'credentials': creds}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.get('/projects/<id>/overview', (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      try {
        final overview = await store.projectOverview(id,
            window: _window(request.url.queryParameters, defaultDays: 1),
            hideNoise: request.url.queryParameters['noise'] == 'hide');
        return Response.ok(jsonEncode({'ok': true, 'overview': overview}),
            headers: {'Content-Type': 'application/json'});
      } on ArgumentError {
        return jsonErr('Project not found', status: 404);
      }
    });
  });

  router.get('/projects/<id>/dashboard', (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final q = request.url.queryParameters;
      final w = _window(q);
      try {
        // Parallel where useful. Skip sdkHealth on multi-day (returns empty anyway).
        // Include lite recentIssues so the client skips a second heavy /issues scan.
        final futures = <Future<Object>>[
          store.projectOverview(id,
              window: w, includeTrend: false, hideNoise: q['noise'] != 'all'),
          analytics.projectStats(id, window: w, hideNoise: q['noise'] != 'all'),
          analytics.dashboardInsights(id, window: w),
          store.listIssues(id,
              window: w,
              limit: 5,
              lite: true,
              status: 'open',
              hideNoise: q['noise'] != 'all'),
        ];
        final needSdkHealth = !preferIdentityRollups(w);
        if (needSdkHealth) {
          futures.add(store.sdkHealth(id, window: w));
        }
        final parts = await Future.wait(futures);
        final overview = parts[0] as Map<String, dynamic>;
        final stats = parts[1] as Map<String, dynamic>;
        final insights = parts[2] as Map<String, dynamic>;
        final recentIssues = parts[3] as List<Map<String, dynamic>>;
        final health = needSdkHealth
            ? parts[4] as Map<String, dynamic>
            : const <String, dynamic>{};
        return Response.ok(
          jsonEncode({
            'ok': true,
            'dashboard': {
              ...overview,
              ...stats,
              ...insights,
              'sdkHealth': health,
              'recentIssues': recentIssues,
            },
          }),
          headers: {'Content-Type': 'application/json'},
        );
      } on ArgumentError {
        return jsonErr('Project not found', status: 404);
      }
    });
  });

  router.get('/projects/<id>/users', (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      if (_searchTooShort(request.url.queryParameters) case final err?)
        return err;
      final q = request.url.queryParameters;
      final limit = int.tryParse(q['limit'] ?? '')?.clamp(1, 200) ?? 100;
      final rows = await analytics.listUsers(
        id,
        window: _window(q, defaultDays: 7),
        limit: limit + 1,
        q: q['q'],
        cursor: q['cursor'],
      );
      final hasMore = rows.length > limit;
      final users = hasMore ? rows.sublist(0, limit) : rows;
      return Response.ok(
          jsonEncode({
            'ok': true,
            'users': users,
            'pagination': {
              'limit': limit,
              'hasMore': hasMore,
              if (hasMore && users.isNotEmpty)
                'nextCursor': encodeEventCursor(
                    DateTime.parse(users.last['lastSeenAt'] as String),
                    users.last['userId'] as String),
            },
          }),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.get('/projects/<id>/users/<userId>',
      (Request request, String id, String userId) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final user = await analytics.getUser(id, userId,
          window: _window(request.url.queryParameters, defaultDays: 7));
      if (user == null) return jsonErr('User not found', status: 404);
      return Response.ok(jsonEncode({'ok': true, 'user': user}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.get('/projects/<id>/users/<userId>/screens',
      (Request request, String id, String userId) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final screens = await analytics.listUserScreens(id, userId,
          window: _window(request.url.queryParameters, defaultDays: 7));
      return Response.ok(jsonEncode({'ok': true, 'screens': screens}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.get('/projects/<id>/devices', (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      if (_searchTooShort(request.url.queryParameters) case final err?)
        return err;
      final q = request.url.queryParameters;
      final limit = int.tryParse(q['limit'] ?? '')?.clamp(1, 200) ?? 100;
      final rows = await analytics.listDevices(
        id,
        window: _window(q, defaultDays: 7),
        limit: limit + 1,
        q: q['q'],
        cursor: q['cursor'],
      );
      final hasMore = rows.length > limit;
      final devices = hasMore ? rows.sublist(0, limit) : rows;
      return Response.ok(
          jsonEncode({
            'ok': true,
            'devices': devices,
            'pagination': {
              'limit': limit,
              'hasMore': hasMore,
              if (hasMore && devices.isNotEmpty)
                'nextCursor': encodeEventCursor(
                    DateTime.parse(devices.last['lastSeenAt'] as String),
                    devices.last['installId'] as String),
            },
          }),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.get('/projects/<id>/devices/<installId>',
      (Request request, String id, String installId) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final device = await analytics.getDevice(id, installId,
          window: _window(request.url.queryParameters, defaultDays: 7));
      if (device == null) return jsonErr('Device not found', status: 404);
      return Response.ok(jsonEncode({'ok': true, 'device': device}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.get('/projects/<id>/stats', (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final stats = await analytics.projectStats(id,
          window: _window(request.url.queryParameters),
          hideNoise: request.url.queryParameters['noise'] != 'all');
      return Response.ok(jsonEncode({'ok': true, 'stats': stats}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.get('/projects/<id>/reports/<type>',
      (Request request, String id, String type) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final reportType = ReportType.fromId(type);
      if (reportType == null)
        return jsonErr('Unknown report type', status: 404);
      final audience = ReportAudience.fromIdOrDefault(
          request.url.queryParameters['audience']);
      final report = await reportService.build(
        reportType,
        id,
        _window(request.url.queryParameters, defaultDays: 30),
        audience: audience,
      );
      return Response.ok(jsonEncode({'ok': true, 'report': report.toJson()}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.post('/projects/<id>/reports/<type>/export',
      (Request request, String id, String type) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final reportType = ReportType.fromId(type);
      if (reportType == null)
        return jsonErr('Unknown report type', status: 404);
      final body =
          jsonDecode(await readBody(request)) as Map<String, dynamic>? ?? {};
      final audience = ReportAudience.fromIdOrDefault(
          body['audience']?.toString() ??
              request.url.queryParameters['audience']);
      final rawDays = body['expiresInDays'];
      final expiresInDays =
          rawDays is num ? rawDays.toInt() : int.tryParse('$rawDays') ?? 30;
      final auth = authFrom(request);
      final report = await reportService.exportForPdf(
        type: reportType,
        projectId: id,
        window: _window(request.url.queryParameters, defaultDays: 30),
        audience: audience,
        config: config,
        createdBy: auth?.userId,
        expiresInDays: expiresInDays,
      );
      return Response.ok(jsonEncode({'ok': true, 'report': report.toJson()}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.get('/projects/<id>/problems', (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final q = request.url.queryParameters;
      final includeResolved = q['includeResolved'] == '1' || q['includeResolved'] == 'true';
      final includeStale = q['includeStale'] == '1' || q['includeStale'] == 'true';
      final currentVersionOnly = q['currentVersion'] != '0';
      final items = await problemStore.list(
        id,
        label: q['label'],
        status: q['status'],
        includeResolved: includeResolved,
        includeStale: includeStale,
        currentVersionOnly: currentVersionOnly,
      );
      return Response.ok(jsonEncode({'ok': true, 'problems': items}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.patch('/projects/<id>/problems/<problemId>',
      (Request request, String id, String problemId) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore, write: true);
      if (guard != null) return guard;
      final json =
          jsonDecode(await request.readAsString()) as Map<String, dynamic>;
      final label = json['label']?.toString();
      if (label == null || !problemLabels.contains(label)) {
        return jsonErr(
            'label must be real, false_alarm, duplicate, or not_actionable');
      }
      final problem = await problemStore.label(id, problemId, label,
          reason: json['reason']?.toString());
      if (problem == null) return jsonErr('Problem not found', status: 404);
      return Response.ok(jsonEncode({'ok': true, 'problem': problem}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.post('/projects/<id>/problems/labels',
      (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore, write: true);
      if (guard != null) return guard;
      final json =
          jsonDecode(await request.readAsString()) as Map<String, dynamic>;
      final label = json['label']?.toString();
      final ids = [
        for (final raw in (json['ids'] as List? ?? const []))
          if ('$raw'.isNotEmpty) '$raw',
      ];
      if (label == null || !problemLabels.contains(label)) {
        return jsonErr(
            'label must be real, false_alarm, duplicate, or not_actionable');
      }
      if (ids.isEmpty) return jsonErr('ids required');
      final problems =
          await problemStore.labelMany(id, ids, label, reason: json['reason']?.toString());
      return Response.ok(jsonEncode({'ok': true, 'problems': problems}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.get('/projects/<id>/alerts/settings',
      (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final settings = await alertStore.getSettings(id);
      final notify = notificationStore == null
          ? const ProjectNotificationConfig()
          : await notificationStore.getConfig(id);
      final maxPerHour =
          settings.maxPerHour ?? await alertStore.notificationMaxPerHour(id);
      final conn = await store.db.connect();
      final patterns = <Map<String, dynamic>>[];
      for (final p in await loadEffectivePatterns(store.db, id)) {
        final e = await projectPatternEligibility(conn, id, p.id, p.version);
        patterns.add({
          'id': p.id,
          'version': p.version,
          'status': p.status,
          'precision': e.labeled == 0 ? null : e.precision,
          'labeled': e.labeled,
          'daysOnVersion': e.daysOnVersion,
          'eligible': e.eligible,
          'override': settings.overrideFor(p.id),
        });
      }
      return Response.ok(
        jsonEncode({
          'ok': true,
          'settings': {
            ...settings.toJson(),
            'maxPerHour': maxPerHour,
          },
          'configuredChannels': [
            if (notify.slack.webhookUrlEnc?.isNotEmpty ?? false) 'slack',
            if ((notify.whatsapp.phoneEnc?.isNotEmpty ?? false) &&
                (notify.whatsapp.apiKeyEnc?.isNotEmpty ?? false))
              'whatsapp',
            if ((notify.email.smtpUserEnc?.isNotEmpty ?? false) &&
                (notify.email.smtpPasswordEnc?.isNotEmpty ?? false))
              'email',
            if (notify.telegram.chatIdEnc?.isNotEmpty ?? false) 'telegram',
          ],
          'patterns': patterns,
        }),
        headers: {'Content-Type': 'application/json'},
      );
    });
  });

  router.put('/projects/<id>/alerts/settings',
      (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore, write: true);
      if (guard != null) return guard;
      final json =
          jsonDecode(await request.readAsString()) as Map<String, dynamic>;
      final settings = await alertStore.updateSettings(id, json);
      return Response.ok(
          jsonEncode({'ok': true, 'settings': settings.toJson()}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.get('/projects/<id>/alerts/history',
      (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final q = request.url.queryParameters;
      final events = await alertStore.history(
        id,
        from: DateTime.tryParse(q['from'] ?? '')?.toUtc(),
        to: DateTime.tryParse(q['to'] ?? '')?.toUtc(),
        decision: q['decision'],
      );
      return Response.ok(jsonEncode({'ok': true, 'events': events}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.get('/projects/<id>/alerts/preview',
      (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final events =
          await alertStore.history(id, decision: 'preview', limit: 200);
      return Response.ok(jsonEncode({'ok': true, 'events': events}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.post('/projects/<id>/alerts/test',
      (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore, write: true);
      if (guard != null) return guard;
      final json =
          jsonDecode(await request.readAsString()) as Map<String, dynamic>;
      final patternId = json['patternId']?.toString() ?? '';
      final channel = json['channel']?.toString() ?? '';
      if (patternId.isEmpty || !kNotificationChannels.contains(channel)) {
        return jsonErr('patternId and channel required');
      }
      await alertRunner.sendTest(
          projectId: id, patternId: patternId, channel: channel);
      return Response.ok(jsonEncode({'ok': true}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.get('/projects/<id>/screens', (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final body =
          await screenStore.list(id, q: request.url.queryParameters['q']);
      return Response.ok(jsonEncode({'ok': true, ...body}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.post('/projects/<id>/screens/merge',
      (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore, write: true);
      if (guard != null) return guard;
      final json =
          jsonDecode(await request.readAsString()) as Map<String, dynamic>;
      try {
        await screenStore.merge(id,
            keep: json['keep']?.toString() ?? '',
            alias: json['alias']?.toString() ?? '');
      } on ArgumentError catch (e) {
        return jsonErr(e.message?.toString() ?? 'invalid merge');
      }
      return Response.ok(jsonEncode({'ok': true}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.post('/projects/<id>/screens/unmerge',
      (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore, write: true);
      if (guard != null) return guard;
      final json =
          jsonDecode(await request.readAsString()) as Map<String, dynamic>;
      await screenStore.unmerge(id, json['alias']?.toString() ?? '');
      return Response.ok(jsonEncode({'ok': true}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.get('/projects/<id>/patterns/critical-screens',
      (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final keys = await screenStore.criticalScreens(id);
      return Response.ok(jsonEncode({'ok': true, 'criticalScreens': keys}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.put('/projects/<id>/patterns/critical-screens',
      (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore, write: true);
      if (guard != null) return guard;
      final json =
          jsonDecode(await request.readAsString()) as Map<String, dynamic>;
      final raw = json['criticalScreens'];
      if (raw is! List) return jsonErr('criticalScreens must be a list');
      try {
        final keys = await screenStore
            .setCriticalScreens(id, [for (final s in raw) s.toString()]);
        return Response.ok(jsonEncode({'ok': true, 'criticalScreens': keys}),
            headers: {'Content-Type': 'application/json'});
      } on ArgumentError catch (e) {
        return jsonErr(e.message?.toString() ?? 'unknown screen');
      }
    });
  });

  Future<Response?> scanGuard(Request request, String id,
      {bool write = false}) async {
    if (!config.patternsEnabled) return jsonErr('Not found', status: 404);
    return _projectGuard(request, id, authStore, write: write);
  }

  router.get('/projects/<id>/roles', (Request request, String id) async {
    return _api(() async {
      final guard = await scanGuard(request, id);
      if (guard != null) return guard;
      final roles = await roleStore.list(id);
      return Response.ok(
        jsonEncode({'ok': true, 'roles': roles, 'roleList': semanticRoles}),
        headers: {'Content-Type': 'application/json'},
      );
    });
  });

  router.put('/projects/<id>/roles', (Request request, String id) async {
    return _api(() async {
      final guard = await scanGuard(request, id, write: true);
      if (guard != null) return guard;
      final json =
          jsonDecode(await request.readAsString()) as Map<String, dynamic>;
      final raw = json['roles'];
      if (raw is! List) return jsonErr('roles must be a list');
      try {
        await roleStore.confirm(id, [
          for (final item in raw)
            if (item is Map) Map<String, dynamic>.from(item),
        ]);
        final roles = await roleStore.list(id);
        return Response.ok(
          jsonEncode({'ok': true, 'roles': roles, 'roleList': semanticRoles}),
          headers: {'Content-Type': 'application/json'},
        );
      } on ArgumentError catch (e) {
        return jsonErr(e.message?.toString() ?? 'invalid roles');
      }
    });
  });

  OnboardingScanJob scanJob() => OnboardingScanJob(
        store.db,
        patternsEnabled: config.patternsEnabled,
        scanHourStart: config.scanHourStart,
        scanHourEnd: config.scanHourEnd,
        payloadSplit: config.payloadSplit,
      );

  router.post('/projects/<id>/onboarding/scan',
      (Request request, String id) async {
    return _api(() async {
      final guard = await scanGuard(request, id, write: true);
      if (guard != null) return guard;
      var manual = true;
      final raw = await request.readAsString();
      if (raw.trim().isNotEmpty) {
        final json = jsonDecode(raw);
        if (json is Map && json['manual'] == false) manual = false;
      }
      try {
        final job = scanJob();
        final scanId = await job.enqueue(id, manual: manual);
        if (manual) unawaited(job.runDue());
        return Response.ok(jsonEncode({'ok': true, 'scanId': scanId}),
            headers: {'Content-Type': 'application/json'});
      } on StateError catch (e) {
        return jsonErr(e.message, status: 409);
      }
    });
  });

  router.get('/projects/<id>/onboarding/scan',
      (Request request, String id) async {
    return _api(() async {
      final guard = await scanGuard(request, id);
      if (guard != null) return guard;
      final scan = await scanJob().latestScan(id);
      if (scan == null) return jsonErr('Scan not found', status: 404);
      return Response.ok(
        jsonEncode({
          'ok': true,
          'status': scan['status'],
          'progress': (num.tryParse('${scan['progress']}') ?? 0).clamp(0, 1),
          'cursor': scan['cursor'],
          'error': scan['error'],
          'hasReport': scan['hasReport'],
        }),
        headers: {'Content-Type': 'application/json'},
      );
    });
  });

  router.post('/projects/<id>/onboarding/scan/pause',
      (Request request, String id) async {
    return _api(() async {
      final guard = await scanGuard(request, id, write: true);
      if (guard != null) return guard;
      final scanId = await scanJob().latestScanId(id);
      if (scanId == null) return jsonErr('Scan not found', status: 404);
      await scanJob().pause(scanId);
      return Response.ok(jsonEncode({'ok': true}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.post('/projects/<id>/onboarding/scan/cancel',
      (Request request, String id) async {
    return _api(() async {
      final guard = await scanGuard(request, id, write: true);
      if (guard != null) return guard;
      final scanId = await scanJob().latestScanId(id);
      if (scanId == null) return jsonErr('Scan not found', status: 404);
      await scanJob().cancel(scanId);
      return Response.ok(jsonEncode({'ok': true}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.post('/projects/<id>/onboarding/scan/resume',
      (Request request, String id) async {
    return _api(() async {
      final guard = await scanGuard(request, id, write: true);
      if (guard != null) return guard;
      final scanId = await scanJob().latestScanId(id);
      if (scanId == null) return jsonErr('Scan not found', status: 404);
      await scanJob().resume(scanId);
      return Response.ok(jsonEncode({'ok': true}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.get('/projects/<id>/onboarding/report',
      (Request request, String id) async {
    return _api(() async {
      final guard = await scanGuard(request, id);
      if (guard != null) return guard;
      final report = await scanJob().latestReport(id);
      if (report == null) return jsonErr('Report not found', status: 404);
      return Response.ok(jsonEncode({'ok': true, 'report': report}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.post('/projects/<id>/patterns/<patternId>/promote',
      (Request request, String id, String patternId) async {
    return _api(() async {
      final guard = await scanGuard(request, id, write: true);
      if (guard != null) return guard;
      try {
        final ok = await scanJob().promote(id, Uri.decodeComponent(patternId));
        if (!ok) return jsonErr('Pattern not found', status: 404);
        return Response.ok(jsonEncode({'ok': true}),
            headers: {'Content-Type': 'application/json'});
      } on ArgumentError {
        return jsonErr('Pattern is not a candidate', status: 400);
      }
    });
  });

  router.post('/projects/<id>/noise/<token|.*>/accept',
      (Request request, String id, String token) async {
    return _api(() async {
      final guard = await scanGuard(request, id, write: true);
      if (guard != null) return guard;
      final ok = await scanJob()
          .setNoiseStatus(id, Uri.decodeComponent(token), 'accepted');
      if (!ok) return jsonErr('Suggestion not found', status: 404);
      return Response.ok(jsonEncode({'ok': true}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.post('/projects/<id>/noise/<token|.*>/dismiss',
      (Request request, String id, String token) async {
    return _api(() async {
      final guard = await scanGuard(request, id, write: true);
      if (guard != null) return guard;
      final ok = await scanJob()
          .setNoiseStatus(id, Uri.decodeComponent(token), 'dismissed');
      if (!ok) return jsonErr('Suggestion not found', status: 404);
      return Response.ok(jsonEncode({'ok': true}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.post('/projects/<id>/incidents/<labelId>/confirm',
      (Request request, String id, String labelId) async {
    return _api(() async {
      final guard = await scanGuard(request, id, write: true);
      if (guard != null) return guard;
      final ok =
          await scanJob().confirmIncident(id, Uri.decodeComponent(labelId));
      if (!ok) return jsonErr('Incident not found', status: 404);
      return Response.ok(jsonEncode({'ok': true}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.get('/projects/<id>/patterns', (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final starters = loadStarterPatterns();
      final conn = await store.db.connect();
      Map<String, bool> caps = {};
      try {
        final capRows = await conn.execute(
          Sql.named(
              'SELECT caps FROM project_capabilities WHERE project_id = @pid'),
          parameters: {'pid': id},
        );
        final raw = capRows.firstOrNull?[0];
        if (raw is Map)
          caps = {
            for (final e in raw.entries) e.key.toString(): e.value == true
          };
      } catch (_) {}
      final feedback = await conn.execute(
        Sql.named('''
          SELECT pattern_id, pattern_ver, label, count(*)::int
          FROM (
            SELECT DISTINCT ON (f.problem_id) f.pattern_id, f.pattern_ver, f.label
            FROM problem_feedback f
            JOIN detected_problems p ON p.id = f.problem_id
            WHERE f.project_id = @pid
              AND p.status = 'open'
              AND COALESCE(p.last_detected_at, p.detected_at) >= now() - interval '7 days'
              AND COALESCE(p.payload->>'resolvedReason', '') NOT IN ('stale_detector_logic', 'expected_by_settings')
            ORDER BY f.problem_id, f.created_at DESC
          ) latest
          GROUP BY 1, 2, 3, 3
        '''),
        parameters: {'pid': id},
      );
      final counts = <String, Map<String, int>>{};
      for (final r in feedback) {
        final key = '${r[0]}@${r[1]}';
        counts.putIfAbsent(key, () => {});
        counts[key]![r[2] as String] = r[3] as int;
      }
      final roles = await loadConfirmedRoles(conn, id);
      final confirmedRoles = {...roles.screens.keys, ...roles.endpoints.keys};
      Future<Map<String, dynamic>> row(PatternDef p, {String? status}) async {
        final c = counts['${p.id}@${p.version}'] ?? const <String, int>{};
        final useful = c['real'] ?? 0;
        final notUseful = c['false_alarm'] ?? 0;
        final notActionable = c['not_actionable'] ?? 0;
        final duplicate = c['duplicate'] ?? 0;
        final labeled = useful + notUseful + notActionable;
        final precision = patternPrecision(
          useful: useful,
          notUseful: notUseful,
          notActionable: notActionable,
          duplicate: duplicate,
        );
        final days = await daysOnVersion(conn, id, p.id, p.version);
        var needs = patternNeeds(p, caps);
        if (needs == null) {
          for (final role in _shapeRoles(p.raw)) {
            if (!confirmedRoles.contains(role)) {
              needs = 'Needs: confirm role $role';
              break;
            }
          }
        }
        final missing = <String>[
          if (labeled < 10) 'needs ${10 - labeled} more labels',
          if (labeled > 0 && precision < 0.8) 'needs 0.8 precision',
          if (days < 14) 'needs ${14 - days} more days',
        ];
        return {
          'id': p.id,
          'version': p.version,
          'status': status ?? p.status,
          'origin': p.origin,
          'needs': needs,
          'precision': labeled == 0 ? null : precision,
          'labeled': labeled,
          'useful': useful,
          'notUseful': notUseful,
          'notActionable': notActionable,
          'duplicate': duplicate,
          'daysOnVersion': days,
          'missing': missing,
          'eligible': patternEligible(
              precision: precision, labeled: labeled, daysOnVersion: days),
          'noisy': false,
        };
      }

      final shared = [
        for (final p in await loadEffectivePatterns(store.db, id))
          if (p.origin == 'shared') p,
      ];
      final patterns = <Map<String, dynamic>>[
        for (final p in starters) await row(p),
      ];
      for (final p in shared) {
        patterns.add(await row(p, status: p.status));
      }
      return Response.ok(
        jsonEncode({'ok': true, 'patterns': patterns}),
        headers: {'Content-Type': 'application/json'},
      );
    });
  });

  router.get('/projects/<id>/issues', (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final q = request.url.queryParameters;
      if (_searchTooShort(q) case final err?) return err;
      final environment = q['environment'];
      final appVersion = q['appVersion'] ?? q['app_version'];
      final deviceName = q['device'] ?? q['deviceName'];
      final search = q['q'];
      final hasFacets = (environment != null && environment.isNotEmpty) ||
          (appVersion != null && appVersion.isNotEmpty) ||
          (deviceName != null && deviceName.isNotEmpty);
      final lite = q['lite'] == '1' ||
          q['lite'] == 'true' ||
          ((search == null || search.isEmpty) && !hasFacets);
      final limit = int.tryParse(q['limit'] ?? '')?.clamp(1, 200) ?? 100;
      final rows = await store.listIssues(
        id,
        type: q['type'],
        status: q['status'],
        q: search,
        environment: environment,
        appVersion: appVersion,
        deviceName: deviceName,
        limit: limit + 1,
        window: _searchWindow(q, defaultDays: 30),
        lite: lite,
        hideNoise: q['noise'] == 'hide',
        byPriority: q['sort'] == 'priority',
        firstRelease: q['firstRelease'],
        cursor: q['cursor'],
      );
      final hasMore = rows.length > limit;
      final issues = hasMore ? rows.sublist(0, limit) : rows;
      return Response.ok(
          jsonEncode({
            'ok': true,
            'issues': issues,
            'pagination': {
              'limit': limit,
              'hasMore': hasMore,
              if (hasMore && issues.isNotEmpty)
                'nextCursor': encodeIssueCursor(
                  at: DateTime.parse(issues.last['lastSeenAt'] as String),
                  id: issues.last['id'] as String,
                  priority: (issues.last['priority'] as num?)?.toInt(),
                  byPriority: q['sort'] == 'priority',
                ),
            },
          }),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.get('/projects/<id>/issues/<issueId>',
      (Request request, String id, String issueId) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final issue = await store.getIssue(id, issueId);
      if (issue == null) return jsonErr('Issue not found', status: 404);
      return Response.ok(jsonEncode({'ok': true, 'issue': issue}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.get('/projects/<id>/issues/<issueId>/similar',
      (Request request, String id, String issueId) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final limit = int.tryParse(request.url.queryParameters['limit'] ?? '')
              ?.clamp(1, 100) ??
          10;
      final similar = await store.similarIssues(id, issueId, limit: limit);
      if (similar == null) return jsonErr('Issue not found', status: 404);
      return Response.ok(jsonEncode({'ok': true, 'similar': similar}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.patch('/projects/<id>/issues/<issueId>',
      (Request request, String id, String issueId) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore, write: true);
      if (guard != null) return guard;
      final body = await request.readAsString();
      final json = jsonDecode(body) as Map<String, dynamic>;
      Map<String, dynamic>? issue;
      if (json['markExpected'] == true) {
        issue = await store.markIssueAsExpected(
          id,
          issueId,
          note: json['note']?.toString(),
        );
        if (issue == null) return jsonErr('Issue not found', status: 404);
        return Response.ok(jsonEncode({'ok': true, 'issue': issue}),
            headers: {'Content-Type': 'application/json'});
      }
      if (json.containsKey('assigneeUserId')) {
        final uid = json['assigneeUserId']?.toString();
        issue = await store.assignIssue(
            id, issueId, uid != null && uid.isNotEmpty ? uid : null);
      }
      final status = json['status'] as String?;
      if (status != null && status.isNotEmpty) {
        issue = await store.updateIssueStatus(id, issueId, status);
      }
      if (issue == null) return jsonErr('Issue not found', status: 404);
      return Response.ok(jsonEncode({'ok': true, 'issue': issue}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.get('/projects/<id>/issues/<issueId>/notes',
      (Request request, String id, String issueId) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final notes = await store.listIssueNotes(id, issueId);
      return Response.ok(jsonEncode({'ok': true, 'notes': notes}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.post('/projects/<id>/issues/<issueId>/notes',
      (Request request, String id, String issueId) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore, write: true);
      if (guard != null) return guard;
      final json = jsonDecode(await readBody(request)) as Map<String, dynamic>;
      final text = json['body']?.toString() ?? '';
      if (text.trim().isEmpty) return jsonErr('body is required');
      final note = await store.addIssueNote(
          id, issueId, authFrom(request)?.userId, text);
      if (note == null) return jsonErr('Issue not found', status: 404);
      return Response.ok(jsonEncode({'ok': true, 'note': note}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.get('/projects/<id>/assignees', (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final members = await authStore.listProjectMembers(id);
      return Response.ok(jsonEncode({'ok': true, 'members': members}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.get('/projects/<id>/events', (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final q = request.url.queryParameters;
      if (_searchTooShort(q) case final err?) return err;
      final page = await store.listEvents(
        id,
        limit: int.tryParse(q['limit'] ?? '')?.clamp(1, 200) ?? 50,
        offset: int.tryParse(q['offset'] ?? '') ?? 0,
        cursor: q['cursor'],
        type: q['type'] ?? q['kind'],
        level: q['level'],
        category: q['category'],
        q: q['q'],
        country: q['country'],
        environment: q['environment'],
        appVersion: q['appVersion'] ?? q['app_version'],
        deviceName: q['device'] ?? q['deviceName'],
        window: _searchWindow(q,
            defaultDays: (q['type'] ?? q['kind']) == 'waf' ? 7 : 30),
        view: q['view'] ?? 'all',
        groupKey: q['group'] ?? q['groupKey'],
        userId: q['userId'] ?? q['user_id'],
      );
      final kind = q['type'] ?? q['kind'];
      var events = page['events'];
      if (kind == 'waf' && events is List) {
        events = [
          for (final e in events)
            if (e is Map)
              {
                ...Map<String, dynamic>.from(e),
                'scoutUrl': dashboardEventUrl(config, id, '${e['id']}'),
              }
            else
              e,
        ];
      }
      return Response.ok(
        jsonEncode({
          'ok': true,
          'view': page['view'],
          'events': events,
          'groups': page['groups'],
          if (page['waf'] != null) 'waf': page['waf'],
          'pagination': {
            'total': page['total'],
            'limit': page['limit'],
            'offset': page['offset'],
            'hasMore': page['hasMore'],
            if (page['nextCursor'] != null) 'nextCursor': page['nextCursor'],
          },
        }),
        headers: {'Content-Type': 'application/json'},
      );
    });
  });

  router.get('/projects/<id>/search', (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final q = request.url.queryParameters;
      final query = (q['q'] ?? '').trim();
      if (query.isEmpty) return jsonErr('q is required');
      if (_searchTooShort(q) case final err?) return err;
      final page = await store.searchLogs(
        id,
        q: query,
        limit: int.tryParse(q['limit'] ?? '')?.clamp(1, 100) ?? 50,
        offset: int.tryParse(q['offset'] ?? '') ?? 0,
        cursor: q['cursor'],
        window: _searchWindow(q, defaultDays: 7),
      );
      final indexing = await store.searchTextBackfillPending();
      return Response.ok(
        jsonEncode({
          'ok': true,
          'indexing': indexing,
          'events': page['events'],
          'pagination': {
            'total': page['total'],
            'limit': page['limit'],
            'offset': page['offset'],
            'hasMore': page['hasMore'],
            if (page['nextCursor'] != null) 'nextCursor': page['nextCursor'],
          },
        }),
        headers: {'Content-Type': 'application/json'},
      );
    });
  });

  router.get('/projects/<id>/waf/export', (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final q = request.url.queryParameters;
      if (_searchTooShort(q) case final err?) return err;
      final data = await store.listWafExport(
        id,
        q: q['q'],
        environment: q['environment'],
        appVersion: q['appVersion'] ?? q['app_version'],
        window: _searchWindow(q, defaultDays: 7),
        limit: int.tryParse(q['limit'] ?? '')?.clamp(1, 5000) ?? 500,
      );
      final events = [
        for (final e in (data['events'] as List? ?? const []))
          if (e is Map)
            {
              ...Map<String, dynamic>.from(e),
              'scoutUrl': dashboardEventUrl(config, id, '${e['id']}'),
            }
          else
            e,
      ];
      return Response.ok(
        jsonEncode({'ok': true, ...data, 'events': events}),
        headers: {'Content-Type': 'application/json'},
      );
    });
  });

  router.get('/projects/<id>/events/<eventId>',
      (Request request, String id, String eventId) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final event = await store.getEvent(id, eventId);
      if (event == null) return jsonErr('Event not found', status: 404);
      return Response.ok(jsonEncode({'ok': true, 'event': event}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.post('/projects/<id>/share', (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore) ??
          await ensureCredentialsAccess(
              auth: authFrom(request)!,
              projectId: id,
              membership: authStore.membershipRole);
      if (guard != null) return guard;
      final body = jsonDecode(await readBody(request)) as Map<String, dynamic>;
      final type = body['type']?.toString();
      final resourceId = body['resourceId']?.toString();
      if (type == null || type.isEmpty) {
        return jsonErr('type required');
      }
      final rawDays = body['expiresInDays'];
      final expiresInDays =
          rawDays is num ? rawDays.toInt() : int.tryParse('$rawDays') ?? 30;
      final auth = authFrom(request)!;

      if (type == 'waf') {
        final filters = body['filters'] is Map
            ? Map<String, dynamic>.from(body['filters'] as Map)
            : <String, dynamic>{};
        final share = await store.createWafShareToken(
          projectId: id,
          filters: filters,
          createdBy: auth.userId,
          expiresInDays: expiresInDays,
        );
        final token = share['token'] as String;
        final path = '${config.dashboardUrlPath}/share/$token';
        return Response.ok(
          jsonEncode({
            'ok': true,
            'token': token,
            'url': '${config.publicUrl}$path',
            'path': '/share/$token',
            'expiresAt': share['expiresAt'],
          }),
          headers: {'Content-Type': 'application/json'},
        );
      }

      if (type == 'uptime') {
        final days = (body['days'] is num)
            ? (body['days'] as num).toInt()
            : int.tryParse('${body['days'] ?? ''}') ??
                kUptimeHistoryDefaultDays;
        final share = await store.createUptimeShareToken(
          projectId: id,
          days: days,
          createdBy: auth.userId,
          expiresInDays: expiresInDays,
        );
        final token = share['token'] as String;
        final path = '${config.dashboardUrlPath}/share/$token';
        return Response.ok(
          jsonEncode({
            'ok': true,
            'token': token,
            'url': '${config.publicUrl}$path',
            'path': '/share/$token',
            'expiresAt': share['expiresAt'],
            'days': share['days'],
          }),
          headers: {'Content-Type': 'application/json'},
        );
      }

      if (resourceId == null || resourceId.isEmpty) {
        return jsonErr('type and resourceId required');
      }
      if (!{'event', 'issue'}.contains(type))
        return jsonErr('type must be event, issue, waf, or uptime');
      final share = await store.createShareToken(
        projectId: id,
        resourceType: type,
        resourceId: resourceId,
        createdBy: auth.userId,
        expiresInDays: expiresInDays,
      );
      if (share == null) return jsonErr('Resource not found', status: 404);
      final token = share['token'] as String;
      final path = '${config.dashboardUrlPath}/share/$token';
      return Response.ok(
        jsonEncode({
          'ok': true,
          'token': token,
          'url': '${config.publicUrl}$path',
          'path': '/share/$token',
          'expiresAt': share['expiresAt'],
        }),
        headers: {'Content-Type': 'application/json'},
      );
    });
  });

  router.get('/projects/<id>/geo', (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final geo = await store.geoBreakdown(id,
          window: _window(request.url.queryParameters));
      return Response.ok(jsonEncode({'ok': true, 'geo': geo}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.get('/projects/<id>/analytics/routes',
      (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final routes = await analytics.distinctRoutes(id,
          window: _window(request.url.queryParameters, defaultDays: 30));
      return Response.ok(jsonEncode({'ok': true, 'routes': routes}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.get('/projects/<id>/analytics/friction',
      (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      if (!(await store.db.ensureSchema()).frictionReady)
        throw PendingMigrationException(frictionMigration);
      try {
        final friction = await analytics.frictionSummary(id,
            window: _window(request.url.queryParameters, defaultDays: 7));
        return Response.ok(jsonEncode({'ok': true, 'friction': friction}),
            headers: {'Content-Type': 'application/json'});
      } on PeriodTimeoutException {
        return Response(
          503,
          body: jsonEncode({
            'ok': false,
            'error': 'Friction query timed out',
            'retryable': true,
          }),
          headers: {
            'Content-Type': 'application/json',
            'Retry-After': '5',
          },
        );
      }
    });
  });

  router.get('/projects/<id>/analytics/funnel',
      (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final stepsParam = request.url.queryParameters['steps'] ?? '';
      final steps = stepsParam
          .split(',')
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();
      if (steps.isEmpty)
        return jsonErr('steps query required (comma-separated routes)');
      final funnel = await analytics.funnel(id, steps,
          window: _window(request.url.queryParameters, defaultDays: 30));
      return Response.ok(jsonEncode({'ok': true, 'funnel': funnel}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.get('/projects/<id>/analytics/retention',
      (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final weeks =
          int.tryParse(request.url.queryParameters['weeks'] ?? '') ?? 8;
      final data = await analytics.retention(id, weeks: weeks);
      return Response.ok(jsonEncode({'ok': true, 'retention': data}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.get('/projects/<id>/analytics/releases',
      (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final releases = await analytics.releaseComparison(id,
          window: _window(request.url.queryParameters, defaultDays: 30));
      return Response.ok(jsonEncode({'ok': true, 'releases': releases}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.get('/projects/<id>/api-hits', (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final q = request.url.queryParameters;
      DateTime? date(String? s) =>
          s != null && RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(s)
              ? DateTime.tryParse('${s}Z')
              : null;
      final now = DateTime.now().toUtc();
      final from =
          date(q['from']) ?? DateTime.utc(now.year, now.month, now.day);
      final to = date(q['to']) ?? from;
      final span = to.difference(from).inDays + 1;
      if (span < 1) return jsonErr('to must be on or after from');
      if (span > 90) return jsonErr('Max 90 days per range');
      final data = await analytics.apiHits(id,
          from: from, to: to, tz: q['tz'] ?? 'UTC', endpoint: q['endpoint']);
      return Response.ok(jsonEncode({'ok': true, ...data}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.get('/projects/<id>/sessions', (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      if (!(await store.db.ensureSchema()).frictionReady)
        throw PendingMigrationException(frictionMigration);
      await store.closeStaleSessions(projectId: id);
      final q = request.url.queryParameters;
      final filter = parseSessionListFilter(q);
      final limit =
          int.tryParse(q['limit'] ?? '')?.clamp(1, filter.active ? 50 : 200) ??
              50;
      final window = filter.active
          ? boundSessionFilterWindow(_window(q, defaultDays: 7))
          : _window(q);
      final page = await analytics.listSessionsPage(
        id,
        window: window,
        limit: limit,
        cursor: q['cursor'],
        userId: q['userId'] ?? q['user_id'],
        filter: filter,
      );
      final sessions = page['sessions'] as List;
      return Response.ok(
          jsonEncode({
            'ok': true,
            'sessions': sessions,
            if (page['scanLimited'] == true) 'scanLimited': true,
            'pagination': {
              'limit': limit,
              'hasMore': page['hasMore'] == true,
              if (page['nextCursor'] != null) 'nextCursor': page['nextCursor'],
            },
          }),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.get('/projects/<id>/sessions/<sessionId>/timeline',
      (Request request, String id, String sessionId) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      await store.closeStaleSessions(projectId: id);
      final detail = await store.sessionTimelineEvents(id, sessionId);
      final events = detail.events;
      var timeline = await analytics.sessionTimeline(id, sessionId);
      if (timeline == null && events.isEmpty)
        return jsonErr('Session not found', status: 404);
      timeline ??= {
        'id': sessionId,
        'userId': null,
        'startedAt': events.first['occurredAt'],
        'endedAt': events.last['occurredAt'],
        'durationMs': null,
        'timeline': <Map<String, dynamic>>[],
        'friction': <Map<String, dynamic>>[],
      };
      timeline['events'] = events;
      timeline['eventCount'] = events.length;
      timeline['eventsTruncated'] = detail.truncated;
      timeline['screenTrail'] = detail.screenTrail;
      timeline['screens'] = await screenStore.labels(id);
      timeline['timelineConfig'] = detail.timelineConfig;
      DateTime? last;
      void consider(Object? raw) {
        final t =
            raw is DateTime ? raw.toUtc() : DateTime.tryParse('$raw')?.toUtc();
        if (t == null) return;
        if (last == null || t.isAfter(last!)) last = t;
      }

      consider(timeline['lastSeenAt']);
      consider(timeline['startedAt']);
      for (final e in events) {
        consider(e['occurredAt']);
      }
      for (final step in [
        ...?(timeline['timeline'] as List?),
        ...detail.screenTrail
      ]) {
        if (step is! Map) continue;
        consider(step['at'] ?? step['timestamp'] ?? step['time']);
      }
      if (detail.truncated)
        consider(await store.sessionMaxOccurredAt(id, sessionId));
      if (last != null) timeline['lastSeenAt'] = last!.toIso8601String();
      final startedAt =
          DateTime.tryParse('${timeline['startedAt'] ?? ''}')?.toUtc();
      final storedEnd =
          DateTime.tryParse('${timeline['endedAt'] ?? ''}')?.toUtc();
      if (storedEnd != null) {
        var end = storedEnd;
        if (last != null && last!.isAfter(end)) end = last!;
        if (startedAt != null && end.isBefore(startedAt)) end = startedAt;
        timeline['endedAt'] = end.toIso8601String();
        timeline['isActive'] = false;
        final computed = startedAt == null
            ? 0
            : end.difference(startedAt).inMilliseconds.clamp(0, 1 << 31);
        final storedDur = timeline['durationMs'];
        final storedMs = storedDur is num
            ? storedDur.toInt()
            : int.tryParse('${storedDur ?? ''}');
        timeline['durationMs'] = storedMs == null || storedMs <= 0
            ? computed
            : (storedMs > computed ? storedMs : computed);
      } else {
        timeline['endedAt'] = null;
        timeline['isActive'] = true;
      }
      final keys = await store.projectRedactKeys(id);
      timeline =
          redactReadMap(Map<String, dynamic>.from(timeline), extraKeys: keys);
      return Response.ok(jsonEncode({'ok': true, 'session': timeline}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.get('/projects/<id>/sdk-health', (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final w = _optionalWindow(request.url.queryParameters) ??
          _window(request.url.queryParameters);
      final health = await store.sdkHealth(id, window: w);
      return Response.ok(jsonEncode({'ok': true, 'health': health}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.get('/projects/<id>/settings', (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      try {
        final settings = await store.getProjectSettings(id);
        return Response.ok(jsonEncode({'ok': true, 'settings': settings}),
            headers: {'Content-Type': 'application/json'});
      } on ArgumentError {
        return jsonErr('Project not found', status: 404);
      }
    });
  });

  router.patch('/projects/<id>/settings', (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore, write: true);
      if (guard != null) return guard;
      try {
        final body =
            jsonDecode(await readBody(request)) as Map<String, dynamic>;
        final settings = await store.updateProjectSettings(id, body);
        return Response.ok(jsonEncode({'ok': true, 'settings': settings}),
            headers: {'Content-Type': 'application/json'});
      } on FormatException catch (e) {
        return jsonErr(e.message, status: 400);
      } on ArgumentError {
        return jsonErr('Project not found', status: 404);
      }
    });
  });

  router.get('/projects/<id>/health-check', (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final script = await healthCheckStore.getScript(id);
      final runs = await healthCheckStore.listRuns(id, limit: 1);
      var shareMeta = await store.getHealthCheckShareMeta(id);
      if (shareMeta == null &&
          runs.isNotEmpty &&
          runs.first['report'] != null) {
        final runId = runs.first['id'] as String;
        final run = await healthCheckStore.getRun(id, runId);
        if (run != null && run['report'] != null) {
          await store.upsertHealthCheckShareSnapshot(
            projectId: id,
            snapshot: {
              'runId': run['id'],
              'status': run['status'],
              if (run['startedAt'] != null) 'startedAt': run['startedAt'],
              if (run['finishedAt'] != null) 'finishedAt': run['finishedAt'],
              if (run['durationMs'] != null) 'durationMs': run['durationMs'],
              'report': Map<String, dynamic>.from(run['report'] as Map),
            },
          );
          shareMeta = await store.getHealthCheckShareMeta(id);
        }
      }
      Map<String, dynamic>? share;
      if (shareMeta != null) {
        final token = shareMeta['token'] as String;
        share = {
          'token': token,
          'url': dashboardShareUrl(config, token),
          'path': '${config.dashboardUrlPath}/share/$token',
          'expiresAt': shareMeta['expiresAt'],
          if (shareMeta['updatedAt'] != null)
            'updatedAt': shareMeta['updatedAt'],
        };
      }
      return Response.ok(
        jsonEncode({
          'ok': true,
          'script': script,
          'uptime': (await healthCheckStore.getUptime(id)).toJson(),
          'uptimeIntervalMinutes': kUptimeMonitorIntervalMinutes,
          'latestRun': runs.isEmpty ? null : runs.first,
          if (share != null) 'share': share,
        }),
        headers: {'Content-Type': 'application/json'},
      );
    });
  });

  router.put('/projects/<id>/health-check/script',
      (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore, write: true);
      if (guard != null) return guard;
      try {
        final body =
            jsonDecode(await readBody(request)) as Map<String, dynamic>;
        final script = body['script']?.toString() ?? '';
        final auth = authFrom(request);
        final saved = await healthCheckStore.saveScript(
          projectId: id,
          script: script,
          updatedBy: auth?.userId,
        );
        return Response.ok(jsonEncode({'ok': true, 'script': saved}),
            headers: {'Content-Type': 'application/json'});
      } on ArgumentError catch (e) {
        return jsonErr('$e', status: 400);
      }
    });
  });

  router.put('/projects/<id>/health-check/uptime',
      (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore, write: true);
      if (guard != null) return guard;
      try {
        final body =
            jsonDecode(await readBody(request)) as Map<String, dynamic>;
        final current = await healthCheckStore.getUptime(id);
        final enabled = body.containsKey('enabled')
            ? body['enabled'] == true
            : current.enabled;
        late final UptimeMonitorConfig next;
        if (body['targets'] is List) {
          final prevByUrl = {for (final t in current.targets) t.url.trim(): t};
          final targets = <UptimeTarget>[];
          for (final raw in body['targets'] as List) {
            if (raw is! Map) continue;
            final incoming =
                UptimeTarget.fromJson(Map<String, dynamic>.from(raw));
            if (incoming.url.isEmpty) continue;
            final prev = prevByUrl[incoming.url];
            targets.add((prev ?? incoming).copyWith(
              url: incoming.url,
              expectedReachability: incoming.expectedReachability,
              note: incoming.note,
            ));
          }
          next = UptimeMonitorConfig(enabled: enabled, targets: targets);
        } else if (body['urls'] is List) {
          final text =
              (body['urls'] as List).map((e) => e.toString()).join('\n');
          next = UptimeMonitorConfig.fromUrlsText(
              enabled: enabled, text: text, previous: current.targets);
        } else if (body.containsKey('urlsText') || body.containsKey('url')) {
          final text = body['urlsText']?.toString() ??
              body['url']?.toString() ??
              current.urlsText;
          next = UptimeMonitorConfig.fromUrlsText(
              enabled: enabled, text: text, previous: current.targets);
        } else {
          next = current.copyWith(enabled: enabled);
        }
        final saved = await healthCheckStore.saveUptime(id, next);
        return Response.ok(jsonEncode({'ok': true, 'uptime': saved.toJson()}),
            headers: {'Content-Type': 'application/json'});
      } on ArgumentError catch (e) {
        return jsonErr('$e', status: 400);
      }
    });
  });

  router.post('/projects/<id>/health-check/uptime/check',
      (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore, write: true);
      if (guard != null) return guard;
      if (uptimeRunner == null)
        return jsonErr('Notifications not configured', status: 503);
      try {
        final uptime = await healthCheckStore.getUptime(id);
        if (!uptime.enabled || !uptime.hasUrl) {
          return jsonErr(
              'Enable uptime monitoring and set at least one URL first',
              status: 400);
        }
        final name = await notificationStore?.projectName(id) ?? id;
        final result = await uptimeRunner.checkProject(
          projectId: id,
          projectName: name,
          uptime: uptime,
        );
        return Response.ok(jsonEncode({'ok': true, 'uptime': result.toJson()}),
            headers: {'Content-Type': 'application/json'});
      } on ArgumentError catch (e) {
        return jsonErr('$e', status: 400);
      }
    });
  });

  router.get('/projects/<id>/health-check/uptime/history',
      (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final q = request.url.queryParameters;
      final days = int.tryParse(q['days'] ?? '') ?? kUptimeHistoryDefaultDays;
      final history =
          await healthCheckStore.uptimeHistory(id, days: days, url: q['url']);
      return Response.ok(jsonEncode({'ok': true, ...history}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.post('/projects/<id>/health-check/uptime/share',
      (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore) ??
          await ensureCredentialsAccess(
              auth: authFrom(request)!,
              projectId: id,
              membership: authStore.membershipRole);
      if (guard != null) return guard;
      final raw = await readBody(request);
      final body = raw.trim().isEmpty
          ? <String, dynamic>{}
          : jsonDecode(raw) as Map<String, dynamic>;
      final days = (body['days'] is num)
          ? (body['days'] as num).toInt()
          : int.tryParse('${body['days'] ?? ''}') ?? kUptimeHistoryDefaultDays;
      final expiresInDays = (body['expiresInDays'] is num)
          ? (body['expiresInDays'] as num).toInt()
          : int.tryParse('${body['expiresInDays'] ?? ''}') ?? 30;
      final auth = authFrom(request)!;
      final share = await store.createUptimeShareToken(
        projectId: id,
        days: days,
        createdBy: auth.userId,
        expiresInDays: expiresInDays,
      );
      final token = share['token'] as String;
      final path = '${config.dashboardUrlPath}/share/$token';
      return Response.ok(
        jsonEncode({
          'ok': true,
          'token': token,
          'url': '${config.publicUrl}$path',
          'path': path,
          'expiresAt': share['expiresAt'],
          'days': share['days'],
        }),
        headers: {'Content-Type': 'application/json'},
      );
    });
  });

  router.post('/projects/<id>/health-check/run',
      (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore, write: true);
      if (guard != null) return guard;
      try {
        final auth = authFrom(request);
        final run = await healthCheckRunner.run(id, triggeredBy: auth?.userId);
        final shareMeta = await store.getHealthCheckShareMeta(id);
        Map<String, dynamic>? share;
        if (shareMeta != null) {
          final token = shareMeta['token'] as String;
          share = {
            'token': token,
            'url': dashboardShareUrl(config, token),
            'path': '${config.dashboardUrlPath}/share/$token',
            'expiresAt': shareMeta['expiresAt'],
            if (shareMeta['updatedAt'] != null)
              'updatedAt': shareMeta['updatedAt'],
          };
        }
        return Response.ok(
          jsonEncode(
              {'ok': true, 'run': run, if (share != null) 'share': share}),
          headers: {'Content-Type': 'application/json'},
        );
      } on ArgumentError catch (e) {
        return jsonErr('$e', status: 400);
      } on StateError catch (e) {
        return jsonErr('$e', status: 409);
      }
    });
  });

  router.get('/projects/<id>/health-check/runs',
      (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final limit = int.tryParse(request.url.queryParameters['limit'] ?? '')
              ?.clamp(1, 100) ??
          20;
      final runs = await healthCheckStore.listRuns(id, limit: limit);
      return Response.ok(jsonEncode({'ok': true, 'runs': runs}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.get('/projects/<id>/health-check/runs/<runId>',
      (Request request, String id, String runId) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final run = await healthCheckStore.getRun(id, runId);
      if (run == null) return jsonErr('Run not found', status: 404);
      return Response.ok(jsonEncode({'ok': true, 'run': run}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  if (notifications != null && notificationStore != null) {
    router.get('/notifications/deliveries', (Request request) async {
      return _api(() async {
        final auth = authFrom(request)!;
        final limit =
            (int.tryParse(request.url.queryParameters['limit'] ?? '') ?? 100)
                .clamp(1, 200);
        final hours =
            (int.tryParse(request.url.queryParameters['hours'] ?? '') ?? 24)
                .clamp(1, 720);
        final deliveries = await notificationStore.listAllDeliveries(
            userId: auth.userId, admin: auth.isAdmin, limit: limit);
        final summary = await notificationStore.globalDeliverySummary(
            userId: auth.userId, admin: auth.isAdmin, hours: hours);
        return Response.ok(
            jsonEncode(
                {'ok': true, 'deliveries': deliveries, 'summary': summary}),
            headers: {'Content-Type': 'application/json'});
      });
    });

    router.get('/projects/<id>/notifications',
        (Request request, String id) async {
      return _api(() async {
        final guard = await _projectGuard(request, id, authStore);
        if (guard != null) return guard;
        final denied = await ensureProjectNotificationsManage(
          auth: authFrom(request)!,
          projectId: id,
          membership: authStore.membershipRole,
        );
        if (denied != null) return denied;
        final configJson = await notificationStore.getClientConfig(
          id,
          platform: await notifications.platformStore.getNotificationPolicy(),
          telegramBotConfigured: config.telegramBotConfigured,
        );
        return Response.ok(
            jsonEncode({'ok': true, 'notifications': configJson}),
            headers: {'Content-Type': 'application/json'});
      });
    });

    router.patch('/projects/<id>/notifications',
        (Request request, String id) async {
      return _api(() async {
        final denied = await ensureProjectNotificationsManage(
          auth: authFrom(request)!,
          projectId: id,
          membership: authStore.membershipRole,
        );
        if (denied != null) return denied;
        try {
          final body =
              jsonDecode(await readBody(request)) as Map<String, dynamic>;
          await notificationStore.updateConfig(id, body);
          final configJson = await notificationStore.getClientConfig(
            id,
            platform: await notifications.platformStore.getNotificationPolicy(),
            telegramBotConfigured: config.telegramBotConfigured,
          );
          return Response.ok(
              jsonEncode({'ok': true, 'notifications': configJson}),
              headers: {'Content-Type': 'application/json'});
        } on ArgumentError {
          return jsonErr('Project not found', status: 404);
        }
      });
    });

    router.post('/projects/<id>/notifications/telegram/connect',
        (Request request, String id) async {
      return _api(() async {
        final denied = await ensureProjectNotificationsManage(
          auth: authFrom(request)!,
          projectId: id,
          membership: authStore.membershipRole,
        );
        if (denied != null) return denied;
        if (!config.telegramBotConfigured)
          return jsonErr('Telegram bot is not configured', status: 400);
        final token = await notificationStore.createTelegramLink(id);
        final expiresAt = DateTime.now()
            .toUtc()
            .add(const Duration(minutes: 15))
            .toIso8601String();
        return Response.ok(
          jsonEncode({
            'ok': true,
            'url': 'https://t.me/${config.telegramBotUsername}?start=$token',
            'expiresAt': expiresAt,
          }),
          headers: {'Content-Type': 'application/json'},
        );
      });
    });

    router.post('/projects/<id>/notifications/telegram/disconnect',
        (Request request, String id) async {
      return _api(() async {
        final denied = await ensureProjectNotificationsManage(
          auth: authFrom(request)!,
          projectId: id,
          membership: authStore.membershipRole,
        );
        if (denied != null) return denied;
        try {
          await notificationStore.clearTelegramChat(id);
        } on ArgumentError {
          return jsonErr('Project not found', status: 404);
        }
        final configJson = await notificationStore.getClientConfig(
          id,
          platform: await notifications.platformStore.getNotificationPolicy(),
          telegramBotConfigured: config.telegramBotConfigured,
        );
        return Response.ok(
            jsonEncode({'ok': true, 'notifications': configJson}),
            headers: {'Content-Type': 'application/json'});
      });
    });

    router.post('/projects/<id>/notifications/test',
        (Request request, String id) async {
      return _api(() async {
        final denied = await ensureProjectNotificationsManage(
          auth: authFrom(request)!,
          projectId: id,
          membership: authStore.membershipRole,
        );
        if (denied != null) return denied;
        final body =
            jsonDecode(await readBody(request)) as Map<String, dynamic>;
        final channel = body['channel']?.toString();
        if (channel == null || !kNotificationChannels.contains(channel))
          return jsonErr('channel is required');
        final config = await notificationStore.getConfig(id);
        final platform =
            await notifications.platformStore.getNotificationPolicy();
        try {
          await notifications.sendTest(
              projectId: id,
              channel: channel,
              notifications: config,
              platform: platform);
        } catch (e) {
          final msg = '$e'.replaceFirst(
              RegExp(r'^(Exception: )?Failed after \d+ attempts: '), '');
          return jsonErr(msg, status: 400);
        }
        return Response.ok(jsonEncode({'ok': true}),
            headers: {'Content-Type': 'application/json'});
      });
    });

    router.get('/projects/<id>/notifications/channels',
        (Request request, String id) async {
      return _api(() async {
        final guard = await _projectGuard(request, id, authStore);
        if (guard != null) return guard;
        final config = await notificationStore.getConfig(id);
        final platform =
            await notifications.platformStore.getNotificationPolicy();
        final channels =
            readyNotificationChannels(config: config, platform: platform);
        return Response.ok(jsonEncode({'ok': true, 'channels': channels}),
            headers: {'Content-Type': 'application/json'});
      });
    });

    router.post('/projects/<id>/notifications/share',
        (Request request, String id) async {
      return _api(() async {
        final guard = await _projectGuard(request, id, authStore) ??
            await ensureProjectNotificationsManage(
                auth: authFrom(request)!,
                projectId: id,
                membership: authStore.membershipRole);
        if (guard != null) return guard;
        final body =
            jsonDecode(await readBody(request)) as Map<String, dynamic>;
        final resourceType = body['resourceType']?.toString();
        final resourceId = body['resourceId']?.toString();
        final rawChannels = body['channels'];
        if (resourceType == null ||
            !{'issue', 'event'}.contains(resourceType)) {
          return jsonErr('resourceType must be issue or event');
        }
        if (resourceId == null || resourceId.isEmpty)
          return jsonErr('resourceId is required');
        if (rawChannels is! List || rawChannels.isEmpty)
          return jsonErr('channels is required');
        final channels = rawChannels.map((e) => e.toString()).toList();
        final config = await notificationStore.getConfig(id);
        final platform =
            await notifications.platformStore.getNotificationPolicy();
        try {
          final result = await notifications.sendShare(
            projectId: id,
            resourceType: resourceType,
            resourceId: resourceId,
            channels: channels,
            notifications: config,
            platform: platform,
            sentByUserId: authFrom(request)?.userId,
          );
          return Response.ok(jsonEncode({'ok': true, ...result}),
              headers: {'Content-Type': 'application/json'});
        } on ArgumentError catch (e) {
          final msg = '$e'
              .replaceFirst('Invalid argument (parameters): ', '')
              .replaceFirst('Invalid argument: ', '');
          return jsonErr(msg, status: 400);
        }
      });
    });

    router.get('/projects/<id>/notifications/deliveries',
        (Request request, String id) async {
      return _api(() async {
        final denied = await ensureProjectNotificationsManage(
          auth: authFrom(request)!,
          projectId: id,
          membership: authStore.membershipRole,
        );
        if (denied != null) return denied;
        final limit =
            int.tryParse(request.url.queryParameters['limit'] ?? '') ?? 50;
        final hours =
            int.tryParse(request.url.queryParameters['hours'] ?? '') ?? 24;
        final deliveries = await notificationStore.listDeliveries(id,
            limit: limit.clamp(1, 200));
        final summary = await notificationStore.deliverySummary(id,
            hours: hours.clamp(1, 720));
        return Response.ok(
            jsonEncode(
                {'ok': true, 'deliveries': deliveries, 'summary': summary}),
            headers: {'Content-Type': 'application/json'});
      });
    });
  }

  router.get('/projects/<id>/members', (Request request, String id) async {
    return _api(() async {
      final denied = await ensureProjectMembersManage(
        auth: authFrom(request)!,
        projectId: id,
        membership: authStore.membershipRole,
      );
      if (denied != null) return denied;
      if (!authFrom(request)!.isAdmin && !await store.projectExists(id)) {
        return jsonErr('Project not found', status: 404);
      }
      final members = await authStore.listProjectMembers(id);
      return Response.ok(jsonEncode({'ok': true, 'members': members}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.post('/projects/<id>/members', (Request request, String id) async {
    return _api(() async {
      final denied = await ensureProjectMembersManage(
        auth: authFrom(request)!,
        projectId: id,
        membership: authStore.membershipRole,
      );
      if (denied != null) return denied;
      try {
        final body =
            jsonDecode(await readBody(request)) as Map<String, dynamic>;
        final email = body['email']?.toString();
        final password = body['password']?.toString();
        final role = body['role']?.toString();
        if (email == null || email.trim().isEmpty)
          return jsonErr('email is required');
        if (role == null || role.isEmpty) return jsonErr('role is required');
        final member = await authStore.addProjectMember(
          projectId: id,
          email: email,
          password: password,
          role: role,
        );
        return Response.ok(jsonEncode({'ok': true, 'member': member}),
            headers: {'Content-Type': 'application/json'});
      } on ArgumentError catch (e) {
        return jsonErr(e.message ?? '$e', status: 400);
      }
    });
  });

  router.patch('/projects/<id>/members/<userId>',
      (Request request, String id, String userId) async {
    return _api(() async {
      final denied = await ensureProjectMembersManage(
        auth: authFrom(request)!,
        projectId: id,
        membership: authStore.membershipRole,
      );
      if (denied != null) return denied;
      try {
        final body =
            jsonDecode(await readBody(request)) as Map<String, dynamic>;
        final role = body['role']?.toString();
        if (role == null || role.isEmpty) return jsonErr('role is required');
        final member = await authStore.updateProjectMemberRole(
            projectId: id, userId: userId, role: role);
        return Response.ok(jsonEncode({'ok': true, 'member': member}),
            headers: {'Content-Type': 'application/json'});
      } on ArgumentError catch (e) {
        return jsonErr(e.message ?? '$e', status: 400);
      }
    });
  });

  router.delete('/projects/<id>/members/<userId>',
      (Request request, String id, String userId) async {
    return _api(() async {
      final denied = await ensureProjectMembersManage(
        auth: authFrom(request)!,
        projectId: id,
        membership: authStore.membershipRole,
      );
      if (denied != null) return denied;
      try {
        await authStore.removeProjectMember(projectId: id, userId: userId);
        return Response.ok('{"ok":true}',
            headers: {'Content-Type': 'application/json'});
      } on ArgumentError catch (e) {
        return jsonErr(e.message ?? '$e', status: 400);
      }
    });
  });

  router.get('/projects/<id>/dashboard-logs',
      (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final q = request.url.queryParameters;
      final logs = await store.listDashboardLogs(
        id,
        level: q['level'],
        limit: int.tryParse(q['limit'] ?? '')?.clamp(1, 200) ?? 100,
      );
      return Response.ok(jsonEncode({'ok': true, 'logs': logs}),
          headers: {'Content-Type': 'application/json'});
    });
  });

  router.post('/projects/<id>/dashboard-logs',
      (Request request, String id) async {
    return _api(() async {
      final guard = await _projectGuard(request, id, authStore);
      if (guard != null) return guard;
      final auth = authFrom(request)!;
      final body = jsonDecode(await readBody(request)) as Map<String, dynamic>;
      final message = body['message']?.toString().trim();
      if (message == null || message.isEmpty)
        return jsonErr('message is required');
      await store.appendDashboardLog(
        projectId: id,
        userId: auth.userId,
        level: body['level']?.toString() ?? 'error',
        message: message,
        route: body['route']?.toString(),
        context: body['context'] is Map
            ? Map<String, dynamic>.from(body['context'] as Map)
            : null,
      );
      return Response.ok('{"ok":true}',
          headers: {'Content-Type': 'application/json'});
    });
  });

  return (Request request) async {
    try {
      await store.db.guardDashboardPool();
    } on PoolBusyException catch (e) {
      return Response(
        503,
        body: jsonEncode({'ok': false, 'error': '$e', 'retryable': true}),
        headers: {'Content-Type': 'application/json', 'Retry-After': '2'},
      );
    }
    return router.call(request);
  };
}
