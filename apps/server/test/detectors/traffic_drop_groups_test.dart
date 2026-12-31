import 'dart:io';

import 'package:scout_server/detectors/traffic_drop_groups.dart';
import 'package:scout_server/patterns/aggregate_evaluator.dart';
import 'package:scout_server/patterns/journey_event.dart';
import 'package:scout_server/patterns/pattern_catalog.dart';
import 'package:scout_server/util/issue_rules.dart';
import 'package:test/test.dart';

void main() {
  final ctx = JourneyContext(
    expected: const [],
    faultOverrides: const {},
    issueRules: IssueRules(),
    ignoredIssueIds: const {},
    criticalScreens: const [],
    slowThresholdMs: 3000,
  );
  final pattern = loadStarterPatterns(dir: Directory('patterns'))
      .firstWhere((p) => p.id == 'traffic_drop');
  final now = DateTime.utc(2026, 12, 21, 12, 10);

  Map<DateTime, int> history(
      {required int last,
      required int prev,
      int baseline = 400,
      int? currentHour}) {
    final out = <DateTime, int>{};
    for (var w = 1; w <= 4; w++) {
      out[DateTime.utc(2026, 12, 21, 11).subtract(Duration(days: 7 * w))] =
          baseline;
      out[DateTime.utc(2026, 12, 21, 10).subtract(Duration(days: 7 * w))] =
          baseline;
    }
    out[DateTime.utc(2026, 12, 21, 11)] = last;
    out[DateTime.utc(2026, 12, 21, 10)] = prev;
    if (currentHour != null) out[DateTime.utc(2026, 12, 21, 12)] = currentHour;
    return out;
  }

  List detections(Map<DateTime, int> hours, {int minBaseline = 200}) {
    final groups = trafficDropCountGroups(
        now: now, eventsByHour: hours, minBaseline: minBaseline);
    return evaluateAggregate(
      pattern,
      AggregateInput(
          now: now,
          coldStart: false,
          groups: groups,
          countMinBaseline: minBaseline),
      ctx,
    );
  }

  test('normal volume does not fire', () {
    expect(detections(history(last: 400, prev: 400)), isEmpty);
    expect(detections(history(last: 360, prev: 360)), isEmpty);
  });

  test('ratio at or below 0.3 fires for two completed hours', () {
    expect(detections(history(last: 120, prev: 120)), isNotEmpty);
    expect(detections(history(last: 40, prev: 40)), isNotEmpty);
  });

  test('baseline below the minimum does not fire', () {
    expect(
        detections(history(last: 0, prev: 0, baseline: 40), minBaseline: 200),
        isEmpty);
  });

  test('partial current hour is ignored', () {
    expect(detections(history(last: 400, prev: 400, currentHour: 20)), isEmpty);
  });

  test('one low hour followed by a normal hour does not fire', () {
    expect(detections(history(last: 400, prev: 40)), isEmpty);
  });

  test('hint shows the real percent, never a fake 1.00 share', () {
    final hits = detections(history(last: 40, prev: 40));
    expect(hits, isNotEmpty);
    final hint = '${hits.first.payload['hint']}';
    expect(hint, contains('10%'));
    expect(hint, isNot(contains('1.00')));
    expect(hits.first.payload['signal']['ratio'], closeTo(0.1, 0.001));
    expect(hits.first.severity, isNot(isEmpty));
  });

  test('ratio above the trigger does not fire as high', () {
    expect(detections(history(last: 360, prev: 360)), isEmpty);
  });

  test('equal current and baseline never fire', () {
    List direct(int n, int baseline) => evaluateAggregate(
          pattern,
          AggregateInput(
            now: now,
            coldStart: false,
            groups: [
              AggregateGroup(
                scope: const {},
                numerator: n,
                denominator: baseline,
                baselineNumerator: baseline,
                baselineDenominator: baseline,
                sessions: n,
              ),
            ],
            countMinBaseline: 50,
          ),
          ctx,
        );
    expect(direct(1, 1), isEmpty);
    expect(direct(0, 0), isEmpty);
    expect(direct(400, 400), isEmpty);
    expect(direct(0, 40), isEmpty);
    expect(direct(360, 400), isEmpty);
  });

  test('ratio 0.3 with a large baseline fires with percent and counts', () {
    final hits = detections(history(last: 120, prev: 120, baseline: 400));
    expect(hits, isNotEmpty);
    expect('${hits.first.payload['hint']}', contains('30%'));
    expect(hits.first.payload['signal']['observed'], 120);
    expect(hits.first.payload['signal']['expected'], 400);
  });

  test('night hour uses the same hour-of-week median', () {
    final night = DateTime.utc(2026, 12, 21, 3, 10);
    final hours = <DateTime, int>{};
    for (var w = 1; w <= 4; w++) {
      hours[DateTime.utc(2026, 12, 21, 2).subtract(Duration(days: 7 * w))] = 80;
      hours[DateTime.utc(2026, 12, 21, 1).subtract(Duration(days: 7 * w))] = 80;
      hours[DateTime.utc(2026, 12, 21, 14).subtract(Duration(days: 7 * w))] =
          800;
    }
    hours[DateTime.utc(2026, 12, 21, 2)] = 78;
    hours[DateTime.utc(2026, 12, 21, 1)] = 82;
    final groups = trafficDropCountGroups(
        now: night, eventsByHour: hours, minBaseline: 50);
    expect(groups, isEmpty);
  });
}
