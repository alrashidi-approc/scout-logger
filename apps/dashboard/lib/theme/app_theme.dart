import 'package:flutter/material.dart';

import 'scout_tokens.dart';
import 'scout_typography.dart';

/// Scout dashboard theme — light by default; values come from [ScoutTokens].
class AppTheme {
  // Direct literals (same as ScoutTokens.light) so callers can use `const`.
  static const bg = Color(0xFFEEF0F6);
  static const panel = Color(0xFFFFFFFF);
  static const panelElevated = Color(0xFFF5F6FA);
  static const border = Color(0xFFE4E7F0);
  static const text = Color(0xFF0F1222);
  static const muted = Color(0xFF5B6178);
  static const primary = Color(0xFF1E4DFF);
  static const primarySoft = Color(0x291E4DFF);
  static const error = Color(0xFFC2381F);
  static const warning = Color(0xFF8F5400);
  static const success = Color(0xFF0E7C4F);
  static const info = Color(0xFF1E40D8);
  static const codeBg = Color(0xFFF5F6FA);
  static const codeHeader = Color(0xFFE4E7F0);

  static const surface = bg;
  static const card = panel;

  static ThemeData light() => _build(ScoutTokens.light, Brightness.light);

  static ThemeData dark() => _build(ScoutTokens.dark, Brightness.dark);

  static ThemeData _build(ScoutTokens t, Brightness brightness) {
    final isLight = brightness == Brightness.light;
    final scheme = isLight
        ? ColorScheme.light(
            surface: t.card,
            onSurface: t.ink,
            primary: t.blue,
            onPrimary: Colors.white,
            secondary: t.blueInk,
            error: t.red,
            outline: t.line,
            surfaceContainerHighest: t.soft,
            surfaceContainerHigh: t.soft,
            surfaceContainer: t.card,
            surfaceContainerLow: t.bg,
            surfaceContainerLowest: t.bg,
          )
        : ColorScheme.dark(
            surface: t.card,
            onSurface: t.ink,
            primary: t.blue,
            onPrimary: t.bg,
            secondary: t.blueInk,
            error: t.red,
            outline: t.line,
            surfaceContainerHighest: t.soft,
            surfaceContainerHigh: t.soft,
            surfaceContainer: t.card,
            surfaceContainerLow: t.bg,
            surfaceContainerLowest: t.bg,
          );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      scaffoldBackgroundColor: t.bg,
      canvasColor: t.bg,
      colorScheme: scheme,
      dividerColor: t.line,
      iconTheme: IconThemeData(color: t.muted),
      textTheme: ScoutType.textTheme(t),
      appBarTheme: AppBarTheme(
        backgroundColor: t.card,
        foregroundColor: t.ink,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        shadowColor: Colors.black.withValues(alpha: 0.06),
      ),
      cardTheme: CardThemeData(
        color: t.card,
        elevation: 0,
        shadowColor: Colors.transparent,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(ScoutRadii.r24),
        ),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: t.card,
        indicatorColor: t.blueTint,
        selectedIconTheme: IconThemeData(color: t.blueInk),
        unselectedIconTheme: IconThemeData(color: t.muted),
        selectedLabelTextStyle: TextStyle(
            color: t.blueInk, fontSize: 11, fontWeight: FontWeight.w600),
        unselectedLabelTextStyle: TextStyle(color: t.muted, fontSize: 11),
      ),
      drawerTheme: DrawerThemeData(
        backgroundColor: t.card,
        surfaceTintColor: Colors.transparent,
        scrimColor: t.ink.withValues(alpha: 0.4),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: t.blue,
          foregroundColor: Colors.white,
          elevation: 0,
          padding: const EdgeInsets.symmetric(
              horizontal: ScoutSpace.s24, vertical: ScoutSpace.s12),
          minimumSize: const Size(0, ScoutSpace.controlHeight),
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(ScoutRadii.pill)),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: t.ink,
          side: BorderSide(color: t.line),
          minimumSize: const Size(0, ScoutSpace.controlHeight),
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(ScoutRadii.pill)),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
          style: TextButton.styleFrom(foregroundColor: t.blueInk)),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: t.card,
        hintStyle: TextStyle(color: t.muted),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(ScoutRadii.r8),
          borderSide: BorderSide(color: t.line),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(ScoutRadii.r8),
          borderSide: BorderSide(color: t.line),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(ScoutRadii.r8),
          borderSide: BorderSide(color: t.blue, width: 1.5),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: t.soft,
        side: BorderSide(color: t.line),
        labelStyle:
            TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: t.ink),
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(ScoutRadii.r8)),
        selectedColor: t.blueTint,
        checkmarkColor: t.blue,
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(color: t.blue),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: t.ink,
        contentTextStyle: TextStyle(color: t.card),
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(ScoutRadii.r8)),
        behavior: SnackBarBehavior.floating,
      ),
      tabBarTheme: TabBarThemeData(
        labelColor: t.blue,
        unselectedLabelColor: t.muted,
        indicatorColor: t.blue,
        dividerColor: t.line,
      ),
      dividerTheme: DividerThemeData(color: t.line, thickness: 1),
      listTileTheme: ListTileThemeData(iconColor: t.muted, textColor: t.ink),
    );
  }
}
