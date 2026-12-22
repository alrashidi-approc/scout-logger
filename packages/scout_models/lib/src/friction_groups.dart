/// Group summaries for the User Friction page and markdown export.
///
/// Impact score = severityWeight × sessionCount × (1 + sessionCount / totalSessions)
/// × (grew vs prior period ? 1.5 : 1). Sort by impact, then session count.
library;

const frictionSeverityWeight = {'critical': 3, 'warning': 2, 'info': 1};

/// Kinds whose group diagnosis may mention HTTP status or "no response".
const _httpStatusKinds = {
  'slow_request',
  'silent_failure',
  'stuck_loading',
  'drop_off',
};

String frictionSignalScreenKey(Map<String, dynamic> signal) {
  final route = '${signal['route'] ?? ''}'.trim();
  if (route.isNotEmpty) return route;
  final target = '${signal['target'] ?? ''}'.trim();
  if (target.isNotEmpty) return target;
  return 'Unknown screen';
}

String frictionGroupSeverity({
  required String kind,
  required List<Map<String, dynamic>> signals,
}) {
  final statuses = [for (final s in signals) _int(s['statusCode'])];
  final failures = [
    for (final s in signals) '${s['failureKind'] ?? ''}'.trim()
  ];
  final reactions = [for (final s in signals) '${s['reaction'] ?? ''}'.trim()];
  final has5xx = statuses.any((c) => c != null && c >= 500);
  final noResponseOrTimeout = signals.any((s) {
    final status = _int(s['statusCode']);
    final failure = '${s['failureKind'] ?? ''}'.toLowerCase();
    return status == null && (s['durationMs'] != null || failure.isNotEmpty) ||
        failure.contains('timeout') ||
        failure == 'unknown' && status == null;
  });
  final retryOrExit = reactions
      .any((r) => r == 'retry' || r == 'left_screen' || r == 'session_end');
  final slowSuccess = signals.any((s) {
    final status = _int(s['statusCode']);
    return status != null && status >= 200 && status < 400;
  });

  if (kind == 'drop_off') return 'critical';
  if (has5xx) return 'critical';
  if ((kind == 'silent_failure' ||
          kind == 'stuck_loading' ||
          kind == 'rate_anomaly') &&
      (noResponseOrTimeout ||
          failures.any((f) => f.isNotEmpty && f != 'unknown')) &&
      (retryOrExit || kind == 'rate_anomaly' || kind == 'drop_off')) {
    return 'critical';
  }
  if (kind == 'silent_failure' && retryOrExit) return 'critical';
  if (kind == 'nav_loop' || kind == 'long_dwell') return 'info';
  if (kind == 'rate_anomaly') {
    return has5xx || noResponseOrTimeout ? 'critical' : 'info';
  }
  if (kind == 'slow_request' && slowSuccess && retryOrExit) return 'warning';
  if (kind == 'stuck_loading') return 'warning';
  if (kind == 'slow_request') return retryOrExit ? 'warning' : 'info';
  return 'warning';
}

double frictionImpactScore({
  required String severity,
  required int sessionCount,
  required int totalSessions,
  required int previousSessionCount,
}) {
  final weight = frictionSeverityWeight[severity] ?? 1;
  final share = totalSessions <= 0 ? 0.0 : sessionCount / totalSessions;
  final grew = sessionCount > previousSessionCount ? 1.5 : 1.0;
  return weight * sessionCount * (1 + share) * grew;
}

