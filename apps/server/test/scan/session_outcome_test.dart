import 'package:scout_models/scout_models.dart';
import 'package:scout_server/patterns/journey_event.dart';
import 'package:scout_server/scan/session_outcome.dart';
import 'package:scout_server/util/issue_rules.dart';
import 'package:test/test.dart';

JourneyContext ctx({List<ExpectedNetworkResponse> expected = const []}) => JourneyContext(
      expected: expected,
      faultOverrides: const {},
      issueRules: IssueRules(),
      ignoredIssueIds: const {},
      criticalScreens: const [],
      slowThresholdMs: 3000,
    );

JourneyEvent ev(String type, String at, {bool error = false, String? screen, String? method, String? route, int? status}) =>
    JourneyEvent(
      type: type,
      at: DateTime.parse(at).toUtc(),
      isError: error,
      screen: screen,
      method: method,
      route: route,
      status: status,
    );

void main() {
  test('crash makes a session bad', () {
    expect(
      classifySession(
        ctx: ctx(),
        terminalScreens: const ['/home'],
        events: [ev('crash', '2026-12-20T10:00:00Z', screen: '/pay')],
      ),
      SessionOutcome.bad,
    );
  });

  test('configured 404 does not make a session bad', () {
    expect(
      classifySession(
        ctx: ctx(expected: [
          ExpectedNetworkResponse(method: 'GET', path: '/empCardImageM', statusCodes: [404]),
        ]),
        terminalScreens: const ['/home'],
        events: [
          ev('network', '2026-12-20T10:00:00Z', error: true, method: 'GET', route: '/empCardImageM', status: 404, screen: '/home'),
          JourneyEvent(type: 'session_end', at: DateTime.parse('2026-12-20T10:02:00Z').toUtc(), screen: '/home'),
        ],
      ),
      SessionOutcome.good,
    );
  });

  test('timeout then end within 60s is bad', () {
    expect(
      classifySession(
        ctx: ctx(),
        terminalScreens: const ['/home'],
        events: [
          ev('network', '2026-12-20T10:00:00Z', error: true, method: 'GET', route: '/empCardImageM', screen: '/card'),
          JourneyEvent(type: 'session_end', at: DateTime.parse('2026-12-20T10:00:30Z').toUtc(), screen: '/card'),
        ],
      ),
      SessionOutcome.bad,
    );
  });

  test('normal end, no error in last 60s, duration >= 30s is good', () {
    expect(
      classifySession(
        ctx: ctx(),
        terminalScreens: const ['/home'],
        events: [
          ev('log', '2026-12-20T10:00:00Z', screen: '/home'),
          JourneyEvent(type: 'session_end', at: DateTime.parse('2026-12-20T10:01:00Z').toUtc(), screen: '/home'),
        ],
      ),
      SessionOutcome.good,
    );
  });
}
