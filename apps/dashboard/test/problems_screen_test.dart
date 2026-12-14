import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/screens/problems_screen.dart';
import 'package:scout_dashboard/utils/project_nav.dart';

void main() {
  test('Problems sits in Advanced nav', () {
    final items = projectNavItems(wafVisible: true, apiHitsVisible: true);
    expect(items.any((e) => e.suffix == '/problems' && e.label == 'Problems'), isTrue);
  });

  testWidgets('label buttons mark real, false alarm, duplicate, not actionable', (tester) async {
    String? labeled;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ProblemLabelBar(
          onLabel: (label) => labeled = label,
        ),
      ),
    ));

    expect(find.textContaining('Shadow'), findsWidgets);
    await tester.tap(find.text('Real'));
    expect(labeled, 'real');
    await tester.tap(find.text('False alarm'));
    expect(labeled, 'false_alarm');
    await tester.tap(find.text('Duplicate'));
    expect(labeled, 'duplicate');
    await tester.tap(find.text('Not actionable'));
    expect(labeled, 'not_actionable');
  });
}
