import 'package:flutter/material.dart';

/// Bento Modern design tokens. Single source for colors, radii, shadows, spacing.
///
/// Prefer these over raw [Color] literals outside `lib/theme/`.
class ScoutTokens {
  const ScoutTokens._({
    required this.bg,
    required this.card,
    required this.soft,
    required this.line,
    required this.ink,
    required this.muted,
    required this.blue,
    required this.blueInk,
    required this.blueTint,
    required this.red,
    required this.redTint,
    required this.redLine,
    required this.green,
    required this.greenTint,
    required this.greenLine,
    required this.amber,
    required this.amberTint,
    required this.amberLine,
    required this.slate,
    required this.slateTint,
    required this.slateLine,
    required this.code,
    required this.codeText,
    required this.brandGradientStart,
    required this.brandGradientEnd,
    required this.sh1,
    required this.sh2,
    required this.sh3,
    required this.focusRingOuter,
    required this.focusRingInner,
  });

  final Color bg;
  final Color card;
  final Color soft;
  final Color line;
  final Color ink;
  final Color muted;
  final Color blue;
  final Color blueInk;
  final Color blueTint;
  final Color red;
  final Color redTint;
  final Color redLine;
  final Color green;
  final Color greenTint;
  final Color greenLine;
  final Color amber;
  final Color amberTint;
  final Color amberLine;
  final Color slate;
  final Color slateTint;
  final Color slateLine;
  final Color code;
  final Color codeText;
  final Color brandGradientStart;
  final Color brandGradientEnd;
  final List<BoxShadow> sh1;
  final List<BoxShadow> sh2;
  final List<BoxShadow> sh3;
  final Color focusRingOuter;
  final Color focusRingInner;

  static const light = ScoutTokens._(
    bg: Color(0xFFEEF0F6),
    card: Color(0xFFFFFFFF),
    soft: Color(0xFFF5F6FA),
    line: Color(0xFFE4E7F0),
    ink: Color(0xFF0F1222),
    muted: Color(0xFF5B6178),
    blue: Color(0xFF1E4DFF),
    blueInk: Color(0xFF1E40D8),
    blueTint: Color(0xFFEAF0FF),
    red: Color(0xFFC2381F),
    redTint: Color(0xFFFFEBE5),
    redLine: Color(0xFFE5482F),
    green: Color(0xFF0E7C4F),
    greenTint: Color(0xFFE2F6EC),
    greenLine: Color(0xFF12A06A),
    amber: Color(0xFF8F5400),
    amberTint: Color(0xFFFFF0D2),
    amberLine: Color(0xFFD98A00),
    slate: Color(0xFF4B5563),
    slateTint: Color(0xFFE4E7EE),
    slateLine: Color(0xFF6B7280),
    code: Color(0xFF0F1222),
    codeText: Color(0xFFE8EBFA),
    brandGradientStart: Color(0xFF1E4DFF),
    brandGradientEnd: Color(0xFF18B6E4),
    sh1: [
      BoxShadow(color: Color(0x0A0F1222), offset: Offset(0, 1), blurRadius: 2),
    ],
    sh2: [
      BoxShadow(color: Color(0x0A0F1222), offset: Offset(0, 1), blurRadius: 2),
      BoxShadow(
        color: Color(0x240F1222),
        offset: Offset(0, 12),
        blurRadius: 32,
        spreadRadius: -16,
      ),
    ],
    sh3: [
      BoxShadow(color: Color(0x0D0F1222), offset: Offset(0, 2), blurRadius: 4),
      BoxShadow(
        color: Color(0x4D1E4DFF),
        offset: Offset(0, 24),
        blurRadius: 48,
        spreadRadius: -20,
      ),
    ],
    focusRingOuter: Color(0xFFFFFFFF),
    focusRingInner: Color(0xFF1E4DFF),
  );

