import 'package:scout_models/scout_models.dart';

import '../patterns/journey_event.dart';

enum SessionOutcome { bad, good, neutral }

SessionOutcome classifySession({
  required List<JourneyEvent> events,
  required JourneyContext ctx,
  required List<String> terminalScreens,
  List<LearnedFlow> flows = const [],
}) {
  if (events.isEmpty) return SessionOutcome.neutral;
  final ordered = [...events]..sort((a, b) => a.at.compareTo(b.at));
  if (ordered.any((e) => e.type == 'crash')) return SessionOutcome.bad;

  final ends = ordered.where((e) => e.type == 'session_end').toList();
  final end = ends.isEmpty ? null : ends.last;
  final problems = [
    for (final e in ordered)
      if (e.type != 'session_end' && ctx.isProblemSignal(e)) e,
  ];

  if (end != null) {
    final windowStart = end.at.subtract(const Duration(seconds: 60));
    final recent = problems.where((e) => !e.at.isBefore(windowStart) && !e.at.isAfter(end.at)).toList();
    if (recent.isNotEmpty) return SessionOutcome.bad;

    final lastScreen = end.screen ?? ordered.last.screen;
    if (problems.isNotEmpty && lastScreen != null) {
      if (ctx.criticalScreens.isNotEmpty) {
        if (ctx.criticalScreens.contains(lastScreen)) return SessionOutcome.bad;
      } else if (!terminalScreens.contains(lastScreen)) {
        return SessionOutcome.bad;
      }
    }

    if (flows.isNotEmpty && lastScreen != null && _abandonedFlow(ordered, lastScreen, flows)) {
      return SessionOutcome.bad;
    }

    final duration = ordered.last.at.difference(ordered.first.at);
    final lastMinuteError = problems.any((e) => !e.at.isBefore(end.at.subtract(const Duration(seconds: 60))));
    if (!lastMinuteError && duration >= const Duration(seconds: 30)) return SessionOutcome.good;
  }

  return SessionOutcome.neutral;
}

bool _abandonedFlow(List<JourneyEvent> events, String lastScreen, List<LearnedFlow> flows) {
  final path = [
    for (final e in events)
      if (e.screen != null && (e.type == 'screen_view' || e.type == 'log' || e.screen != null)) e.screen!,
  ];
  for (final flow in flows) {
    if (flow.path.isEmpty) continue;
    if (!_containsPath(path, flow.path)) continue;
    if (!flow.completionScreens.contains(lastScreen) && flow.support >= 0.02) return true;
  }
  return false;
}

bool _containsPath(List<String> session, List<String> flow) {
  if (flow.length > session.length) return false;
  for (var i = 0; i <= session.length - flow.length; i++) {
    var ok = true;
    for (var j = 0; j < flow.length; j++) {
      if (session[i + j] != flow[j]) {
        ok = false;
        break;
      }
    }
    if (ok) return true;
  }
  return false;
}
