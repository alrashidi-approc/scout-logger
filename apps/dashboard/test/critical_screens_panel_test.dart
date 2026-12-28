import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/screens/critical_screens_panel.dart';
import 'package:scout_dashboard/widgets/panel.dart';

void main() {
  testWidgets('critical screens picker has no free-text field', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CriticalScreensPanel(
          screens: const [
            {'canonicalKey': '/login', 'displayName': 'Login', 'sessions': 12, 'lastSeen': '2026-12-20T00:00:00Z'},
          ],
          selected: {},
          suggestions: const [],
          onSave: (_) {},
          onMerge: (_, __) {},
          onUnmerge: (_) {},
        ),
      ),
    ));
    expect(find.byType(TextField), findsNothing);
    expect(find.textContaining('The tool never decides this for you'), findsNothing);
  });

  testWidgets('critical screens copy appears once inside its settings panel', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: DashboardPanel(
          title: 'Critical screens',
          subtitle: 'Pick from screens this project has already sent. The tool never decides this for you.',
          child: CriticalScreensPanel(
            screens: const [],
            selected: {},
            suggestions: const [],
            onSave: (_) {},
            onMerge: (_, __) {},
            onUnmerge: (_) {},
          ),
        ),
      ),
    ));
    expect(find.textContaining('The tool never decides this for you'), findsOneWidget);
  });
}
