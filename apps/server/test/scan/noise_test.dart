import 'package:scout_models/scout_models.dart';
import 'package:scout_server/patterns/journey_event.dart';
import 'package:scout_server/scan/noise.dart';
import 'package:scout_server/util/issue_rules.dart';
import 'package:test/test.dart';

void main() {
  test('stable 404 that does not change outcome is suggested', () {
    final rows = [
      for (var d = 1; d <= 10; d++)
        NoiseObs(token: 'http:GET /empCardImageM:404', day: '2026-12-${d.toString().padLeft(2, '0')}', bad: false, continued: true),
      for (var d = 1; d <= 10; d++)
        NoiseObs(token: 'http:GET /empCardImageM:404', day: '2026-12-${d.toString().padLeft(2, '0')}', bad: false, continued: true),
      for (var d = 1; d <= 10; d++)
        NoiseObs(token: 'screen:/home', day: '2026-12-${d.toString().padLeft(2, '0')}', bad: false, continued: true),
    ];
    final ctx = JourneyContext(
      expected: const [],
      faultOverrides: const {},
      issueRules: IssueRules(),
      ignoredIssueIds: const {},
      criticalScreens: const [],
      slowThresholdMs: 3000,
    );
    final out = suggestNoise(rows, ctx: ctx, windowDays: 10);
    expect(out.single.token, 'http:GET /empCardImageM:404');
  });

  test('already-expected 404 is not suggested', () {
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
    final rows = [
      for (var d = 1; d <= 10; d++)
        NoiseObs(token: 'http:GET /empCardImageM:404', day: '2026-12-${d.toString().padLeft(2, '0')}', bad: false, continued: true),
    ];
    expect(suggestNoise(rows, ctx: ctx, windowDays: 10), isEmpty);
  });
}
