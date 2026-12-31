import 'dart:io';

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';

import '../config/server_config.dart';
import '../db/scout_db.dart';
import '../notifications/notification_dispatcher.dart';
import '../notifications/notification_router.dart';
import '../patterns/eligibility.dart';
import '../patterns/journey_event.dart';
import '../patterns/pattern_catalog.dart';
import '../store/health_check_store.dart';
import '../store/notification_store.dart';
import '../store/problem_store.dart';
import '../util/dashboard_links.dart';
import 'alert_gate.dart';
import 'alert_payload.dart';
import 'alert_store.dart';

typedef AlertSender = Future<void> Function({
  required NotificationJob job,
  required ProjectNotificationConfig config,
  required String projectName,
});

class AlertRunner {
  AlertRunner(
    this.db, {
    required this.config,
    AlertStore? alerts,
    ProblemStore? problems,
    NotificationStore? notifications,
    NotificationDispatcher? dispatcher,
    HealthCheckStore? health,
    this.send,
  })  : alerts = alerts ?? AlertStore(db),
        problems = problems ?? ProblemStore(db),
        notifications = notifications ?? NotificationStore(db),
        dispatcher = dispatcher ?? NotificationDispatcher(),
        health = health ?? HealthCheckStore(db);

  final ScoutDb db;
  final ServerConfig config;
  final AlertStore alerts;
  final ProblemStore problems;
  final NotificationStore notifications;
  final NotificationDispatcher dispatcher;
  final HealthCheckStore health;
  final AlertSender? send;

  Future<int> runAll({DateTime? now}) async {
    final conn = await db.connect();
    var n = 0;
    for (final row in await conn.execute('SELECT id, name, settings FROM projects')) {
      n += await runProject(
        row[0] as String,
        projectName: row[1] as String? ?? row[0] as String,
        settingsJson: row[2],
        now: now,
      );
    }
    return n;
  }

  Future<int> runProject(
    String projectId, {
    String? projectName,
    Object? settingsJson,
    DateTime? now,
  }) async {
    final at = (now ?? DateTime.now()).toUtc();
    final conn = await db.connect();
    var settingsMap = settingsJson;
    var name = projectName;
    if (settingsMap == null || name == null) {
      final rows = await conn.execute(
        Sql.named('SELECT name, settings FROM projects WHERE id = @id'),
        parameters: {'id': projectId},
      );
      if (rows.isEmpty) return 0;
      name ??= rows.first[0] as String? ?? projectId;
      settingsMap ??= rows.first[1];
    }
    final projectSettings = settingsMap is Map
        ? Map<String, dynamic>.from(settingsMap)
        : <String, dynamic>{};
    final alertSettings = settingsFromProject(projectSettings);
    if (alertSettings.off) return 0;

    final findings = [
      ...await problems.list(projectId, limit: 1000, includeExpected: true),
      ...await _uptimeFindings(projectId),
    ];
    final patterns = {
      for (final p in await loadEffectivePatterns(db, projectId)) p.id: p,
    };
    final grouped = <String, List<Map<String, dynamic>>>{};
    for (final f in findings) {
      grouped.putIfAbsent(incidentFingerprint(f), () => []).add(f);
    }

    var n = 0;
    final liveKeys = grouped.keys.toSet();
    for (final entry in grouped.entries) {
      n += await _handleGroup(
        projectId: projectId,
        projectName: name,
        fingerprint: entry.key,
        findings: entry.value,
        patterns: patterns,
        projectSettings: projectSettings,
        alertSettings: alertSettings,
        now: at,
      );
    }

    for (final incident in await alerts.openIncidents(projectId)) {
      final fp = '${incident['fingerprint']}';
      if (liveKeys.contains(fp)) continue;
      n += await _resolveIncident(
        projectId: projectId,
        projectName: name,
        incident: incident,
        alertSettings: alertSettings,
        now: at,
      );
    }

    await _maybeDigest(
      projectId: projectId,
      projectName: name,
      alertSettings: alertSettings,
      now: at,
    );
    return n;
  }