String frictionGroupDiagnosis(Map<String, dynamic> group) {
  final kind = '${group['kind'] ?? ''}';
  if (kind == 'nav_loop' || kind == 'rate_anomaly') {
    final count = _int(group['medianCount']);
    final window = _int(group['medianWindowMs']);
    final noun = kind == 'nav_loop' ? 'visits' : 'calls';
    if (count != null && window != null) {
      return 'Median $count $noun in ${_secs(window)}';
    }
    if (count != null) return 'Median $count $noun';
    final n = _int(group['sessionCount']) ?? 0;
    return n == 1 ? '1 session' : '$n sessions';
  }
  final statusCounts = _countMap(group['statusCounts']);
  final reactionCounts = _countMap(group['reactionCounts']);
  final median = _int(group['medianDurationMs']);
  final parts = <String>[];
  if (median != null) parts.add('Median ${_secs(median)}');
  if (_httpStatusKinds.contains(kind)) {
    final statusBits = <String>[
      for (final e in statusCounts.entries)
        if (e.key == 'none')
          '${e.value}× no response'
        else
          '${e.value}× HTTP ${e.key}',
    ];
    if (statusBits.isNotEmpty) parts.add(statusBits.join(', '));
  }
  final left = reactionCounts['left_screen'] ?? 0;
  final retry = reactionCounts['retry'] ?? 0;
  final ended = reactionCounts['session_end'] ?? 0;
  if (left > 0) parts.add('$left left screen');
  if (retry > 0) parts.add('$retry retried');
  if (ended > 0) parts.add('$ended session ended');
  if (parts.isEmpty) {
    final n = _int(group['sessionCount']) ?? 0;
    return n == 1 ? '1 session' : '$n sessions';
  }
  return parts.join(' · ');
}

List<String> frictionGroupEvidenceChips(Map<String, dynamic> group) {
  final chips = <String>[];
  if (_httpStatusKinds.contains('${group['kind'] ?? ''}')) {
    final statusCounts = _countMap(group['statusCounts']);
    for (final e in statusCounts.entries) {
      chips.add(e.key == 'none'
          ? 'no response ×${e.value}'
          : 'HTTP ${e.key} ×${e.value}');
    }
  }
  final reactionCounts = _countMap(group['reactionCounts']);
  final left = reactionCounts['left_screen'] ?? 0;
  final retry = reactionCounts['retry'] ?? 0;
  if (left > 0) chips.add('$left left screen');
  if (retry > 0) chips.add('$retry retried');
  return chips;
}

/// Build additive `groups` from friction `sessions[]`.
List<Map<String, dynamic>> frictionGroupSummaries(
  List<Map<String, dynamic>> sessions, {
  int totalSessions = 0,
  Map<String, int> previousCounts = const {},
}) {
  final byKey = <String, _Acc>{};
  for (final session in sessions) {
    final id = '${session['id'] ?? ''}'.trim();
    if (id.isEmpty) continue;
    final signals = session['signals'];
    final kinds = [
      for (final k in (session['kinds'] as List? ?? const [])) '$k'
    ];
    var added = false;
    if (signals is List) {
      for (final raw in signals) {
        if (raw is! Map) continue;
        final signal = Map<String, dynamic>.from(raw);
        final kind = '${signal['kind'] ?? ''}'.trim();
        if (kind.isEmpty) continue;
        final screen = frictionSignalScreenKey(signal);
        final key = '$screen|$kind';
        (byKey[key] ??= _Acc(screen: screen, kind: kind))
            .add(id, signal, session);
        added = true;
      }
    }
    if (!added) {
      for (final kind in kinds) {
        if (kind.isEmpty) continue;
        const screen = 'Unknown screen';
        (byKey['$screen|$kind'] ??= _Acc(screen: screen, kind: kind))
            .add(id, const {}, session);
      }
    }
  }

  final groups = [
    for (final acc in byKey.values)
      acc.toJson(
        totalSessions: totalSessions,
        previousSessionCount: previousCounts['${acc.screen}|${acc.kind}'] ?? 0,
      ),
  ];
  groups.sort((a, b) {
    final byImpact = ((b['impactScore'] as num?) ?? 0)
        .compareTo((a['impactScore'] as num?) ?? 0);
    if (byImpact != 0) return byImpact;
    final byCount = ((_int(b['sessionCount']) ?? 0))
        .compareTo(_int(a['sessionCount']) ?? 0);
    if (byCount != 0) return byCount;
    return '${a['screen']}'.compareTo('${b['screen']}');
  });
  return groups;
}

class _Acc {
  _Acc({required this.screen, required this.kind});

