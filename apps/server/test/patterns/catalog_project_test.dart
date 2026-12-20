import 'package:scout_models/scout_models.dart';
import 'package:scout_server/patterns/journey_evaluator.dart';
import 'package:scout_server/patterns/journey_event.dart';
import 'package:scout_server/util/issue_rules.dart';
import 'package:test/test.dart';

void main() {
  test('candidate patterns do not produce hits', () {
    final candidate = parsePattern({
      'id': 'mined_retry',
      'version': 1,
      'family': 'journey',
      'kind': 'journey.sequence',
      'status': 'candidate',
      'origin': 'mined',
      'match': {
        'steps': [
          {'id': 'fail', 'where': {'type': 'network', 'isError': true}, 'count': 3, 'within': '60s'},
        ],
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
    JourneyEvent fail(int s) => JourneyEvent(
          type: 'network',
          at: DateTime.utc(2026, 12, 20, 10, 0, s),
          method: 'POST',
          route: '/pay',
          isError: true,
        );
    expect(
      evaluateJourneys(patterns: [candidate], ctx: ctx, events: [fail(0), fail(10), fail(20)]),
      isEmpty,
    );
  });
}
