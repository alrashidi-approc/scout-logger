import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// Default Issues view is Signal (hide noise). Explicit `noise=all` shows everything.
bool issuesHideNoiseFromQuery(Map<String, String> query) => query['noise'] != 'all';

String issueLevel(Map<String, dynamic> issue) {
  final type = issue['type'] as String? ?? 'error';
  // Crash issues are fatals — never paint them as calm ERROR from payload.level.
  if (type == 'crash') return 'fatal';

  if (type == 'network') {
    // Prefer fault / outcome over a calm payload level (EPA: INFO + HIGH transport).
    final faultKind = () {
      final direct = issue['faultKind']?.toString().toLowerCase();
      if (direct != null && direct.isNotEmpty) return direct;
      final fault = issue['fault'];
      if (fault is Map) return fault['kind']?.toString().toLowerCase();
      return null;
    }();
    final code = int.tryParse('${issue['statusCode'] ?? ''}');
    final title = (issue['title'] as String? ?? '').toLowerCase();
    final severity = (issue['severity'] as String?)?.toLowerCase();
    final transport = faultKind == 'transport' ||
        title.contains('transport') ||
        title.contains('no response');
    if (transport || faultKind == 'server_error' || faultKind == 'endpoint_missing') {
      return 'error';
    }
    if (code != null) {
      if (code >= 400) return 'error';
      if (code >= 200 && code < 300) return 'success';
    }
    if (title.contains('succeeded') || title.contains(' ok')) return 'success';
    if (title.contains('slow')) return 'warning';
    if (title.contains('failed') || title.contains('http')) return 'error';
    if (severity == 'high' || severity == 'medium') return 'error';
  }

  final level = (issue['level'] as String?)?.toLowerCase();
  if (level == 'error' || level == 'warning' || level == 'success' || level == 'info') return level!;

  return type == 'error' ? 'error' : 'info';
}

bool issueErrorFocus(Map<String, dynamic> issue) =>
    issueLevel(issue) == 'error' || issueLevel(issue) == 'fatal' || issue['type'] == 'crash';

bool issueWarningFocus(Map<String, dynamic> issue) => issueLevel(issue) == 'warning';

Color priorityColor(int priority) => priority >= 6
    ? AppTheme.error
    : priority >= 3
        ? AppTheme.warning
        : AppTheme.muted;

/// Top [max] suspect labels, e.g. `ios · 92%`, `v1.4.0 · 80%`.
List<String> suspectLabels(Map<String, dynamic> issue, {int max = 2}) => [
      for (final s in ((issue['suspects'] as List?) ?? const []).whereType<Map>().take(max))
        '${s['dimension'] == 'app_version' ? 'v' : ''}${s['value']} · ${(((s['share'] as num?) ?? 0) * 100).round()}%',
    ];

DateTime? _issueTime(Map<String, dynamic> issue, String key) => DateTime.tryParse(issue[key] as String? ?? '');

/// Triage inbox buckets; each issue lands in the first that matches (spike → new → regression → waiting),
/// keeping the incoming (priority) order.
({
  List<Map<String, dynamic>> spikes,
  List<Map<String, dynamic>> fresh,
  List<Map<String, dynamic>> regressions,
  List<Map<String, dynamic>> waiting,
}) triageSections(List<Map<String, dynamic>> issues, {required DateTime since}) {
  final spikes = <Map<String, dynamic>>[];
  final fresh = <Map<String, dynamic>>[];
  final regressions = <Map<String, dynamic>>[];
  final waiting = <Map<String, dynamic>>[];
  for (final i in issues) {
    final bucket = i['spike'] == true
        ? spikes
        : !(_issueTime(i, 'firstSeenAt')?.isBefore(since) ?? true)
            ? fresh
            : !(_issueTime(i, 'regressedAt')?.isBefore(since) ?? true)
                ? regressions
                : waiting;
    bucket.add(i);
  }
  return (spikes: spikes, fresh: fresh, regressions: regressions, waiting: waiting);
}

