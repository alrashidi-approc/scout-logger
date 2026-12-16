import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/theme/app_theme.dart';
import 'package:scout_dashboard/theme/scout_tokens.dart';

import 'contrast_helper.dart';

void _assertTextPairs(ScoutTokens t) {
  final pairs = <(Color, Color, String)>[
    (t.ink, t.card, 'ink/card'),
    (t.muted, t.card, 'muted/card'),
    (t.muted, t.bg, 'muted/bg'),
    (t.muted, t.soft, 'muted/soft'),
    (Colors.white, t.blue, 'white/blue'),
    (t.blueInk, t.card, 'blueInk/card'),
    (t.blueInk, t.blueTint, 'blueInk/blueTint'),
    (t.red, t.redTint, 'red/redTint'),
    (t.green, t.greenTint, 'green/greenTint'),
    (t.amber, t.amberTint, 'amber/amberTint'),
    (t.slate, t.slateTint, 'slate/slateTint'),
    (t.codeText, t.code, 'codeText/code'),
  ];
  for (final (fg, bg, name) in pairs) {
    expect(contrastRatio(fg, bg), greaterThanOrEqualTo(4.5), reason: name);
  }
}

void main() {
  test('light token text pairs ≥ 4.5:1', () => _assertTextPairs(ScoutTokens.light));

  test('dark token text pairs ≥ 4.5:1', () => _assertTextPairs(ScoutTokens.dark));

  test('non-text UI ≥ 3:1 (light)', () {
    const t = ScoutTokens.light;
    expect(contrastRatio(t.redLine, t.card), greaterThanOrEqualTo(3.0));
    expect(contrastRatio(t.blue, t.card), greaterThanOrEqualTo(3.0));
    expect(contrastRatio(t.focusRingInner, t.card), greaterThanOrEqualTo(3.0));
  });

  test('AppTheme.light canvas + card radius', () {
    final theme = AppTheme.light();
    expect(theme.scaffoldBackgroundColor, ScoutTokens.light.bg);
    final shape = theme.cardTheme.shape! as RoundedRectangleBorder;
    expect(shape.borderRadius, BorderRadius.circular(ScoutRadii.r24));
    expect(shape.side.style, BorderStyle.none);
  });

  test('legacy AppTheme aliases removed', () {
    // Compile-time cleanup: these symbols must not exist on AppTheme.
    // Runtime check: primary is the new blue, not the old purple.
    expect(AppTheme.primary, const Color(0xFF1E4DFF));
    expect(AppTheme.primary, isNot(const Color(0xFF7C3AED)));
  });
}
