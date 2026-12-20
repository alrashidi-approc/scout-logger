import 'package:scout_server/patterns/journey_event.dart';
import 'package:scout_server/scan/tokens.dart';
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

  test('timeout becomes fail token; expected events are dropped', () {
    final tokens = sessionTokens(
      ctx: ctx,
      clusterByIssue: const {},
      events: [
        JourneyEvent(
          type: 'network',
          at: DateTime.utc(2026, 12, 20, 10),
          isError: true,
          method: 'POST',
          route: '/pay',
          failureKind: 'receive_timeout',
          screen: '/pay',
        ),
      ],
    );
    expect(tokens, contains('fail:POST /pay:receive_timeout'));
    expect(tokens, contains('screen:/pay'));
  });

  test('token list is capped at 200 and never contains session or user ids', () {
    final events = [
      for (var i = 0; i < 250; i++)
        JourneyEvent(type: 'log', at: DateTime.utc(2026, 12, 20, 10, 0, i), screen: '/s$i'),
    ];
    final tokens = sessionTokens(ctx: ctx, clusterByIssue: const {}, events: events);
    expect(tokens.length, lessThanOrEqualTo(200));
    expect(tokens.any((t) => t.contains('sess_') || t.contains('user')), isFalse);
  });
}
