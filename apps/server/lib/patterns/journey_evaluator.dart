import 'dart:io';

import 'package:scout_models/scout_models.dart';

import 'journey_event.dart';
import 'journey_matcher.dart';

export 'journey_matcher.dart' show JourneyHit;

const maxPatternsPerProject = 50;
const maxEventsPerSession = 2000;
const patternCpuBudget = Duration(milliseconds: 20);

List<JourneyHit> evaluateJourneys({
  required List<PatternDef> patterns,
  required List<JourneyEvent> events,
  required JourneyContext ctx,
}) {
  final slice = events.length <= maxEventsPerSession ? events : events.sublist(events.length - maxEventsPerSession);
  final hits = <JourneyHit>[];
  var n = 0;
  for (final pattern in patterns) {
    if (n >= maxPatternsPerProject) break;
    if (pattern.family != 'journey' && pattern.kind != 'journey.sequence') continue;
    if (pattern.status == 'disabled' || pattern.status == 'candidate') continue;
    n++;
    final sw = Stopwatch()..start();
    try {
      hits.addAll(matchSequence(pattern, slice, ctx));
    } catch (e) {
      stderr.writeln('pattern ${pattern.id} failed: $e');
    }
    if (sw.elapsed > patternCpuBudget) {
      stderr.writeln('pattern ${pattern.id} exceeded 20ms');
    }
  }
  return hits;
}
