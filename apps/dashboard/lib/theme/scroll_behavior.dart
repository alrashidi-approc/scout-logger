import 'package:flutter/material.dart';

/// Light viewport on web — no default grey overscroll / html bleed-through.
class ScoutScrollBehavior extends MaterialScrollBehavior {
  const ScoutScrollBehavior();

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) =>
      child;

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) {
    return const ClampingScrollPhysics();
  }
}

extension ScoutTheme on ThemeData {
  /// Keeps canvas/scaffold aligned with the active color scheme (light or dark).
  ThemeData withScoutDefaults() {
    final surface = colorScheme.surface;
    final low = colorScheme.surfaceContainerLow;
    return copyWith(
      canvasColor: scaffoldBackgroundColor,
      colorScheme: colorScheme.copyWith(
        surface: surface,
        surfaceContainerHighest: surface,
        surfaceContainerHigh: surface,
        surfaceContainer: surface,
        surfaceContainerLow: low,
        surfaceContainerLowest: low,
      ),
    );
  }
}