  Future<int> _handleGroup({
    required String projectId,
    required String projectName,
    required String fingerprint,
    required List<Map<String, dynamic>> findings,
    required Map<String, PatternDef> patterns,
    required Map<String, dynamic> projectSettings,
    required ProjectAlertSettings alertSettings,
    required DateTime now,
  }) async {
    findings.sort((a, b) => severityRank('${b['severity']}').compareTo(severityRank('${a['severity']}')));
    final lead = findings.first;
    final severity = '${lead['severity'] ?? 'medium'}';
    if (severity.isEmpty || severity == 'null') return 0;
    final title = '${lead['title'] ?? 'Detector finding'}';
    final patternIds = {
      for (final f in findings) '${f['detector'] ?? (f['payload'] is Map ? (f['payload'] as Map)['patternId'] : '')}',
    }..remove('');
    final existing = await alerts.openIncident(projectId, fingerprint);
    final prevPayload = existing?['payload'] is Map
        ? Map<String, dynamic>.from(existing!['payload'] as Map)
        : <String, dynamic>{};
    final confirmRuns = (prevPayload['confirmRuns'] as num?)?.toInt() ?? 0;
    final needsConfirm = patternIds.any(fastPathPatterns.contains);
    final nextConfirm = needsConfirm ? confirmRuns + 1 : 2;
    final confirmed = !needsConfirm || nextConfirm >= 2 || '${lead['detector']}' == 'uptime';
    final impact = findings.fold<double>(0, (s, f) => s + impactOf(f));
    final incident = await alerts.upsertIncident(
      projectId: projectId,
      fingerprint: fingerprint,
      severity: severity,
      title: title,
      payload: {
        'patterns': patternIds.toList(),
        'problemIds': [for (final f in findings) f['id']],
        'confirmRuns': nextConfirm,
        'impact': impact,
      },
      now: now,
    );

    var eligible = true;
    PatternEligibility? leadElig;
    final conn = await db.connect();
    for (final id in patternIds) {
      if (id == 'uptime') continue;
      final pattern = patterns[id];
      if (pattern == null) {
        eligible = false;
        continue;
      }
      final e = await projectPatternEligibility(conn, projectId, pattern.id, pattern.version);
      leadElig ??= e;
      if (!e.eligible) eligible = false;
    }

    final expected = findings.any((f) {
      final payload = f['payload'] is Map
          ? Map<String, dynamic>.from(f['payload'] as Map)
          : const <String, dynamic>{};
      return findingHiddenByCurrentSettings(payload, projectSettings);
    });

    final lastAt = DateTime.tryParse('${existing?['lastAlertAt'] ?? ''}');
    final cooldown = parseCooldown(
      patterns[patternIds.firstOrNull ?? '']?.dedupe['cooldown'],
    );
    final cooldownActive = lastAt != null && now.difference(lastAt.toUtc()) < cooldown;
    final lastSev = '${existing?['lastAlertSeverity'] ?? ''}';
    final lastImpact = (prevPayload['lastImpact'] as num?)?.toDouble() ?? 0;
    final escalated = existing?['lastAlertAt'] != null &&
        (severityRank(severity) > severityRank(lastSev) || (lastImpact > 0 && impact >= lastImpact * 2));

    final notify = await notifications.getConfig(projectId);
    final maxPerHour = alertSettings.maxPerHour ?? notify.maxAlertsPerHour;
    final sentHour = await alerts.sentCountSince(projectId);
    final rateLimited = maxPerHour > 0 && sentHour >= maxPerHour;
    final quiet = inQuietHours(alertSettings.quietHours, now);
    final env = _environment(lead);

    final decision = decideAlert(
      settings: alertSettings,
      eligible: eligible,
      patternId: '${lead['detector'] ?? ''}',
      severity: severity,
      expectedBySettings: expected,
      confirmed: confirmed,
      inQuietHours: quiet,
      rateLimited: rateLimited,
      cooldownActive: cooldownActive && existing?['lastAlertAt'] != null,
      escalated: escalated,
      environment: env,
    );

    var effective = decision;
    if (severityRank(severity) <= severityRank('low') &&
        effective.reason == null &&
        (effective.decision == 'preview' || effective.send)) {
      effective = const AlertDecision(
        decision: 'suppressed',
        reason: 'quiet_hours',
      );
    }

    final payload = _payload(
      projectId: projectId,
      projectName: projectName,
      incidentId: '${incident['id']}',
      findings: findings,
      eligibility: leadElig,
    );
    final eventId = await alerts.insertEvent(
      projectId: projectId,
      incidentId: '${incident['id']}',
      problemId: '${lead['id']}',
      patternId: '${lead['detector'] ?? ''}',
      patternVer: lead['patternVer'] is int ? lead['patternVer'] as int : null,
      kind: effective.kind,
      decision: effective.decision == 'sent' && !alertSettings.live ? 'preview' : effective.decision,
      suppressReason: effective.reason,
      severity: severity,
      payload: payload,
      now: now,
    );

    if (effective.send && alertSettings.live) {
      await _fanOut(
        projectId: projectId,
        projectName: projectName,
        eventId: eventId,
        settings: alertSettings,
        notify: notify,
        payload: payload,
        findingUrl: '${payload['findingUrl'] ?? ''}',
      );
      await alerts.markAlerted(incidentId: '${incident['id']}', severity: severity, now: now);
      final stored = await alerts.openIncident(projectId, fingerprint);
      if (stored != null) {
        await alerts.upsertIncident(
          projectId: projectId,
          fingerprint: fingerprint,
          severity: severity,
          title: title,
          payload: {...(stored['payload'] as Map<String, dynamic>), 'lastImpact': impact},
          now: now,
        );
      }
    }
    return 1;
  }

