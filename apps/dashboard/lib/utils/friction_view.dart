import 'package:intl/intl.dart';
import 'package:scout_models/scout_models.dart';

import 'date_range.dart';

const frictionKindLabels = {
  'nav_loop': 'Navigation loop',
  'stuck_loading': 'Stuck loading',
  'long_dwell': 'Long wait',
  'slow_request': 'Slow request',
  'silent_failure': 'No response, user gave up',
  'drop_off': 'Left the flow',
  'rate_anomaly': 'Repeated same request',
  'rage_click': 'Rage click',
  'dead_click': 'Dead click',
};

/// Kind chips: only kinds with a count. Zero kinds stay hidden.
List<String> frictionKpiKinds(Map<String, dynamic> byKind) => [
      for (final kind in frictionKindLabels.keys)
        if (((byKind[kind] as num?)?.toInt() ?? 0) > 0) kind,
      for (final kind in byKind.keys)
        if (!frictionKindLabels.containsKey(kind) &&
            ((byKind[kind] as num?)?.toInt() ?? 0) > 0)
          kind,
    ];

String frictionEvidenceLine(Map<String, dynamic> signal) {
  final status = signal['statusCode'];
  final duration = signal['durationMs'];
  final baseline = signal['baselineMs'];
  final reaction = '${signal['reaction'] ?? ''}'.trim();
  final failure = '${signal['failureKind'] ?? ''}'.trim();
  String secs(dynamic ms) {
    final n = ms is num ? ms.toDouble() : double.tryParse('$ms');
    if (n == null) return '';
    return '${(n / 1000).toStringAsFixed(1)} s';
  }

  return [
    if (status != null) 'HTTP $status',
    if (duration != null) secs(duration),
    if (baseline != null) 'typical ${secs(baseline)}',
    if (failure.isNotEmpty) failure.replaceAll('_', ' '),
    if (reaction == 'retry') 'retried',
    if (reaction == 'left_screen') 'left screen',
    if (reaction == 'session_end') 'session ended',
    if (reaction == 'extreme') 'extreme duration',
    if (reaction.isNotEmpty &&
        reaction != 'retry' &&
        reaction != 'left_screen' &&
        reaction != 'session_end' &&
        reaction != 'extreme')
      reaction,
  ].where((s) => s.isNotEmpty).join(' · ');
}

String frictionKindLabel(String? kind) =>
    frictionKindLabels[kind] ??
    (kind == null || kind.isEmpty ? 'Friction' : kind);

/// Prior window of the same length for friction group deltas.
PeriodFilter frictionPreviousPeriod(PeriodFilter period) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  if (period.isHours) {
    final hours = period.hours ?? 24;
    final end = now.subtract(Duration(hours: hours));
    final start = end.subtract(Duration(hours: hours));
    return PeriodFilter.range(
      DateTime(start.year, start.month, start.day),
      DateTime(end.year, end.month, end.day),
    );
  }
  if (period.isPreset) {
    final days = (period.days ?? 7).clamp(1, PeriodFilter.maxCustomDays);
    final end = today.subtract(Duration(days: days));
    final start = end.subtract(Duration(days: days - 1));
    return PeriodFilter.range(start, end);
  }
  final from = period.from!;
  final to = period.to ?? from;
  final span = to.difference(from);
  final prevTo = from.subtract(const Duration(days: 1));
  final prevFrom = prevTo.subtract(span);
  return PeriodFilter.range(prevFrom, prevTo);
}

class FrictionGroup {
  const FrictionGroup({
    required this.screen,
    required this.kind,
    required this.sessionIds,
    this.previousSessionCount = 0,
  });

  final String screen;
  final String kind;
  final List<String> sessionIds;
  final int previousSessionCount;

  int get sessionCount => sessionIds.length;

  int get delta => sessionCount - previousSessionCount;

  String get key => '$screen|$kind';

  FrictionGroup withPrevious(int previous) => FrictionGroup(
        screen: screen,
        kind: kind,
        sessionIds: sessionIds,
        previousSessionCount: previous,
      );
}

String frictionSignalScreen(Map<String, dynamic> signal) =>
    frictionSignalScreenKey(signal);

/// Readable session title. Never the raw UUID.
String frictionSessionTitle({
  Map<String, dynamic>? session,
  Map<String, dynamic>? fallback,
  Map<String, dynamic>? signal,
}) {
  DateTime? parse(dynamic raw) => DateTime.tryParse('$raw')?.toLocal();
  final started = parse(session?['startedAt']) ??
      parse(fallback?['startedAt']) ??
      parse(signal?['at']);
  if (started != null) return DateFormat('MMM d · HH:mm:ss').format(started);
  return 'Session';
}

