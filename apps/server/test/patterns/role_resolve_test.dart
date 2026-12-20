import 'package:scout_models/scout_models.dart';
import 'package:scout_server/patterns/journey_evaluator.dart';
import 'package:scout_server/patterns/journey_event.dart';
import 'package:scout_server/util/issue_rules.dart';
import 'package:test/test.dart';

JourneyContext ctx({
  Map<String, Set<String>> screens = const {},
  Map<String, Set<String>> endpoints = const {},
  List<ExpectedNetworkResponse> expected = const [],
}) =>
    JourneyContext(
      expected: expected,
      faultOverrides: const {},
      issueRules: IssueRules(),
      ignoredIssueIds: const {},
      criticalScreens: const [],
      slowThresholdMs: 3000,
      roleScreens: screens,
      roleEndpoints: endpoints,
    );

void main() {
  final pattern = parsePattern({
    'id': 'shared_pay_fail',
    'version': 1,
    'family': 'journey',
    'kind': 'journey.sequence',
    'status': 'shadow',
    'origin': 'shared',
    'match': {
      'steps': [
        {
          'id': 'fail',
          'where': {'type': 'network', 'isError': true, 'network.route': r'$role.payment'},
        },
      ],
    },
    'exclude': {'expectedResponses': true},
  });

  test(r'$role.payment matches a confirmed endpoint', () {
    final hits = evaluateJourneys(
      patterns: [pattern],
      ctx: ctx(endpoints: {
        'payment': {'/pay'},
      }),
      events: [
        JourneyEvent(
          type: 'network',
          at: DateTime.parse('2026-12-20T10:00:00Z').toUtc(),
          method: 'POST',
          route: '/pay',
          isError: true,
        ),
      ],
    );
    expect(hits, hasLength(1));
  });

  test(r'unresolved $role.payment is a no-match', () {
    final hits = evaluateJourneys(
      patterns: [pattern],
      ctx: ctx(),
      events: [
        JourneyEvent(
          type: 'network',
          at: DateTime.parse('2026-12-20T10:00:00Z').toUtc(),
          method: 'POST',
          route: '/pay',
          isError: true,
        ),
      ],
    );
    expect(hits, isEmpty);
  });

  test('shared trial respects the trial project expected settings', () {
    final hits = evaluateJourneys(
      patterns: [pattern],
      ctx: ctx(
        endpoints: {
          'payment': {'/empCardImageM'},
        },
        expected: [
          ExpectedNetworkResponse(method: 'GET', path: '/empCardImageM', statusCodes: [404]),
        ],
      ),
      events: [
        JourneyEvent(
          type: 'network',
          at: DateTime.parse('2026-12-20T10:00:00Z').toUtc(),
          method: 'GET',
          route: '/empCardImageM',
          status: 404,
          isError: true,
        ),
      ],
    );
    expect(hits, isEmpty);
  });
}