  Future<int> _resolveIncident({
    required String projectId,
    required String projectName,
    required Map<String, dynamic> incident,
    required ProjectAlertSettings alertSettings,
    required DateTime now,
  }) async {
    final previouslySent = incident['lastAlertAt'] != null;
    final decision = decideAlert(
      settings: alertSettings,
      eligible: true,
      patternId: '',
      severity: '${incident['severity'] ?? 'medium'}',
      expectedBySettings: false,
      confirmed: true,
      inQuietHours: false,
      rateLimited: false,
      cooldownActive: false,
      escalated: false,
      resolve: true,
      previouslySent: previouslySent,
    );
    final payload = sanitizeAlertPayload({
      'severity': incident['severity'],
      'title': 'Resolved: ${incident['title']}',
      'projectName': projectName,
      'incidentId': incident['id'],
      'findingUrl': dashboardFindingUrl(config, projectId),
      'kind': 'resolved',
    });
    final eventId = await alerts.insertEvent(
      projectId: projectId,
      incidentId: '${incident['id']}',
      kind: 'resolved',
      decision: decision.decision,
      suppressReason: decision.reason,
      severity: '${incident['severity']}',
      payload: payload,
      now: now,
    );
    if (decision.send) {
      final notify = await notifications.getConfig(projectId);
      await _fanOut(
        projectId: projectId,
        projectName: projectName,
        eventId: eventId,
        settings: alertSettings,
        notify: notify,
        payload: payload,
        findingUrl: dashboardFindingUrl(config, projectId),
      );
    }
    await alerts.resolveIncident('${incident['id']}', now: now);
    return 1;
  }