bool frictionTitleIsRawId(String title, String id) =>
    title == id || frictionLooksLikeUuid(title);

List<String> frictionSessionEvidenceChips(Map<String, dynamic>? signal,
    {dynamic durationMs}) {
  if (signal == null && durationMs == null) return const [];
  String secs(dynamic ms) {
    final n = ms is num ? ms.toDouble() : double.tryParse('$ms');
    if (n == null) return '';
    return '${(n / 1000).toStringAsFixed(1)} s';
  }

  final status = signal?['statusCode'];
  final duration = signal?['durationMs'];
  final reaction = '${signal?['reaction'] ?? ''}'.trim();
  final failure = '${signal?['failureKind'] ?? ''}'.trim();
  return [
    if (status != null) 'HTTP $status',
    if (duration != null) secs(duration),
    if (failure.isNotEmpty) failure.replaceAll('_', ' '),
    if (reaction == 'retry') 'retried',
    if (reaction == 'left_screen') 'left screen',
    if (reaction == 'session_end') 'session ended',
    if (reaction == 'extreme') 'extreme duration',
    if (durationMs != null) 'session ${secs(durationMs)}',
  ].where((s) => s.isNotEmpty).toList();
}

int frictionSessionSeverityRank(Map<String, dynamic>? signal) {
  final status = signal?['statusCode'];
  final code = status is num ? status.toInt() : int.tryParse('$status');
  if (code != null && code >= 500) return 0;
  final reaction = '${signal?['reaction'] ?? ''}';
  if (reaction == 'retry' ||
      reaction == 'left_screen' ||
      reaction == 'session_end') {
    return 1;
  }
  return 2;
}

List<String> sortFrictionSessionIds(
  List<String> ids,
  List<Map<String, dynamic>> sessions,
  FrictionGroup group,
) {
  final byId = {for (final s in sessions) '${s['id']}': s};
  final ranked = [...ids];
  ranked.sort((a, b) {
    final sa = _signalFor(sessions, a, group);
    final sb = _signalFor(sessions, b, group);
    final bySev = frictionSessionSeverityRank(sa)
        .compareTo(frictionSessionSeverityRank(sb));
    if (bySev != 0) return bySev;
    final ta = '${byId[a]?['startedAt'] ?? sa?['at'] ?? ''}';
    final tb = '${byId[b]?['startedAt'] ?? sb?['at'] ?? ''}';
    return tb.compareTo(ta);
  });
  return ranked;
}

List<Map<String, dynamic>> summarizeFrictionGroups(
  List<Map<String, dynamic>> sessions, {
  int totalSessions = 0,
  Map<String, int> previousCounts = const {},
}) =>
    frictionGroupSummaries(sessions,
        totalSessions: totalSessions, previousCounts: previousCounts);

/// Overlay prior-period counts onto server `groups` and re-sort by impact.
List<Map<String, dynamic>> applyFrictionPreviousCounts(
  List<Map<String, dynamic>> groups,
  Map<String, int> previousCounts, {
  int totalSessions = 0,
}) {
  final out = [
    for (final g in groups)
      () {
        final previous = previousCounts['${g['screen']}|${g['kind']}'] ?? 0;
        final count = (g['sessionCount'] as num?)?.toInt() ?? 0;
        return {
          ...g,
          'previousSessionCount': previous,
          'impactScore': frictionImpactScore(
            severity: '${g['severity'] ?? 'info'}',
            sessionCount: count,
            totalSessions: totalSessions,
            previousSessionCount: previous,
          ),
        };
      }(),
  ];
  out.sort((a, b) {
    final byImpact = ((b['impactScore'] as num?) ?? 0)
        .compareTo((a['impactScore'] as num?) ?? 0);
    if (byImpact != 0) return byImpact;
    final byCount = ((b['sessionCount'] as num?)?.toInt() ?? 0)
        .compareTo((a['sessionCount'] as num?)?.toInt() ?? 0);
    if (byCount != 0) return byCount;
    return '${a['screen']}'.compareTo('${b['screen']}');
  });
  return out;
}

