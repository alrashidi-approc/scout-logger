import 'package:flutter/material.dart';

import 'scout_tokens.dart';

/// Font family names registered in `pubspec.yaml`.
abstract final class ScoutFonts {
  static const display = 'BricolageGrotesque';
  static const body = 'Figtree';
  static const mono = 'GeistMono';
  static const arabic = 'NotoSansArabic';
  static const fallback = [arabic];
}

/// Type scale from the Bento Modern design system.
abstract final class ScoutType {
  static TextStyle display({required Color color, double size = 52, double height = 56}) =>
      TextStyle(
        fontFamily: ScoutFonts.display,
        fontFamilyFallback: ScoutFonts.fallback,
        fontWeight: FontWeight.w700,
        fontSize: size,
        height: height / size,
        letterSpacing: -2.08 * (size / 52),
        color: color,
      );

  static TextStyle pageTitle({required Color color, double size = 32, double height = 40}) =>
      TextStyle(
        fontFamily: ScoutFonts.display,
        fontFamilyFallback: ScoutFonts.fallback,
        fontWeight: FontWeight.w700,
        fontSize: size,
        height: height / size,
        letterSpacing: -1.12 * (size / 32),
        color: color,
      );

  static TextStyle kpiNumber({required Color color}) => TextStyle(
        fontFamily: ScoutFonts.display,
        fontFamilyFallback: ScoutFonts.fallback,
        fontWeight: FontWeight.w700,
        fontSize: 36,
        height: 40 / 36,
        letterSpacing: -1.62,
        color: color,
      );

  static TextStyle kpiUnit({required Color color}) => TextStyle(
        fontFamily: ScoutFonts.body,
        fontFamilyFallback: ScoutFonts.fallback,
        fontWeight: FontWeight.w600,
        fontSize: 18,
        height: 40 / 18,
        color: color,
      );

  static TextStyle detailH1({required Color color, double size = 36, double height = 44}) =>
      TextStyle(
        fontFamily: ScoutFonts.display,
        fontFamilyFallback: ScoutFonts.fallback,
        fontWeight: FontWeight.w700,
        fontSize: size,
        height: height / size,
        letterSpacing: -1.44 * (size / 36),
        color: color,
      );

  static TextStyle cardHeading({required Color color}) => TextStyle(
        fontFamily: ScoutFonts.display,
        fontFamilyFallback: ScoutFonts.fallback,
        fontWeight: FontWeight.w700,
        fontSize: 20,
        height: 24 / 20,
        letterSpacing: -0.6,
        color: color,
      );

  static TextStyle bodyL({required Color color}) => TextStyle(
        fontFamily: ScoutFonts.body,
        fontFamilyFallback: ScoutFonts.fallback,
        fontWeight: FontWeight.w500,
        fontSize: 16,
        height: 24 / 16,
        color: color,
      );

  static TextStyle body({required Color color}) => TextStyle(
        fontFamily: ScoutFonts.body,
        fontFamilyFallback: ScoutFonts.fallback,
        fontWeight: FontWeight.w500,
        fontSize: 15,
        height: 24 / 15,
        color: color,
      );

  static TextStyle uiLabel({required Color color}) => TextStyle(
        fontFamily: ScoutFonts.body,
        fontFamilyFallback: ScoutFonts.fallback,
        fontWeight: FontWeight.w600,
        fontSize: 14,
        height: 20 / 14,
        color: color,
      );

  static TextStyle small({required Color color}) => TextStyle(
        fontFamily: ScoutFonts.body,
        fontFamilyFallback: ScoutFonts.fallback,
        fontWeight: FontWeight.w500,
        fontSize: 13,
        height: 20 / 13,
        color: color,
      );

  static TextStyle pill({required Color color}) => TextStyle(
        fontFamily: ScoutFonts.body,
        fontFamilyFallback: ScoutFonts.fallback,
        fontWeight: FontWeight.w700,
        fontSize: 12.5,
        height: 24 / 12.5,
        color: color,
      );

  static TextStyle tableHeader({required Color color}) => TextStyle(
        fontFamily: ScoutFonts.body,
        fontFamilyFallback: ScoutFonts.fallback,
        fontWeight: FontWeight.w700,
        fontSize: 12,
        height: 16 / 12,
        letterSpacing: 0.72,
        color: color,
      );

  static TextStyle mono({
    required Color color,
    double size = 13,
    FontWeight weight = FontWeight.w500,
  }) =>
      TextStyle(
        fontFamily: ScoutFonts.mono,
        fontFamilyFallback: ScoutFonts.fallback,
        fontWeight: weight,
        fontSize: size,
        height: 1.4,
        color: color,
      );

  static TextStyle chartAxis({required Color color}) => TextStyle(
        fontFamily: ScoutFonts.mono,
        fontFamilyFallback: ScoutFonts.fallback,
        fontWeight: FontWeight.w400,
        fontSize: 10.5,
        height: 1.2,
        color: color,
      );

  static TextTheme textTheme(ScoutTokens t) => TextTheme(
        displayLarge: display(color: t.ink),
        displayMedium: pageTitle(color: t.ink),
        displaySmall: detailH1(color: t.ink),
        headlineMedium: cardHeading(color: t.ink),
        headlineSmall: kpiNumber(color: t.ink),
        titleLarge: pageTitle(color: t.ink, size: 28, height: 32),
        titleMedium: uiLabel(color: t.ink),
        titleSmall: small(color: t.ink),
        bodyLarge: bodyL(color: t.ink),
        bodyMedium: body(color: t.ink),
        bodySmall: small(color: t.muted),
        labelLarge: uiLabel(color: t.ink),
        labelMedium: small(color: t.muted),
        labelSmall: pill(color: t.ink),
      );
}