  Future<void> _maybeDigest({
    required String projectId,
    required String projectName,
    required ProjectAlertSettings alertSettings,
    required DateTime now,
  }) async {
    if (alertSettings.off) return;
    final local = now.add(Duration(hours: alertSettings.quietHours.tz == 'Asia/Dubai' ? 4 : 3));
    if (local.hour != alertSettings.digestHourLocal) return;
    if (await alerts.digestSentToday(projectId, local)) return;
    final held = await alerts.heldEvents(projectId);
    final low = [
      for (final e in held)
        if (e['suppressReason'] == 'quiet_hours' || e['suppressReason'] == 'rate_limit') e,
    ];
    if (low.isEmpty) return;
    final payload = sanitizeAlertPayload({
      'severity': 'low',
      'title': 'Detector digest · ${low.length} held alerts',
      'projectName': projectName,
      'findingUrl': dashboardFindingUrl(config, projectId),
      'kind': 'digest',
    });
    final decision = alertSettings.live ? 'sent' : 'preview';
    final eventId = await alerts.insertEvent(
      projectId: projectId,
      kind: 'digest',
      decision: decision,
      severity: 'low',
      payload: payload,
      now: now,
    );
    if (decision == 'sent') {
      final notify = await notifications.getConfig(projectId);
      await _fanOut(
        projectId: projectId,
        projectName: projectName,
        eventId: eventId,
        settings: alertSettings,
        notify: notify,
        payload: payload,
        findingUrl: dashboardFindingUrl(config, projectId),
      );
    }
  }

  Future<void> sendTest({
    required String projectId,
    required String patternId,
    required String channel,
  }) async {
    final name = await notifications.projectName(projectId) ?? projectId;
    final findings = await problems.list(projectId, includeStale: true, includeResolved: true, limit: 1000);
    Map<String, dynamic>? lead;
    for (final f in findings) {
      if ('${f['detector']}' == patternId) {
        lead = f;
        break;
      }
    }
    lead ??= {
      'id': 'sample',
      'detector': patternId,
      'title': 'Sample $patternId finding',
      'severity': 'medium',
      'payload': {
        'hint': 'Sample detector finding for a test alert.',
        'action': 'No action required.',
        'signal': {'metric': patternId, 'before': 0, 'after': 1, 'window': '1h'},
      },
    };
    final payload = sanitizeAlertPayload({
      ..._payload(
        projectId: projectId,
        projectName: name,
        incidentId: 'test',
        findings: [lead],
      ),
      'title': 'TEST ${lead['title']}',
      'test': true,
      'kind': 'test',
    });
    final eventId = await alerts.insertEvent(
      projectId: projectId,
      problemId: lead['id'] == 'sample' ? null : '${lead['id']}',
      patternId: patternId,
      kind: 'test',
      decision: 'sent',
      severity: '${lead['severity'] ?? 'medium'}',
      payload: payload,
    );
    final notify = await notifications.getConfig(projectId);
    await _sendChannel(
      projectId: projectId,
      projectName: name,
      eventId: eventId,
      channel: channel,
      notify: notify,
      payload: payload,
      findingUrl: dashboardFindingUrl(config, projectId),
    );
  }

  Future<List<Map<String, dynamic>>> _uptimeFindings(String projectId) async {
    final uptime = await health.getUptime(projectId);
    if (!uptime.enabled) return const [];
    return [
      for (final t in uptime.validTargets)
        if (!t.isDisabled && t.lastStatus == 'down')
          {
            'id': 'uptime:${t.url}',
            'detector': 'uptime',
            'fingerprint': t.url,
            'title': 'Uptime down · ${t.url}',
            'severity': 'critical',
            'status': 'open',
            'patternVer': 1,
            'payload': {
              'patternId': 'uptime',
              'scope': {'route': t.url},
              'signal': {
                'metric': 'uptime',
                'before': 'ok',
                'after': 'down',
                'window': 'now',
              },
              'hint': t.lastDetail ?? 'Confirmed unreachable',
              'action': 'Check the origin and recent deploys.',
            },
          },
    ];
  }

