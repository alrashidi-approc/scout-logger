import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/screens/onboarding_screen.dart';

void main() {
  testWidgets('onboarding report shows scan CTA and critical screens link', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: OnboardingScreen(
        projectId: 'p1',
        report: const {
          'screens': {'count': 12},
          'candidates': [],
          'noise': [],
          'incidents': [],
          'topProblems': [],
          'health': {'sessions': 0, 'badRate': 0, 'crashFree': 1, 'topFailingRoutes': []},
          'signals': {},
          'flows': [],
          'clusters': {'openIssues': 0, 'clusterCount': 0, 'top': [], 'mergeSuggestions': []},
          'stuckMarkers': [],
        },
        onScan: () {},
      ),
    ));
    expect(find.text('Scan last 30 days'), findsOneWidget);
    expect(find.textContaining('choose which are critical'), findsOneWidget);
  });
}
