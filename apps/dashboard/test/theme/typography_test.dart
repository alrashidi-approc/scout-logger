import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/theme/app_theme.dart';
import 'package:scout_dashboard/theme/scout_typography.dart';

void main() {
  testWidgets('TextTheme roles use Bricolage / Figtree with Arabic fallback', (tester) async {
    final theme = AppTheme.light();
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Scaffold(
          body: Builder(
            builder: (context) {
              final tt = Theme.of(context).textTheme;
              return ListView(
                children: [
                  Text('Display', style: tt.displayLarge),
                  Text('Page title', style: tt.displayMedium),
                  Text('KPI 1.2%', style: tt.headlineSmall),
                  Text('Card heading', style: tt.headlineMedium),
                  Text('Body L', style: tt.bodyLarge),
                  Text('Body', style: tt.bodyMedium),
                  Text('Label', style: tt.labelLarge),
                  Text('شاشة تأكيد الطلب', style: tt.bodyMedium),
                ],
              );
            },
          ),
        ),
      ),
    );

    expect(theme.textTheme.displayLarge?.fontFamily, ScoutFonts.display);
    expect(theme.textTheme.displayLarge?.fontFamilyFallback, ScoutFonts.fallback);
    expect(theme.textTheme.bodyMedium?.fontFamily, ScoutFonts.body);
    expect(theme.textTheme.bodyMedium?.fontFamilyFallback, ScoutFonts.fallback);
    expect(find.text('شاشة تأكيد الطلب'), findsOneWidget);
  });
}