  /// Dark palette (UI-03). Not the default theme mode.
  static const dark = ScoutTokens._(
    bg: Color(0xFF0A0D1A),
    card: Color(0xFF131830),
    soft: Color(0xFF1A2040),
    line: Color(0xFF262C4A),
    ink: Color(0xFFEEF0FA),
    muted: Color(0xFFA3A9C4),
    // Solid fills (white label): keep ≥4.5:1 — lighter #6F93FF fails WCAG on white.
    blue: Color(0xFF2F5BFF),
    blueInk: Color(0xFF8FAAFF),
    blueTint: Color(0xFF1C2757),
    red: Color(0xFFFF8D78),
    redTint: Color(0xFF3A1D24),
    redLine: Color(0xFFFF6B52),
    green: Color(0xFF4FD39C),
    greenTint: Color(0xFF12332A),
    greenLine: Color(0xFF34C48B),
    amber: Color(0xFFF2B450),
    amberTint: Color(0xFF392B12),
    amberLine: Color(0xFFF2B450),
    slate: Color(0xFFB6BDD3),
    slateTint: Color(0xFF252B49),
    slateLine: Color(0xFFB6BDD3),
    code: Color(0xFF0A0D1A),
    codeText: Color(0xFFE8EBFA),
    brandGradientStart: Color(0xFF6F93FF),
    brandGradientEnd: Color(0xFF18B6E4),
    sh1: [
      BoxShadow(color: Color(0x4D000000), offset: Offset(0, 1), blurRadius: 2),
    ],
    sh2: [
      BoxShadow(color: Color(0x4D000000), offset: Offset(0, 1), blurRadius: 2),
      BoxShadow(
        color: Color(0x99000000),
        offset: Offset(0, 12),
        blurRadius: 32,
        spreadRadius: -16,
      ),
    ],
    sh3: [
      BoxShadow(color: Color(0x0D0F1222), offset: Offset(0, 2), blurRadius: 4),
      BoxShadow(
        color: Color(0x596F93FF),
        offset: Offset(0, 24),
        blurRadius: 48,
        spreadRadius: -20,
      ),
    ],
    focusRingOuter: Color(0xFF131830),
    focusRingInner: Color(0xFF6F93FF),
  );

  LinearGradient get brandGradient => LinearGradient(
        begin: const Alignment(-0.5, -1),
        end: const Alignment(0.5, 1),
        colors: [brandGradientStart, brandGradientEnd],
        transform: const GradientRotation(140 * 3.141592653589793 / 180),
      );

  /// 3px card ring + 2px blue = 5px focus halo.
  List<BoxShadow> get focusRing => [
        BoxShadow(color: focusRingOuter, spreadRadius: 3, blurRadius: 0),
        BoxShadow(color: focusRingInner, spreadRadius: 5, blurRadius: 0),
      ];
}

/// Radii from the design system.
abstract final class ScoutRadii {
  static const r8 = 8.0;
  static const r12 = 12.0;
  static const r16 = 16.0;
  static const r24 = 24.0;
  static const pill = 999.0;
}

/// Spacing scale (multiples of 4/8).
abstract final class ScoutSpace {
  static const s4 = 4.0;
  static const s8 = 8.0;
  static const s12 = 12.0;
  static const s16 = 16.0;
  static const s24 = 24.0;
  static const s32 = 32.0;
  static const s48 = 48.0;

  static const cardGap = s16;
  static const cardPadding = s24;
  static const cardPaddingCompact = s16;
  static const pagePadding = s16;
  static const controlHeight = s48;
  static const segmentedInnerHeight = 36.0;
}

/// Screen-width breakpoints for shell layout.
abstract final class ScoutBreakpoints {
  /// Mobile / bottom tab bar.
  static const compact = 600;

  /// Tablet / icon rail (inclusive lower bound via helpers).
  static const medium = 600;

  /// Desktop / full sidebar.
  static const expanded = 1100;
}

bool isCompact(BuildContext context) =>
    MediaQuery.sizeOf(context).width < ScoutBreakpoints.compact;

bool isMedium(BuildContext context) {
  final w = MediaQuery.sizeOf(context).width;
  return w >= ScoutBreakpoints.compact && w <= ScoutBreakpoints.expanded;
}

bool isExpanded(BuildContext context) =>
    MediaQuery.sizeOf(context).width > ScoutBreakpoints.expanded;

/// Motion defaults for hover/press.
abstract final class ScoutMotion {
  static const duration = Duration(milliseconds: 175);
  static const curve = Curves.easeOut;
  static const hoverLift = Offset(0, -2);
}
