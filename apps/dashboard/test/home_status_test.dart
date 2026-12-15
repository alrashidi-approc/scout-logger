import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/widgets/status_strip.dart';

void main() {
  test('green when crash-free high and no new issues', () {
    final s = HomeStatus.fromOverview(
      {'crashFreeRatePct': 99.5, 'errorRatePct': 0.8, 'errors': 8, 'events': 1000, 'newIssuesSinceLatestRelease': 0},
      errorsDeltaPct: 0,
      eventsDeltaPct: 0,
    );
    expect(s.tone, HomeStatusTone.ok);
    expect(s.message, contains('Healthy'));
  });

  test('red when crash-free below 99', () {
    final s = HomeStatus.fromOverview(
      {'crashFreeRatePct': 98.0, 'errorRatePct': 0.5, 'errors': 5, 'events': 1000},
      errorsDeltaPct: 0,
      eventsDeltaPct: 0,
    );
    expect(s.tone, HomeStatusTone.bad);
    expect(s.message, contains('crash-free'));
  });

  test('red when error rate up by clear margin vs prior', () {
    // current 2% (20/1000); prior ≈ 10/1000 = 1% with errors +100%, events 0%
    final s = HomeStatus.fromOverview(
      {'crashFreeRatePct': 99.9, 'errorRatePct': 2.0, 'errors': 20, 'events': 1000},
      errorsDeltaPct: 100,
      eventsDeltaPct: 0,
    );
    expect(s.tone, HomeStatusTone.bad);
    expect(s.message, contains('error rate'));
  });

  test('yellow when new since release and otherwise healthy', () {
    final s = HomeStatus.fromOverview(
      {
        'crashFreeRatePct': 99.9,
        'errorRatePct': 0.4,
        'errors': 4,
        'events': 1000,
        'newIssuesSinceLatestRelease': 3,
        'latestRelease': '1.2.0',
      },
      errorsDeltaPct: 0,
      eventsDeltaPct: 0,
    );
    expect(s.tone, HomeStatusTone.watch);
    expect(s.message, contains('3 new'));
    expect(s.message, contains('1.2.0'));
  });
}