bool frictionGroupIsSlowSuccess(Map<String, dynamic> group) {
  if ('${group['kind']}' != 'slow_request') return false;
  final counts = group['statusCounts'];
  if (counts is! Map || counts.isEmpty) return true;
  for (final key in counts.keys) {
    if (key == 'none') return false;
    final code = int.tryParse('$key');
    if (code == null || code < 200 || code >= 400) return false;
  }
  return true;
}

List<Map<String, dynamic>> filterFrictionGroups(
  List<Map<String, dynamic>> groups, {
  Set<String> kinds = const {},
  bool highImpactOnly = true,
}) =>
    [
      for (final g in groups)
        if ((kinds.isEmpty || kinds.contains('${g['kind']}')) &&
            (!highImpactOnly || '${g['severity']}' != 'info'))
          g,
    ];

int hiddenLowImpactGroupCount(List<Map<String, dynamic>> groups,
    {Set<String> kinds = const {}}) {
  final visible =
      filterFrictionGroups(groups, kinds: kinds, highImpactOnly: false);
  final high = filterFrictionGroups(groups, kinds: kinds, highImpactOnly: true);
  return visible.length - high.length;
}

bool frictionGroupIsEndpoint(Map<String, dynamic> group) {
  final screen = '${group['screen'] ?? ''}';
  final kind = '${group['kind'] ?? ''}';
  if (kind == 'nav_loop') return false;
  return screen.startsWith('/');
}

bool frictionLooksLikeUuid(String value) => RegExp(
        r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')
    .hasMatch(value);

/// Groups friction sessions by screen + kind. A session can appear in multiple groups.
List<FrictionGroup> groupFrictionSessions(List<Map<String, dynamic>> sessions) {
  final idsByKey = <String, LinkedSessionSet>{};
  final screenByKey = <String, String>{};
  final kindByKey = <String, String>{};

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
        final screen = frictionSignalScreen(signal);
        final key = '$screen|$kind';
        screenByKey[key] = screen;
        kindByKey[key] = kind;
        (idsByKey[key] ??= LinkedSessionSet()).add(id);
        added = true;
      }
    }
    if (!added) {
      for (final kind in kinds) {
        if (kind.isEmpty) continue;
        const screen = 'Unknown screen';
        final key = '$screen|$kind';
        screenByKey[key] = screen;
        kindByKey[key] = kind;
        (idsByKey[key] ??= LinkedSessionSet()).add(id);
      }
    }
  }

  final groups = [
    for (final e in idsByKey.entries)
      FrictionGroup(
        screen: screenByKey[e.key] ?? 'Unknown screen',
        kind: kindByKey[e.key] ?? 'Friction',
        sessionIds: e.value.toList(),
      ),
  ];
  groups.sort((a, b) {
    final byCount = b.sessionCount.compareTo(a.sessionCount);
    if (byCount != 0) return byCount;
    final byScreen = a.screen.compareTo(b.screen);
    if (byScreen != 0) return byScreen;
    return a.kind.compareTo(b.kind);
  });
  return groups;
}

Map<String, int> frictionGroupCounts(List<Map<String, dynamic>> sessions) {
  final groups = groupFrictionSessions(sessions);
  return {for (final g in groups) g.key: g.sessionCount};
}

List<FrictionGroup> attachFrictionPreviousCounts(
  List<FrictionGroup> groups,
  Map<String, int> previousCounts,
) =>
    [for (final g in groups) g.withPrevious(previousCounts[g.key] ?? 0)];

/// Unique session ids across groups — should match friction session count when every
/// friction session has at least one group membership.
int uniqueFrictionSessionCount(List<FrictionGroup> groups) {
  final ids = <String>{};
  for (final g in groups) {
    ids.addAll(g.sessionIds);
  }
  return ids.length;
}

/// Insertion-ordered unique ids without importing dart:collection in callers.
class LinkedSessionSet {
  final List<String> _ids = [];
  final Set<String> _seen = {};

  void add(String id) {
    if (_seen.add(id)) _ids.add(id);
  }

  List<String> toList() => List.unmodifiable(_ids);
}

