import 'package:scout_models/scout_models.dart';

import '../notifications/notification_categories.dart';

const fastPathPatterns = {
  'endpoint_broken',
  'error_rate_spike',
  'traffic_drop',
  'uptime',
};

const _severityRank = {
  'low': 1,
  'medium': 2,
  'high': 3,
  'critical': 4,
};

int severityRank(String? severity) => _severityRank[severity] ?? 0;

class AlertDecision {
  const AlertDecision({
    required this.decision,
    this.reason,
    this.kind = 'opened',
  });

  /// preview | sent | suppressed
  final String decision;
  final String? reason;
  final String kind;

  bool get send => decision == 'sent';
}

AlertDecision decideAlert({
  required ProjectAlertSettings settings,
  required bool eligible,
  required String patternId,
  required String severity,
  required bool expectedBySettings,
  required bool confirmed,
  required bool inQuietHours,
  required bool rateLimited,
  required bool cooldownActive,
  required bool escalated,
  String? environment,
  bool resolve = false,
  bool previouslySent = false,
}) {
  if (settings.off) {
    return const AlertDecision(decision: 'suppressed', reason: 'mode_off');
  }
  if (resolve) {
    if (!previouslySent) {
      return const AlertDecision(
          decision: 'suppressed', reason: 'cooldown', kind: 'resolved');
    }
    if (!settings.live) {
      return const AlertDecision(decision: 'preview', kind: 'resolved');
    }
    return const AlertDecision(decision: 'sent', kind: 'resolved');
  }
  if (environment != null &&
      environment.isNotEmpty &&
      !isReleaseNotificationEnvironment(environment)) {
    return const AlertDecision(decision: 'preview', reason: 'not_eligible');
  }
  if (expectedBySettings) {
    return const AlertDecision(
        decision: 'suppressed', reason: 'expected_by_settings');
  }
  final override = settings.overrideFor(patternId);
  if (override == 'mute') {
    return const AlertDecision(decision: 'suppressed', reason: 'muted');
  }
  if (override == 'force_shadow') {
    return const AlertDecision(decision: 'suppressed', reason: 'force_shadow');
  }
  if (!eligible) {
    return const AlertDecision(decision: 'preview', reason: 'not_eligible');
  }
  if (!confirmed) {
    return const AlertDecision(decision: 'suppressed', reason: 'not_confirmed');
  }
  if (cooldownActive && !escalated) {
    return const AlertDecision(decision: 'suppressed', reason: 'cooldown');
  }
  final held = inQuietHours && severityRank(severity) < severityRank('high');
  if (held) {
    return const AlertDecision(decision: 'suppressed', reason: 'quiet_hours');
  }
  if (rateLimited) {
    return const AlertDecision(decision: 'suppressed', reason: 'rate_limit');
  }
  if (!settings.live) {
    return AlertDecision(
        decision: 'preview', kind: escalated ? 'escalated' : 'opened');
  }
  return AlertDecision(
      decision: 'sent', kind: escalated ? 'escalated' : 'opened');
}

bool inQuietHours(QuietHours quiet, DateTime utcNow) {
  if (!quiet.enabled) return false;
  final local = utcNow.toUtc().add(Duration(hours: _tzOffsetHours(quiet.tz)));
  final hour = local.hour;
  final start = quiet.start!;
  final end = quiet.end!;
  if (start < end) return hour >= start && hour < end;
  return hour >= start || hour < end;
}

int _tzOffsetHours(String tz) => switch (tz) {
      'Asia/Kuwait' || 'Asia/Riyadh' || 'Asia/Qatar' || 'Asia/Bahrain' => 3,
      'Asia/Dubai' || 'Asia/Muscat' => 4,
      'UTC' || 'Etc/UTC' => 0,
      _ => 3,
    };

Duration parseCooldown(Object? raw, {Duration fallback = const Duration(hours: 6)}) {
  final s = raw?.toString() ?? '';
  if (s.endsWith('h')) {
    return Duration(hours: int.tryParse(s.substring(0, s.length - 1)) ?? fallback.inHours);
  }
  if (s.endsWith('m')) {
    return Duration(minutes: int.tryParse(s.substring(0, s.length - 1)) ?? fallback.inMinutes);
  }
  if (s.endsWith('d')) {
    return Duration(days: int.tryParse(s.substring(0, s.length - 1)) ?? 1);
  }
  return fallback;
}

String incidentFingerprint(Map<String, dynamic> finding) {
  final payload = finding['payload'] is Map
      ? Map<String, dynamic>.from(finding['payload'] as Map)
      : const <String, dynamic>{};
  final scope = payload['scope'] is Map
      ? Map<String, dynamic>.from(payload['scope'] as Map)
      : const <String, dynamic>{};
  final window = payload['signal'] is Map
      ? '${(payload['signal'] as Map)['window'] ?? ''}'
      : '';
  final method = '${scope['method'] ?? scope['network.method'] ?? ''}';
  final route = '${scope['route'] ?? scope['network.route'] ?? ''}';
  if (route.isNotEmpty) {
    return 'route|$method|$route|$window';
  }
  final screen = '${scope['screen'] ?? ''}';
  if (screen.isNotEmpty) return 'screen|$screen|$window';
  final country = '${scope['country'] ?? ''}';
  if (country.isNotEmpty) return 'country|$country|$window';
  final issue = '${scope['issue'] ?? ''}';
  if (issue.isNotEmpty) return 'issue|$issue|$window';
  final pattern = '${finding['detector'] ?? payload['patternId'] ?? ''}';
  return 'pattern|$pattern|${finding['fingerprint'] ?? finding['id']}';
}

double impactOf(Map<String, dynamic> finding) {
  final payload = finding['payload'] is Map
      ? Map<String, dynamic>.from(finding['payload'] as Map)
      : const <String, dynamic>{};
  final impact = payload['impact'] is Map
      ? Map<String, dynamic>.from(payload['impact'] as Map)
      : const <String, dynamic>{};
  final signal = payload['signal'] is Map
      ? Map<String, dynamic>.from(payload['signal'] as Map)
      : const <String, dynamic>{};
  final n = impact['sessions'] ?? signal['after'] ?? signal['observed'] ?? 0;
  return n is num ? n.toDouble() : double.tryParse('$n') ?? 0;
}