  Map<String, dynamic> _payload({
    required String projectId,
    required String projectName,
    required String incidentId,
    required List<Map<String, dynamic>> findings,
    PatternEligibility? eligibility,
  }) {
    final lead = findings.first;
    final payload = lead['payload'] is Map
        ? Map<String, dynamic>.from(lead['payload'] as Map)
        : <String, dynamic>{};
    final signal = payload['signal'] is Map
        ? Map<String, dynamic>.from(payload['signal'] as Map)
        : <String, dynamic>{};
    final scope = payload['scope'] is Map
        ? Map<String, dynamic>.from(payload['scope'] as Map)
        : <String, dynamic>{};
    final examples = payload['examples'] is List ? payload['examples'] as List : const [];
    final sessionId = examples.isEmpty ? null : examples.first.toString();
    return sanitizeAlertPayload({
      'severity': lead['severity'],
      'title': lead['title'],
      'projectName': projectName,
      'metric': signal['metric'],
      'before': signal['before'] ?? signal['expected'],
      'after': signal['after'] ?? signal['observed'],
      'observed': signal['observed'],
      'expected': signal['expected'],
      'window': signal['window'],
      'environment': scope['environment'] ?? payload['environment'] ?? 'production',
      'route': scope['route'] ?? scope['network.route'],
      'screen': scope['screen'],
      'release': scope['release'],
      'hint': payload['hint_en'] ?? payload['hint'],
      'action': payload['action_en'] ?? payload['action'],
      'findingUrl': dashboardFindingUrl(config, projectId),
      if (sessionId != null && sessionId.isNotEmpty) 'sessionId': sessionId,
      if (sessionId != null && sessionId.isNotEmpty)
        'sessionUrl': dashboardSessionUrl(config, projectId, sessionId),
      if (eligibility != null) 'precision': double.parse(eligibility.precision.toStringAsFixed(2)),
      if (eligibility != null) 'labeled': eligibility.labeled,
      'incidentId': incidentId,
      'patterns': [
        for (final f in findings) '${f['detector']}',
      ],
    });
  }

  Future<void> _fanOut({
    required String projectId,
    required String projectName,
    required String eventId,
    required ProjectAlertSettings settings,
    required ProjectNotificationConfig notify,
    required Map<String, dynamic> payload,
    required String findingUrl,
  }) async {
    final channels = settings.channels.isEmpty
        ? const <String>[]
        : [
            for (final c in settings.channels)
              if (kNotificationChannels.contains(c)) c,
          ];
    for (final channel in channels) {
      await _sendChannel(
        projectId: projectId,
        projectName: projectName,
        eventId: eventId,
        channel: channel,
        notify: notify,
        payload: payload,
        findingUrl: findingUrl,
      );
    }
  }

  Future<void> _sendChannel({
    required String projectId,
    required String projectName,
    required String eventId,
    required String channel,
    required ProjectNotificationConfig notify,
    required Map<String, dynamic> payload,
    required String findingUrl,
  }) async {
    final job = NotificationJob(
      channel: channel,
      category: 'detector',
      dedupKey: 'detector-$eventId',
      title: formatAlertText(payload).split('\n').first,
      body: formatAlertText(payload),
      eventUrl: findingUrl,
      environment: payload['environment']?.toString(),
      urgency: severityRank('${payload['severity']}') >= severityRank('high')
          ? 'emergency'
          : 'normal',
    );
    try {
      final sender = send;
      if (sender != null) {
        await sender(job: job, config: notify, projectName: projectName);
      } else {
        await dispatcher.send(job: job, config: notify, projectName: projectName);
      }
      await alerts.logDelivery(eventId: eventId, channel: channel, status: 'sent');
      await notifications.logDelivery(
        projectId: projectId,
        eventId: eventId,
        issueId: null,
        dedupKey: job.dedupKey,
        category: 'detector',
        channel: channel,
        status: 'sent',
        urgency: job.urgency,
      );
    } catch (e) {
      stderr.writeln('detector alert send failed: $e');
      await alerts.logDelivery(
        eventId: eventId,
        channel: channel,
        status: 'failed',
        errorMessage: '$e',
      );
    }
  }

  String? _environment(Map<String, dynamic> finding) {
    final payload = finding['payload'] is Map
        ? Map<String, dynamic>.from(finding['payload'] as Map)
        : const <String, dynamic>{};
    final scope = payload['scope'] is Map
        ? Map<String, dynamic>.from(payload['scope'] as Map)
        : const <String, dynamic>{};
    final env = '${scope['environment'] ?? payload['environment'] ?? ''}';
    return env.isEmpty ? null : env;
  }
}