int issueImpactScore(Map<String, dynamic> issue) {
  final users = (issue['affectedUsers'] as num?)?.toInt() ?? 0;
  final events = (issue['eventCount'] as num?)?.toInt() ?? 0;
  final priority = (issue['priority'] as num?)?.toInt() ?? 0;
  final sev = switch ((issue['severity'] as String?)?.toLowerCase()) {
    'high' => 3,
    'medium' => 2,
    'low' => 1,
    _ => 0,
  };
  return users * 10 + events + priority * 5 + sev * 20;
}

void sortIssuesByImpact(List<Map<String, dynamic>> issues) {
  issues.sort((a, b) => issueImpactScore(b).compareTo(issueImpactScore(a)));
}

/// Plain-language tag for Needs attention rows.
String issueTypeTag(Map<String, dynamic> issue) {
  final type = (issue['type'] as String?)?.toLowerCase() ?? '';
  if (type == 'crash') return 'Crash';
  if (type == 'network') {
    final title = (issue['title'] as String? ?? '').toLowerCase();
    if (title.contains('slow')) return 'Slow';
    return 'Network';
  }
  return 'Error';
}

String issueSeverityLabel(Map<String, dynamic> issue) {
  final s = (issue['severity'] as String?)?.toLowerCase();
  if (s == 'high' || s == 'medium' || s == 'low') {
    return '${s![0].toUpperCase()}${s.substring(1)}';
  }
  final p = (issue['priority'] as num?)?.toInt() ?? 0;
  if (p >= 6) return 'High';
  if (p >= 3) return 'Medium';
  return 'Low';
}

/// Needs attention groups (same triage membership, plain labels). Empty groups omitted by caller.
({
  List<Map<String, dynamic>> newSinceRelease,
  List<Map<String, dynamic>> gettingWorse,
  List<Map<String, dynamic>> alsoOpen,
}) needsAttentionGroups(List<Map<String, dynamic>> issues, {required DateTime since}) {
  final s = triageSections(issues, since: since);
  final newSinceRelease = [...s.fresh]..sort((a, b) => issueImpactScore(b).compareTo(issueImpactScore(a)));
  final gettingWorse = [...s.spikes, ...s.regressions]
    ..sort((a, b) => issueImpactScore(b).compareTo(issueImpactScore(a)));
  final alsoOpen = [...s.waiting]..sort((a, b) => issueImpactScore(b).compareTo(issueImpactScore(a)));
  return (newSinceRelease: newSinceRelease, gettingWorse: gettingWorse, alsoOpen: alsoOpen);
}

String attentionReasonFor(Map<String, dynamic> issue, {required DateTime since}) {
  if (issue['spike'] == true) return 'Spiking vs its baseline';
  if (!(_issueTime(issue, 'regressedAt')?.isBefore(since) ?? true)) return 'Came back after resolve';
  if (!(_issueTime(issue, 'firstSeenAt')?.isBefore(since) ?? true)) {
    final rel = issue['firstRelease']?.toString();
    return rel != null && rel.isNotEmpty ? 'New since release $rel' : 'First seen in this period';
  }
  return 'Still open';
}

/// First seen, regressed or spiking after [lastVisit].
bool issueSinceVisit(Map<String, dynamic> issue, DateTime? lastVisit) =>
    lastVisit != null &&
    ['firstSeenAt', 'regressedAt', 'spikeAt'].any((k) => _issueTime(issue, k)?.isAfter(lastVisit) ?? false);

Color chartTypeColor(String type) => switch (type.toLowerCase()) {
      'error' || 'crash' => AppTheme.error,
      'network' => AppTheme.warning,
      'session' => AppTheme.info,
      'log' || 'span' => AppTheme.accentPurple,
      _ => AppTheme.primary,
    };
