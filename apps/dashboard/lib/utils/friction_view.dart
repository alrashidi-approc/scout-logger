import 'date_range.dart';

const frictionKindLabels = {
  'nav_loop': 'Navigation loop',
  'long_dwell': 'Long wait',
  'slow_request': 'Slow request',
  'silent_failure': 'Action did nothing',
  'drop_off': 'Left the flow',
  'rate_anomaly': 'High request rate',
  'rage_click': 'Rage click',
  'dead_click': 'Dead click',
};

String frictionKindLabel(String? kind) =>
    frictionKindLabels[kind] ?? (kind == null || kind.isEmpty ? 'Friction' : kind);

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

String frictionSignalScreen(Map<String, dynamic> signal) {
  final route = '${signal['route'] ?? ''}'.trim();
  if (route.isNotEmpty) return route;
  final target = '${signal['target'] ?? ''}'.trim();
  if (target.isNotEmpty) return target;
  return 'Unknown screen';
}

/// Groups friction sessions by screen + kind. A session can appear in multiple groups.
List<FrictionGroup> groupFrictionSessions(List<Map<String, dynamic>> sessions) {
  final idsByKey = <String, LinkedSessionSet>{};
  final screenByKey = <String, String>{};
  final kindByKey = <String, String>{};

  for (final session in sessions) {
    final id = '${session['id'] ?? ''}'.trim();
    if (id.isEmpty) continue;
    final signals = session['signals'];
    final kinds = [for (final k in (session['kinds'] as List? ?? const [])) '$k'];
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
