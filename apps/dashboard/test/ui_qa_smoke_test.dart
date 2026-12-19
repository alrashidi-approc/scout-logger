import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/theme/app_theme.dart';
import 'package:scout_dashboard/theme/scout_tokens.dart';
import 'package:scout_dashboard/utils/project_nav.dart';
import 'package:scout_dashboard/utils/ui_visibility.dart';
import 'package:scout_dashboard/widgets/kpi_card.dart';
import 'package:scout_dashboard/widgets/status_hero.dart';
import 'package:scout_dashboard/widgets/ui/ui.dart';

void main() {
  testWidgets('Arabic mixed title does not tofu in issue widgets', (tester) async {
    const arabic = 'شاشة تأكيد الطلب';
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Column(
            children: [
              IssueRow(
                title: 'Crash on $arabic',
                severity: ScoutSeverity.high,
                typeLabel: 'Crash',
                onTap: () {},
              ),
              IssueCard(
                title: 'Friction on $arabic',
                severity: ScoutSeverity.medium,
                typeLabel: 'Friction',
                onTap: () {},
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.textContaining(arabic), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('keyboard focus reaches ScoutButton and ScoutToggle', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Column(
            children: [
              ScoutButton(label: 'Primary', onPressed: () => taps++),
              ScoutToggle(value: false, onChanged: (_) => taps++),
            ],
          ),
        ),
      ),
    );

    expect(find.byType(FocusableActionDetector), findsWidgets);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus, isNotNull);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(taps, greaterThanOrEqualTo(1));

    await tester.tap(find.byType(ScoutToggle));
    await tester.pump();
    expect(taps, greaterThanOrEqualTo(2));
  });

  for (final size in const [
    Size(1440, 900),
    Size(1280, 800),
    Size(1024, 768),
    Size(834, 1112),
    Size(390, 844),
  ]) {
    testWidgets('no overflow @ ${size.width.toInt()}', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            backgroundColor: ScoutTokens.light.bg,
            body: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                StatusHero(
                  kind: StatusHeroKind.problem,
                  title: '3 problems need you now.',
                  subtitle: 'Error rate is above usual.',
                  chipLabel: 'Needs attention',
                  primaryLabel: 'Review issues',
                  onPrimary: () {},
                ),
                const SizedBox(height: 16),
                if (size.width < 600)
                  KpiCard(
                    id: 'errorRate',
                    label: 'Error rate',
                    value: '1.2%',
                    numericValue: 1.2,
                    sparkline: const [0.5, 0.8, 1.2],
                    onTap: () {},
                  )
                else
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: KpiCard(
                          id: 'errorRate',
                          label: 'Error rate',
                          value: '1.2%',
                          numericValue: 1.2,
                          sparkline: const [0.5, 0.8, 1.2],
                          onTap: () {},
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: KpiCard(
                          id: 'crashFree',
                          label: 'Crash-free',
                          value: '99.9%',
                          numericValue: 99.9,
                          sparkline: const [99.8, 99.9],
                          onTap: () {},
                        ),
                      ),
                    ],
                  ),
                const SizedBox(height: 16),
                IssueCard(
                  title: 'Sample issue تأكيد',
                  severity: ScoutSeverity.low,
                  people: 3,
                  progress: 0.2,
                  onTap: () {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }

  test('feature parity: six primary nav hubs still present', () {
    final items = projectNavItems(wafVisible: true, apiHitsVisible: true);
    expect(
      items.where((e) => e.group == ProjectNavGroup.primary).map((e) => e.suffix).toList(),
      [
        '',
        '/issues',
        '/activity',
        '/insights',
        '/uptime',
        '/settings',
      ],
    );
    expect(
      items.where((e) => e.group == ProjectNavGroup.footer).map((e) => e.suffix).toList(),
      ['/api-hits', '/waf'],
    );
  });

  test('feature parity: Labs visibility catalog is non-empty', () {
    expect(uiVisibilityCatalog, isNotEmpty);
    expect(
      uiVisibilityCatalog.any((f) => f.key == UiVisibilityKeys.advancedSearch || f.label.isNotEmpty),
      isTrue,
    );
  });
}
