import 'dart:io';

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
  final pattern = loadStarterPatterns(dir: Directory('patterns')).firstWhere((p) => p.id == 'endpoint_broken');
  final now = DateTime.utc(2026, 12, 20, 12);

  test('endpoint_broken fires when 1h failure share is high with lift', () {
    final hits = evaluateAggregate(
      pattern,
      AggregateInput(
        now: now,
        coldStart: false,
        groups: [
          AggregateGroup(
            scope: const {'method': 'POST', 'route': '/pay'},
            numerator: 20,
            denominator: 80,
            baselineNumerator: 10,
            baselineDenominator: 200,
          ),
        ],
      ),
      ctx,
    );
    expect(hits, isNotEmpty);
    expect(hits.first.detector, 'endpoint_broken');
    expect(hits.first.payload['signal'], isA<Map>());
    expect(hits.first.payload['title_en'], isNotEmpty);
  });

  test('endpoint_broken stays quiet below trigger share', () {
    final hits = evaluateAggregate(
      pattern,
      AggregateInput(
        now: now,
        coldStart: false,
        groups: [
          AggregateGroup(
            scope: const {'method': 'POST', 'route': '/pay'},
            numerator: 4,
            denominator: 80,
            baselineNumerator: 10,
            baselineDenominator: 200,
          ),
        ],
      ),
      ctx,
    );
    expect(hits, isEmpty);
  });

  test('cold start uses the stricter absolute threshold', () {
    final quiet = evaluateAggregate(
      pattern,
      AggregateInput(
        now: now,
        coldStart: true,
        groups: [
          AggregateGroup(
            scope: const {'method': 'POST', 'route': '/pay'},
            numerator: 20,
            denominator: 80,
            baselineNumerator: 0,
            baselineDenominator: 0,
          ),
        ],
      ),
      ctx,
    );
    expect(quiet, isEmpty);

    final hits = evaluateAggregate(
      pattern,
      AggregateInput(
        now: now,
        coldStart: true,
        groups: [
          AggregateGroup(
            scope: const {'method': 'POST', 'route': '/pay'},
            numerator: 32,
            denominator: 80,
            baselineNumerator: 0,
            baselineDenominator: 0,
          ),
        ],
      ),
      ctx,
    );
    expect(hits, isNotEmpty);
    expect(hits.first.payload['learning'], isTrue);
  });
}
