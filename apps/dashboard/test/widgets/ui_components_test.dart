import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/theme/app_theme.dart';
import 'package:scout_dashboard/widgets/ui/ui.dart';

Widget _wrap(Widget child) => MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(body: Center(child: child)),
    );

void main() {
  testWidgets('ScoutButton primary shows label', (tester) async {
    var tapped = false;
    await tester.pumpWidget(_wrap(ScoutButton(label: 'Save', onPressed: () => tapped = true)));
    expect(find.text('Save'), findsOneWidget);
    await tester.tap(find.text('Save'));
    expect(tapped, isTrue);
  });

  testWidgets('SeverityBadge exposes semantics', (tester) async {
    await tester.pumpWidget(_wrap(const SeverityBadge(severity: ScoutSeverity.high)));
    expect(find.text('High'), findsOneWidget);
    expect(tester.getSemantics(find.text('High')), isNotNull);
  });

  testWidgets('DeltaPill labels', (tester) async {
    await tester.pumpWidget(_wrap(const DeltaPill(label: 'up 0.5', tone: DeltaTone.bad)));
    expect(find.text('up 0.5'), findsOneWidget);
  });

  testWidgets('CountBadge and ScoutChip render', (tester) async {
    await tester.pumpWidget(_wrap(const Row(children: [
      CountBadge(count: 6, semanticsLabel: '6 need attention'),
      ScoutChip(label: 'Crash'),
      IconChip(icon: Icons.bug_report_rounded, foreground: Color(0xFFC2381F), background: Color(0xFFFFEBE5)),
    ])));
    expect(find.text('6'), findsOneWidget);
    expect(find.text('Crash'), findsOneWidget);
    expect(find.byType(CountBadge), findsOneWidget);
  });
}
