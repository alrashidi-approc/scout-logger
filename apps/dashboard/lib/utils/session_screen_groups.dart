import 'event_view.dart';

/// One screen in the session spine, with activity that happened while on it.
class SessionScreenGroup {
  const SessionScreenGroup({
    required this.route,
    required this.items,
    this.screen,
    this.startedAt,
    this.endedAt,
  });

  final String route;
  final Map<String, dynamic>? screen;
  final DateTime? startedAt;
  final DateTime? endedAt;

  /// Session events and/or activity breadcrumbs, chronological.
  final List<Map<String, dynamic>> items;

  String get label {
    final name = str(screen?['screenName']) ?? str(screen?['label']) ?? str(screen?['name']);
    if (name != null && name.isNotEmpty && name != route) return name;
    return route;
  }
}

bool looksLikeAppScreenRoute(String? route) {
  if (route == null || route.isEmpty || route == '—') return false;
  if (route.startsWith('/')) return true;
  // API / host paths are not screens.
  if (route.contains('://') || route.contains('.')) return false;
  return false;
}

DateTime? parseTimelineAt(Map<String, dynamic> m) {
  for (final key in ['occurredAt', 'timestamp', 'at', 'time']) {
    final raw = str(m[key]);
    if (raw == null) continue;
    final dt = DateTime.tryParse(raw);
    if (dt != null) return dt.toUtc();
  }
  return null;
}

/// Group session activity under the screen trail.
///
/// [screens] = `screenTrail` (preferred spine).
/// [activity] = payload breadcrumbs (network / lifecycle / errors with app `route`).
/// [events] = `sessionEvents` (may use API path as `route` — placed by time when screens exist).
List<SessionScreenGroup> groupSessionByScreens({
  List<Map<String, dynamic>> screens = const [],
  List<Map<String, dynamic>> activity = const [],
  List<Map<String, dynamic>> events = const [],
}) {
  if (screens.isEmpty && activity.isEmpty && events.isEmpty) return const [];

  if (screens.isNotEmpty) {
    final meta = <({String route, Map<String, dynamic> screen, DateTime? start, DateTime? end})>[];
    for (var i = 0; i < screens.length; i++) {
      final s = screens[i];
      final route = str(s['route']) ?? str(s['screenName']) ?? 'screen';
      meta.add((
        route: route,
        screen: s,
        start: parseTimelineAt(s),
        end: i + 1 < screens.length ? parseTimelineAt(screens[i + 1]) : null,
      ));
    }

    final buckets = [for (final _ in meta) <Map<String, dynamic>>[]];

    void place(Map<String, dynamic> item, {String? screenHint}) {
      if (screenHint != null && looksLikeAppScreenRoute(screenHint)) {
        for (var i = 0; i < meta.length; i++) {
          if (meta[i].route == screenHint) {
            buckets[i].add(item);
            return;
          }
        }
      }

      final at = parseTimelineAt(item);
      if (at == null) {
        buckets.last.add(item);
        return;
      }

      final firstStart = meta.first.start;
      if (firstStart != null && at.isBefore(firstStart)) {
        buckets.first.add(item);
        return;
      }

      for (var i = 0; i < meta.length; i++) {
        final start = meta[i].start;
        final end = meta[i].end;
        if (start != null && at.isBefore(start)) continue;
        if (end != null && !at.isBefore(end)) continue;
        buckets[i].add(item);
        return;
      }
      buckets.last.add(item);
    }

    // Prefer tappable session events for network; keep lifecycle/error crumbs.
    final hasEvents = events.isNotEmpty;
    for (final a in activity) {
      final type = str(a['type']);
      if (hasEvents && type == 'network') continue;
      place(a, screenHint: str(a['route']));
    }
    for (final e in events) {
      final r = str(e['route']);
      place(e, screenHint: looksLikeAppScreenRoute(r) ? r : null);
    }

    return [
      for (var i = 0; i < meta.length; i++)
        SessionScreenGroup(
          route: meta[i].route,
          screen: meta[i].screen,
          startedAt: meta[i].start,
          endedAt: meta[i].end,
          items: buckets[i]..sort(_byTime),
        ),
    ];
  }

  // No screenTrail — do not treat API paths as screens.
  final items = <Map<String, dynamic>>[
    ...activity,
    ...events,
  ]..sort(_byTime);

  if (items.isEmpty) return const [];

  final byScreen = <String, List<Map<String, dynamic>>>{};
  final order = <String>[];
  for (final item in items) {
    final r = str(item['route']);
    final key = looksLikeAppScreenRoute(r) ? r! : '(session)';
    if (!byScreen.containsKey(key)) order.add(key);
    byScreen.putIfAbsent(key, () => []).add(item);
  }

  return [
    for (final k in order) SessionScreenGroup(route: k, items: byScreen[k]!),
  ];
}

int _byTime(Map<String, dynamic> a, Map<String, dynamic> b) {
  final ta = parseTimelineAt(a);
  final tb = parseTimelineAt(b);
  if (ta == null && tb == null) return 0;
  if (ta == null) return 1;
  if (tb == null) return -1;
  return ta.compareTo(tb);
}
