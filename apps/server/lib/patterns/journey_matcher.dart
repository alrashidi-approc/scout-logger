import 'package:scout_models/scout_models.dart';

import 'journey_event.dart';

class JourneyHit {
  const JourneyHit({
    required this.patternId,
    required this.hitKey,
    required this.at,
    required this.scope,
    this.exampleIds = const [],
  });

  final String patternId;
  final String hitKey;
  final DateTime at;
  final Map<String, String> scope;
  final List<String> exampleIds;
}

List<JourneyHit> matchSequence(PatternDef pattern, List<JourneyEvent> events, JourneyContext ctx) {
  if (pattern.kind != 'journey.sequence') return const [];
  final steps = pattern.match.steps;
  if (steps.isEmpty || steps.length > 5) return const [];
  final excludeKinds = {
    for (final k in (pattern.exclude['clientSideFailureKinds'] is List
        ? pattern.exclude['clientSideFailureKinds'] as List
        : const []))
      k.toString(),
  };
  final usable = [
    for (final e in events)
      if (!_excluded(e, excludeKinds, pattern, ctx)) e,
  ];
  if (usable.length > 2000) {
    usable.removeRange(0, usable.length - 2000);
  }

  final hits = <JourneyHit>[];
  for (var i = 0; i < usable.length; i++) {
    final matched = _matchFrom(steps, usable, i, ctx);
    if (matched == null) continue;
    final scope = <String, String>{
      for (final g in pattern.groupBy)
        if (matched.last.key(g) != null) g: matched.last.key(g)!,
    };
    final status = matched.last.status ?? matched.first.status;
    if (status != null) scope['network.status'] = '$status';
    if (pattern.groupBy.contains('screen')) {
      final screen = scope['screen'];
      if (screen == null || screen.isEmpty || isUnnamedScreenRoute(screen)) continue;
    }
    final first = matched.first.at.toUtc();
    final last = matched.last.at.toUtc();
    final hitKey = [
      pattern.id,
      ...scope.values,
      _sec(first),
      _sec(last),
    ].join('|');
    hits.add(JourneyHit(
      patternId: pattern.id,
      hitKey: hitKey,
      at: last,
      scope: scope,
      exampleIds: [
        for (final e in matched)
          if (e.eventId != null) e.eventId!,
      ].take(3).toList(),
    ));
    i = usable.indexOf(matched.last);
  }
  return hits;
}

bool _excluded(JourneyEvent e, Set<String> kinds, PatternDef pattern, JourneyContext ctx) {
  if (e.failureKind != null && kinds.contains(e.failureKind)) return true;
  if (e.screen != null && isUnnamedScreenRoute(e.screen!)) return true;
  if (pattern.exclude['expectedResponses'] == true && e.type == 'network' && e.isError && !ctx.isProblemSignal(e)) {
    return true;
  }
  if (e.inferred &&
      e.route != null &&
      (e.type == 'repeat_request' || e.type == 'stuck' || e.type == 'empty') &&
      isExpectedByProject(
        rules: ctx.expected,
        ignoredEndpoints: ctx.ignoredEndpoints,
        ignoredStatusCodes: ctx.ignoredStatusCodes,
        faultOverrides: ctx.faultOverrides,
        method: e.method,
        url: e.route,
        storedRoute: e.route,
        status: e.status,
        failureKind: e.failureKind,
        hasResponse: e.status != null,
      )) {
    return true;
  }
  return false;
}