  final String screen;
  final String kind;
  final ids = <String>[];
  final seen = <String>{};
  final signals = <Map<String, dynamic>>[];
  final durations = <int>[];
  final counts = <int>[];
  final windows = <int>[];
  final statusCounts = <String, int>{};
  final reactionCounts = <String, int>{};
  final failureKindCounts = <String, int>{};
  final screens = <String, int>{};
  String? firstSeen;
  String? lastSeen;

  void add(
      String id, Map<String, dynamic> signal, Map<String, dynamic> session) {
    if (seen.add(id)) ids.add(id);
    if (signal.isNotEmpty) signals.add(signal);
    final duration = _int(signal['durationMs']);
    if (duration != null) durations.add(duration);
    final count = _int(signal['count']);
    if (count != null) counts.add(count);
    final window = _int(signal['windowMs']);
    if (window != null) windows.add(window);
    if (_httpStatusKinds.contains(kind)) {
      final status = _int(signal['statusCode']);
      final statusKey =
          status == null ? (signal.isEmpty ? null : 'none') : '$status';
      if (statusKey != null) {
        statusCounts[statusKey] = (statusCounts[statusKey] ?? 0) + 1;
      }
    }
    final reaction = '${signal['reaction'] ?? ''}'.trim();
    if (reaction.isNotEmpty) {
      reactionCounts[reaction] = (reactionCounts[reaction] ?? 0) + 1;
    }
    final failure = '${signal['failureKind'] ?? ''}'.trim();
    if (failure.isNotEmpty) {
      failureKindCounts[failure] = (failureKindCounts[failure] ?? 0) + 1;
    }
    final top = '${signal['target'] ?? ''}'.trim();
    if (top.isNotEmpty && top != screen) screens[top] = (screens[top] ?? 0) + 1;
    final at = '${signal['at'] ?? session['startedAt'] ?? ''}'.trim();
    if (at.isNotEmpty) {
      if (firstSeen == null || at.compareTo(firstSeen!) < 0) firstSeen = at;
      if (lastSeen == null || at.compareTo(lastSeen!) > 0) lastSeen = at;
    }
  }

  Map<String, dynamic> toJson(
      {required int totalSessions, required int previousSessionCount}) {
    durations.sort();
    counts.sort();
    windows.sort();
    final severity = frictionGroupSeverity(kind: kind, signals: signals);
    final json = <String, dynamic>{
      'screen': screen,
      'kind': kind,
      'sessionCount': ids.length,
      'previousSessionCount': previousSessionCount,
      'severity': severity,
      'impactScore': frictionImpactScore(
        severity: severity,
        sessionCount: ids.length,
        totalSessions: totalSessions,
        previousSessionCount: previousSessionCount,
      ),
      if (durations.isNotEmpty)
        'medianDurationMs': durations[durations.length ~/ 2],
      if (durations.isNotEmpty) 'maxDurationMs': durations.last,
      if (counts.isNotEmpty) 'medianCount': counts[counts.length ~/ 2],
      if (windows.isNotEmpty) 'medianWindowMs': windows[windows.length ~/ 2],
      'statusCounts': statusCounts,
      'reactionCounts': reactionCounts,
      'failureKindCounts': failureKindCounts,
      if (screens.isNotEmpty)
        'topScreens': [
          for (final e in (screens.entries.toList()
                ..sort((a, b) => b.value.compareTo(a.value)))
              .take(5))
            e.key,
        ],
      if (firstSeen != null) 'firstSeen': firstSeen,
      if (lastSeen != null) 'lastSeen': lastSeen,
      'sessionIds': ids,
    };
    json['diagnosis'] = frictionGroupDiagnosis(json);
    return json;
  }
}

Map<String, int> _countMap(dynamic raw) {
  if (raw is! Map) return {};
  return {
    for (final e in raw.entries)
      e.key.toString(): (e.value as num?)?.toInt() ?? 0,
  };
}

String _secs(int ms) => '${(ms / 1000).toStringAsFixed(ms >= 10000 ? 0 : 1)} s';

int? _int(dynamic v) => v is num ? v.toInt() : int.tryParse('$v');
