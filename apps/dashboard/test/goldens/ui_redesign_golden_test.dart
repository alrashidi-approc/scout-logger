import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/theme/app_theme.dart';
import 'package:scout_dashboard/theme/scout_tokens.dart';
import 'package:scout_dashboard/theme/scout_typography.dart';
import 'package:scout_dashboard/widgets/kpi_card.dart';
import 'package:scout_dashboard/widgets/status_hero.dart';
import 'package:scout_dashboard/widgets/ui/ui.dart';

Future<void> _pumpAt(
  WidgetTester tester, {
  required Size size,
  required Widget child,
}) async {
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
        body: Padding(
          padding: const EdgeInsets.all(16),
          child: child,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('Home status hero goldens', () {
    for (final size in const [
      (Size(1440, 900), '1440'),
      (Size(834, 1112), '834'),
      (Size(390, 844), '390'),
    ]) {
      for (final kind in StatusHeroKind.values) {
        testWidgets('${kind.name} @ ${size.$2}', (tester) async {
          final (title, sub, chip) = switch (kind) {
            StatusHeroKind.problem => (
                '3 problems need you now.',
                'Crash-free dipped and error rate is up vs prior period.',
                'Needs attention',
              ),
            StatusHeroKind.healthy => (
                'Everything is running smoothly.',
                'Crash-free 99.8%, error rate 0.4%.',
                'Healthy',
              ),
            StatusHeroKind.empty => (
                'Waiting for your first event.',
                'Connect the SDK to see live health.',
                'Getting started',
              ),
          };
          await _pumpAt(
            tester,
            size: size.$1,
            child: StatusHero(
              kind: kind,
              title: title,
              subtitle: sub,
              chipLabel: chip,
              primaryLabel: kind == StatusHeroKind.empty ? 'Connect your app' : 'Review issues',
              onPrimary: () {},
            ),
          );
          await expectLater(
            find.byType(StatusHero),
            matchesGoldenFile('home_${kind.name}_${size.$2}.png'),
          );
        });
      }
    }
  });

  group('Issues goldens', () {
    testWidgets('desktop row 1440', (tester) async {
      await _pumpAt(
        tester,
        size: const Size(1440, 900),
        child: IssueRow(
          title: 'Null check on تأكيد الطلب',
          severity: ScoutSeverity.high,
          typeLabel: 'Crash',
          meta: 'iOS · 12 events',
          people: 18,
          sparkline: const [1, 2, 4, 3, 6, 8],
          lastSeen: '2m ago',
          onTap: () {},
        ),
      );
      await expectLater(
        find.byType(IssueRow),
        matchesGoldenFile('issues_row_1440.png'),
      );
    });

    testWidgets('mobile card 390', (tester) async {
      await _pumpAt(
        tester,
        size: const Size(390, 844),
        child: IssueCard(
          title: 'Rage taps on the تأكيد الطلب button',
          severity: ScoutSeverity.medium,
          typeLabel: 'Friction',
          meta: 'Android · checkout',
          people: 9,
          lastSeen: '5m',
          progress: 0.45,
          onTap: () {},
        ),
      );
      await expectLater(
        find.byType(IssueCard),
        matchesGoldenFile('issues_card_390.png'),
      );
    });
  });

  group('Issue detail / Settings chrome goldens', () {
    testWidgets('detail header chrome desktop', (tester) async {
      await _pumpAt(
        tester,
        size: const Size(1440, 900),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SeverityBadge(severity: ScoutSeverity.high),
            const SizedBox(height: 12),
            Text('POST /api/orders', style: ScoutType.detailH1(color: ScoutTokens.light.ink)),
            const SizedBox(height: 16),
            Row(
              children: [
                ScoutButton(label: 'Mark resolved', onPressed: () {}),
                const SizedBox(width: 8),
                ScoutButton(label: 'Mute', variant: ScoutButtonVariant.secondary, onPressed: () {}),
              ],
            ),
          ],
        ),
      );
      await expectLater(
        find.byType(Scaffold),
        matchesGoldenFile('issue_detail_header_1440.png'),
      );
    });

    testWidgets('detail header chrome mobile', (tester) async {
      await _pumpAt(
        tester,
        size: const Size(390, 844),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SeverityBadge(severity: ScoutSeverity.high),
            const SizedBox(height: 12),
            Text('POST /api/orders', style: ScoutType.detailH1(color: ScoutTokens.light.ink, size: 28, height: 34)),
            const SizedBox(height: 16),
            ScoutButton(label: 'Mark resolved', onPressed: () {}, expanded: true),
            const SizedBox(height: 8),
            ScoutButton(label: 'Mute', variant: ScoutButtonVariant.secondary, onPressed: () {}, expanded: true),
          ],
        ),
      );
      await expectLater(
        find.byType(Scaffold),
        matchesGoldenFile('issue_detail_header_390.png'),
      );
    });

    testWidgets('labs toggle row desktop', (tester) async {
      await _pumpAt(
        tester,
        size: const Size(1440, 900),
        child: Container(
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: ScoutTokens.light.card,
            borderRadius: BorderRadius.circular(ScoutRadii.r24),
            boxShadow: ScoutTokens.light.sh2,
          ),
          child: Row(
            children: [
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Advanced search', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                    Text('Hidden · data kept', style: TextStyle(fontSize: 13.5, color: Color(0xFF5B6178))),
                  ],
                ),
              ),
              ScoutToggle(value: false, onChanged: (_) {}),
            ],
          ),
        ),
      );
      await expectLater(
        find.byType(Scaffold),
        matchesGoldenFile('settings_labs_row_1440.png'),
      );
    });

    testWidgets('labs toggle row mobile', (tester) async {
      await _pumpAt(
        tester,
        size: const Size(390, 844),
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: ScoutTokens.light.card,
            borderRadius: BorderRadius.circular(ScoutRadii.r24),
            boxShadow: ScoutTokens.light.sh2,
          ),
          child: Row(
            children: [
              const Expanded(child: Text('Advanced search', style: TextStyle(fontWeight: FontWeight.w700))),
              ScoutToggle(value: true, onChanged: (_) {}),
            ],
          ),
        ),
      );
      await expectLater(
        find.byType(Scaffold),
        matchesGoldenFile('settings_labs_row_390.png'),
      );
    });
  });

  testWidgets('KPI card problem/healthy/empty goldens', (tester) async {
    await _pumpAt(
      tester,
      size: const Size(1440, 900),
      child: SizedBox(
        height: 180,
        child: Row(
          children: [
            Expanded(
              child: KpiCard(
                id: 'errorRate',
                label: 'Error rate',
                value: '1.2%',
                numericValue: 8,
                sparkline: const [0.5, 0.7, 1.0, 1.2],
                usualLow: 0.4,
                usualHigh: 0.8,
                onTap: () {},
                seeLabel: 'See errors',
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: KpiCard(
                id: 'crashFree',
                label: 'Crash-free',
                value: '99.9%',
                numericValue: 99.9,
                sparkline: const [99.8, 99.9, 99.9, 99.9],
                usualLow: 99.5,
                usualHigh: 100,
                onTap: () {},
              ),
            ),
            const SizedBox(width: 16),
            const Expanded(
              child: KpiCard(
                id: 'sessions',
                label: 'Sessions',
                value: '—',
                numericValue: null,
                empty: true,
                onTap: null,
              ),
            ),
          ],
        ),
      ),
    );
    await expectLater(
      find.byType(Scaffold),
      matchesGoldenFile('kpi_cards_1440.png'),
    );
  });

  testWidgets('attention item arabic title', (tester) async {
    await _pumpAt(
      tester,
      size: const Size(834, 1112),
      child: AttentionItem(
        title: 'Rage taps on تأكيد الطلب',
        severity: ScoutSeverity.high,
        typeLabel: 'Friction',
        meta: 'last 4m',
        onTap: () {},
      ),
    );
    expect(find.textContaining('تأكيد الطلب'), findsOneWidget);
    await expectLater(
      find.byType(AttentionItem),
      matchesGoldenFile('attention_arabic_834.png'),
    );
  });
}
