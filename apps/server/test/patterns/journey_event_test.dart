import 'package:scout_models/scout_models.dart';
import 'package:scout_server/patterns/journey_event.dart';
import 'package:scout_server/util/issue_rules.dart';
import 'package:test/test.dart';

void main() {
  final ctx = JourneyContext(
    expected: [
      ExpectedNetworkResponse(method: 'GET', path: '/empCardImageM', statusCodes: [404]),
    ],
    faultOverrides: const {},
    issueRules: IssueRules(),
    ignoredIssueIds: const {},
    criticalScreens: const [],
    slowThresholdMs: 3000,
  );

  test('configured 404 is not a problem signal', () {
    final events = buildJourney(
      ctx: ctx,
      events: [
        {
          'type': 'network',
          'occurredAt': '2026-12-20T10:00:00Z',
          'payload': {
            'network': {
              'method': 'GET',
              'url': '/empCardImageM',
              'statusCode': 404,
              'hasResponse': true,
            },
          },
        },
      ],
    );
    expect(events.where(ctx.isProblemSignal), isEmpty);
  });

  test('same route timeout stays a problem signal', () {
    final events = buildJourney(
      ctx: ctx,
      events: [
        {
          'type': 'network',
          'occurredAt': '2026-12-20T10:00:00Z',
          'payload': {
            'network': {
              'method': 'GET',
              'url': '/empCardImageM',
              'hasResponse': false,
              'errorType': 'receiveTimeout',
            },
          },
        },
      ],
    );
    expect(events.where(ctx.isProblemSignal), isNotEmpty);
  });
}