List<JourneyEvent>? _matchFrom(List<PatternStep> steps, List<JourneyEvent> events, int start, JourneyContext ctx) {
  var idx = start;
  final matched = <JourneyEvent>[];
  for (final step in steps) {
    if (step.absent) {
      final window = _dur(step.within) ?? const Duration(seconds: 60);
      final from = matched.isEmpty ? events[idx].at : matched.last.at;
      final found = events.any((e) =>
          !e.at.isBefore(from) && e.at.difference(from) <= window && _where(e, step.where, ctx));
      if (found) return null;
      continue;
    }
    final window = _dur(step.within);
    final group = <String, String>{};
    var found = 0;
    JourneyEvent? last;
    while (idx < events.length && found < step.count) {
      final e = events[idx];
      idx++;
      if (matched.isNotEmpty && e.at.isBefore(matched.last.at)) continue;
      if (window != null && matched.isNotEmpty && e.at.difference(matched.first.at) > window && found == 0) {
        // keep scanning within window from first of this step
      }
      if (!_where(e, step.where, ctx)) continue;
      if (step.sameKey.isNotEmpty) {
        if (group.isEmpty) {
          for (final k in step.sameKey) {
            final v = e.key(k);
            if (v == null) return null;
            group[k] = v;
          }
        } else if (step.sameKey.any((k) => e.key(k) != group[k])) {
          continue;
        }
      }
      if (window != null && last != null && e.at.difference(matched.isEmpty ? e.at : (found == 0 ? e.at : last.at)) > window) {
        // start a new window from this event
      }
      if (window != null && found > 0 && e.at.difference(matched.isEmpty ? last!.at : last!.at) > window) {
        found = 0;
        group.clear();
        if (step.sameKey.isNotEmpty) {
          for (final k in step.sameKey) {
            final v = e.key(k);
            if (v == null) return null;
            group[k] = v;
          }
        }
      }
      if (window != null && found == 0) {
        last = e;
      } else if (window != null && last != null && e.at.difference(events[start].at) > window && found < step.count) {
        // allow within from first matched of this step
      }
      matched.add(e);
      last = e;
      found++;
      if (window != null && found > 0) {
        final firstOfStep = matched[matched.length - found];
        if (e.at.difference(firstOfStep.at) > window) {
          matched.removeRange(matched.length - found, matched.length);
          found = 0;
          idx--;
        }
      }
    }
    if (found < step.count) return null;
    if (window != null && matched.length > found) {
      final prev = matched[matched.length - found - 1];
      final firstOfStep = matched[matched.length - found];
      if (firstOfStep.at.difference(prev.at) > window) return null;
    }
    if (step.then == 'session_end') {
      final end = events.where((e) => e.type == 'session_end' && !e.at.isBefore(matched.last.at)).toList();
      if (end.isEmpty) return null;
      final within = _dur(step.within) ?? const Duration(seconds: 60);
      if (end.first.at.difference(matched.last.at) > within) return null;
      matched.add(end.first);
    }
  }
  return matched;
}

bool _where(JourneyEvent e, Map<String, dynamic> where, JourneyContext ctx) {
  if (where.isEmpty) return true;
  if (where['any'] is List) {
    return (where['any'] as List).any((w) => w is Map && _where(e, Map<String, dynamic>.from(w), ctx));
  }
  if (where['all'] is List) {
    return (where['all'] as List).every((w) => w is Map && _where(e, Map<String, dynamic>.from(w), ctx));
  }
  for (final entry in where.entries) {
    final k = entry.key;
    final v = entry.value;
    if (k == 'regex') {
      final msg = e.message ?? '';
      if (!RegExp(v.toString(), caseSensitive: false).hasMatch(msg)) return false;
      continue;
    }
    if (v == r'$screen.critical') {
      if (e.screen == null || !ctx.criticalScreens.contains(e.screen)) return false;
      continue;
    }
    final role = roleToken(v);
    if (role != null) {
      if (k == 'screen') {
        final key = e.screen == null ? null : normalizeScreenKey(e.screen!);
        if (key == null || !(ctx.roleScreens[role]?.contains(key) ?? false)) return false;
        continue;
      }
      if (k == 'network.route' || k == 'route') {
        if (e.route == null || !(ctx.roleEndpoints[role]?.contains(e.route) ?? false)) return false;
        continue;
      }
      return false;
    }
    final actual = switch (k) {
      'type' => e.type,
      'isError' => e.isError,
      'screen' => e.screen,
      'inferred' => e.inferred,
      'offline' => e.offline,
      'slow' => e.slow,
      'network.method' || 'method' => e.method,
      'network.route' || 'route' => e.route,
      'network.status' || 'status' => e.status,
      'network.failureKind' || 'failureKind' => e.failureKind,
      _ => e.key(k),
    };
    if (v is Map) {
      final m = Map<String, dynamic>.from(v);
      if (m.containsKey('eq') && actual != m['eq'] && '$actual' != '${m['eq']}') return false;
      if (m['in'] is List && !(m['in'] as List).map((x) => '$x').contains('$actual')) return false;
      if (m['notIn'] is List && (m['notIn'] as List).map((x) => '$x').contains('$actual')) return false;
      if (m.containsKey('exists') && (m['exists'] == true) != (actual != null)) return false;
      if (m.containsKey('prefix') && !(actual?.toString().startsWith('${m['prefix']}') ?? false)) return false;
      if (m.containsKey('gte') && (num.tryParse('$actual') ?? 0) < (num.tryParse('${m['gte']}') ?? 0)) return false;
      if (m.containsKey('lte') && (num.tryParse('$actual') ?? 0) > (num.tryParse('${m['lte']}') ?? 0)) return false;
      continue;
    }
    if (v is bool) {
      if (actual != v) return false;
      continue;
    }
    if ('$actual' != '$v') return false;
  }
  return true;
}

Duration? _dur(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  final m = RegExp(r'^(\d+)(ms|s|m|h)$').firstMatch(raw);
  if (m == null) return null;
  final n = int.parse(m.group(1)!);
  return switch (m.group(2)) {
    'ms' => Duration(milliseconds: n),
    's' => Duration(seconds: n),
    'm' => Duration(minutes: n),
    'h' => Duration(hours: n),
    _ => null,
  };
}

String _sec(DateTime t) => DateTime.utc(t.year, t.month, t.day, t.hour, t.minute, t.second).toIso8601String();
