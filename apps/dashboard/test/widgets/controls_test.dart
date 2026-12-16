import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/theme/app_theme.dart';
import 'package:scout_dashboard/utils/date_range.dart';
import 'package:scout_dashboard/widgets/filter_bar.dart';
import 'package:scout_dashboard/widgets/kpi_card.dart';
import 'package:scout_dashboard/widgets/ui/ui.dart';

Widget _wrap(Widget child) => MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(body: Center(child: child)),
    );

void main() {
  testWidgets('ScoutToggle shows Visible / Hidden labels', (tester) async {
    var on = true;
    await tester.pumpWidget(_wrap(StatefulBuilder(builder: (context, setState) {
      return ScoutToggle(value: on, onChanged: (v) => setState(() => on = v));
    })));
    expect(find.text('Visible'), findsOneWidget);
    await tester.tap(find.byType(GestureDetector).last);
    await tester.pumpAndSettle();
    expect(find.textContaining('Hidden'), findsOneWidget);
  });

  testWidgets('PeriodFilterBar segmented options', (tester) async {
    var period = PeriodFilter.days(1);
    await tester.pumpWidget(_wrap(StatefulBuilder(builder: (context, setState) {
      return PeriodFilterBar(
        value: period,
        onChanged: (p) => setState(() => period = p),
      );
    })));
    expect(find.text('24h'), findsOneWidget);
    expect(find.text('7d'), findsOneWidget);
    await tester.tap(find.text('7d'));
    await tester.pumpAndSettle();
    expect(period.days, 7);
  });

  testWidgets('KpiCard semantics sentence', (tester) async {
    await tester.pumpWidget(_wrap(KpiCard(
      id: 'errorRate',
      label: 'Error rate',
      value: '1.2%',
      numericValue: 1.2,
      delta: 0.5,
      sparkline: const [0.7, 0.8, 1.0, 1.2],
      usualLow: 0.5,
      usualHigh: 0.9,
      seeLabel: 'See errors',
      onTap: () {},
    )));
    expect(find.text('Error rate'), findsOneWidget);
    expect(find.textContaining('See errors'), findsOneWidget);
  });

  testWidgets('Sparkline paints', (tester) async {
    await tester.pumpWidget(_wrap(const Sparkline(
      values: [1, 2, 3, 2, 4],
      stroke: Color(0xFFE5482F),
      usualLow: 1.5,
      usualHigh: 3,
    )));
    expect(find.byType(Sparkline), findsOneWidget);
  });
}
