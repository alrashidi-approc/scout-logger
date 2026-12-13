import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/screens/overview_screen.dart';

void main() {
  test('overview defaults to the last 24 hours', () {
    expect(const OverviewScreen(projectId: 'p').initialPeriod.days, 1);
  });
}