/// Markdown dump of the Friction view for offline review. Technical fields only.
String frictionMarkdownDump({
  required String projectName,
  required String periodLabel,
  required Map<String, dynamic> summary,
  String? generatedAt,
}) {
  final sessions = [
    for (final raw in (summary['sessions'] as List? ?? const []))
      if (raw is Map) Map<String, dynamic>.from(raw),
  ];
  final byKind = summary['byKind'] is Map
      ? Map<String, dynamic>.from(summary['byKind'] as Map)
      : <String, dynamic>{};
  final total = (summary['totalSessions'] as num?)?.toInt() ?? 0;
  final flagged =
      (summary['frictionSessions'] as num?)?.toInt() ?? sessions.length;
  final rate = (summary['frictionRate'] as num?)?.toDouble() ??
      (total == 0 ? 0.0 : flagged / total);
  final groups = groupFrictionSessions(sessions);
  final buf = StringBuffer()
    ..writeln('# User friction dump')
    ..writeln()
    ..writeln('- Project: $projectName')
    ..writeln('- Period: $periodLabel')
    ..writeln(
        '- Generated: ${generatedAt ?? DateTime.now().toUtc().toIso8601String()}')
    ..writeln('- Total sessions: $total')
    ..writeln('- Friction sessions: $flagged')
    ..writeln('- Friction rate: ${_pct(rate)}')
    ..writeln()
    ..writeln(
        'Privacy: session ids, routes, status, duration, counts, and reactions only. No user ids, bodies, query strings, or headers.')
    ..writeln()
    ..writeln('## By kind')
    ..writeln()
    ..writeln('| Kind | Sessions |')
    ..writeln('|---|---:|');
  final kinds = {
    ...frictionKindLabels.keys,
    ...byKind.keys.map((k) => k.toString())
  };
  var wroteKind = false;
  for (final kind in kinds) {
    final n = (byKind[kind] as num?)?.toInt() ?? 0;
    if (n == 0) continue;
    wroteKind = true;
    buf.writeln('| ${frictionKindLabel(kind)} (`$kind`) | $n |');
  }
  if (!wroteKind) buf.writeln('| — | 0 |');
  buf
    ..writeln()
    ..writeln('## Groups')
    ..writeln();
  if (groups.isEmpty) {
    buf.writeln('No friction groups in this period.');
  }
  final summaries = {
    for (final g in frictionGroupSummaries(sessions, totalSessions: total))
      '${g['screen']}|${g['kind']}': g,
  };
  for (final group in groups) {
    final summary = summaries[group.key];
    buf
      ..writeln(
          '### ${group.screen} · ${frictionKindLabel(group.kind)} (${group.sessionCount} sessions)')
      ..writeln();
    if (summary != null) {
      buf
        ..writeln('- Severity: ${summary['severity']}')
        ..writeln('- ${summary['diagnosis']}')
        ..writeln();
    }
    for (final id in group.sessionIds) {
      final signal = _signalFor(sessions, id, group);
      final evidence = signal == null ? '' : frictionEvidenceLine(signal);
      buf.writeln('- `$id`${evidence.isEmpty ? '' : ': $evidence'}');
      if (signal != null) {
        for (final key in [
          'method',
          'failureKind',
          'count',
          'windowMs',
          'at',
          'traceId',
          'target'
        ]) {
          final v = signal[key];
          if (v == null || '$v'.trim().isEmpty) continue;
          buf.writeln('  - $key: $v');
        }
      }
    }
    buf.writeln();
  }
  buf
    ..writeln('## Sessions')
    ..writeln();
  for (final session in sessions) {
    final id = '${session['id'] ?? ''}';
    if (id.isEmpty) continue;
    buf.writeln('### `$id`');
    buf.writeln();
    buf.writeln('Kinds: ${(session['kinds'] as List? ?? const []).join(', ')}');
    buf.writeln();
    for (final raw in (session['signals'] as List? ?? const [])) {
      if (raw is! Map) continue;
      final signal = Map<String, dynamic>.from(raw);
      final evidence = frictionEvidenceLine(signal);
      buf.writeln(
        '- ${frictionKindLabel(signal['kind']?.toString())} · ${frictionSignalScreen(signal)}'
        '${evidence.isEmpty ? '' : ' · $evidence'}',
      );
    }
    buf.writeln();
  }
  return buf.toString();
}

String _pct(double rate) {
  final pct = rate * 100;
  if ((pct - pct.round()).abs() < 0.05) return '${pct.round()}%';
  return '${pct.toStringAsFixed(1)}%';
}

Map<String, dynamic>? _signalFor(
    List<Map<String, dynamic>> sessions, String id, FrictionGroup group) {
  for (final session in sessions) {
    if ('${session['id']}' != id) continue;
    for (final raw in (session['signals'] as List? ?? const [])) {
      if (raw is! Map) continue;
      final signal = Map<String, dynamic>.from(raw);
      if ('${signal['kind']}' == group.kind &&
          frictionSignalScreen(signal) == group.screen) {
        return signal;
      }
    }
  }
  return null;
}
