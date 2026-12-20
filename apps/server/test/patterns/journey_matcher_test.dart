import 'package:scout_models/scout_models.dart';
import 'package:scout_server/patterns/journey_evaluator.dart';
import 'package:scout_server/patterns/journey_event.dart';
import 'package:scout_server/util/issue_rules.dart';
import 'package:test/test.dart';

JourneyEvent fail(String at) => JourneyEvent(
      type: 'network',
      at: DateTime.parse(at).toUtc(),
      method: 'POST',
      route: '/pay',
      isError: true,
      failureKind: 'receive_timeout',
    );

void main() {
  final retry = parsePattern({
    'id': 'retry_loop',
    'version': 1,
    'family': 'journey',
    'kind': 'journey.sequence',
    'status': 'shadow',
    'origin': 'starter',
    'match': {
      'steps': [
        {
          'id': 'fail',
          'where': {'type': 'network', 'isError': true},
          'count': 3,
          'within': '60s',
          'sameKey': ['network.method', 'network.route'],
        },
      ],
    },
    'exclude': {
      'clientSideFailureKinds': ['request_cancelled', 'device_offline'],
    },
    'scope': {
      'groupBy': ['network.method', 'network.route'],
    },
  });

  final ctx = JourneyContext(
    expected: const [],
    faultOverrides: const {},
    issueRules: IssueRules(),
    ignoredIssueIds: const {},
    criticalScreens: const [],
    slowThresholdMs: 3000,
  );

  test('three timeouts on the same route hit retry_loop', () {
    final hits = evaluateJourneys(
      patterns: [retry],
      ctx: ctx,
      events: [fail('2026-12-20T10:00:00Z'), fail('2026-12-20T10:00:10Z'), fail('2026-12-20T10:00:20Z')],
    );
    expect(hits, hasLength(1));
    expect(hits.single.patternId, 'retry_loop');
  });

  test('two timeouts miss', () {
    final hits = evaluateJourneys(
      patterns: [retry],
      ctx: ctx,
      events: [fail('2026-12-20T10:00:00Z'), fail('2026-12-20T10:00:10Z')],
    );
    expect(hits, isEmpty);
  });

  test('evaluator is deterministic', () {
    final events = [fail('2026-12-20T10:00:00Z'), fail('2026-12-20T10:00:10Z'), fail('2026-12-20T10:00:20Z')];
    final a = evaluateJourneys(patterns: [retry], ctx: ctx, events: events);
    final b = evaluateJourneys(patterns: [retry], ctx: ctx, events: events);
    expect(a.single.hitKey, b.single.hitKey);
  });
}
