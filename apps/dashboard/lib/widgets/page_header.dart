import 'dart:async';

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../theme/scout_tokens.dart';
import '../theme/scout_typography.dart';
import '../utils/date_range.dart';
import '../utils/screen_load.dart';
import 'page_placeholder.dart';
export 'page_placeholder.dart' show PlaceholderLayout, ScoutAnimatedPlaceholder, ScoutRefreshShimmer, ScoutBootstrapView;
import 'period_picker.dart';
import 'ui/scout_button.dart';

class PageHeader extends StatelessWidget {
  const PageHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.period,
    this.onPeriodTap,
    this.actions,
  });

  final String title;
  final String? subtitle;
  final PeriodFilter? period;
  final VoidCallback? onPeriodTap;
  final List<Widget>? actions;

  @override
  Widget build(BuildContext context) {
    final compact = isCompact(context);
    // Shell top bar already owns the period control on compact — a second
    // chip here stacks into a third sticky header and steals scroll space.
    final showPeriod = period != null && !compact;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: TextStyle(fontSize: compact ? 20 : 26, fontWeight: FontWeight.w800, color: AppTheme.text)),
        if (subtitle != null || showPeriod) ...[
          const SizedBox(height: 6),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 6,
            children: [
              if (subtitle != null) Text(subtitle!, style: TextStyle(color: AppTheme.muted, fontSize: compact ? 12 : 13)),
              if (showPeriod) PeriodChip(period: period!, onTap: onPeriodTap),
            ],
          ),
        ],
        if (actions != null && actions!.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(spacing: 4, runSpacing: 4, children: actions!),
        ],
      ],
    );
  }
}

/// Short reason for the failed-load panel (status / timeout — not vague "Transport failure").
String formatLoadError(Object error, {String? endpoint}) {
  if (error is ScreenLoadTimeout) {
    final path = endpoint == null || endpoint.isEmpty ? '' : ' ($endpoint)';
    return 'Server is slow for this period — try a shorter range$path';
  }
  if (error is TimeoutException) {
    return 'Server is slow for this period — try a shorter range';
  }
  if (error is ApiException) {
    final msg = error.toString();
    if (error.statusCode == 422 && msg.toLowerCase().contains('narrow')) {
      return 'Period too large — try 3 days';
    }
    return msg;
  }
  final raw = error.toString().replaceFirst(RegExp(r'^Exception:\s*'), '').trim();
  if (raw.startsWith('Instance of')) {
    return 'Unexpected error (code X)';
  }
  final status = RegExp(r'(?:API|HTTP)\s+(\d{3})').firstMatch(raw);
  if (status != null) {
    final code = status.group(1)!;
    final detail = raw.replaceFirst(RegExp(r'^(?:API|HTTP)\s+\d{3}\s*[:·]?\s*'), '').trim();
    if (detail.isEmpty || detail.toLowerCase().contains('transport')) {
      return 'HTTP $code';
    }
    return 'HTTP $code · $detail';
  }
  if (raw.toLowerCase().contains('timeout') || raw.toLowerCase().contains('timed out')) {
    return 'Server is slow for this period — try a shorter range';
  }
  if (raw.toLowerCase().contains('socket') ||
      raw.toLowerCase().contains('connection') ||
      raw.toLowerCase().contains('failed host') ||
      raw.toLowerCase().contains('network is unreachable')) {
    return 'Network error';
  }
  if (raw.toLowerCase().contains('transport failure')) {
    return 'Network error';
  }
  return raw.isEmpty ? 'Unknown error' : raw;
}

/// Standard loading / error / content switch for scrollable screens.
class AsyncScreenBody extends StatelessWidget {
  const AsyncScreenBody({
    super.key,
    required this.loading,
    this.refreshing = false,
    this.error,
    required this.onRetry,
    required this.builder,
    this.empty,
    this.placeholderLayout = PlaceholderLayout.list,
  });

  final bool loading;
  final bool refreshing;
  final Object? error;
  final VoidCallback onRetry;
  final WidgetBuilder builder;
  final Widget? empty;
  final PlaceholderLayout placeholderLayout;

  @override
  Widget build(BuildContext context) {
    if (loading) return ScoutAnimatedPlaceholder(layout: placeholderLayout);
    if (error != null && !refreshing) {
      return ErrorPanel(message: formatLoadError(error!), onRetry: onRetry);
    }
    if (empty != null && !refreshing) return empty!;

    return Stack(
      children: [
        builder(context),
        if (refreshing)
          Positioned.fill(
            child: ColoredBox(
              color: AppTheme.bg.withValues(alpha: 0.92),
              child: ScoutRefreshShimmer(layout: placeholderLayout),
            ),
          ),
      ],
    );
  }
}

class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.icon, required this.title, this.subtitle, this.action});

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    const t = ScoutTokens.light;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 260),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 72,
            height: 72,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: t.blueTint,
              borderRadius: BorderRadius.circular(ScoutRadii.r24),
            ),
            child: Icon(icon, size: 44, color: t.blueInk),
          ),
          const SizedBox(height: ScoutSpace.s16),
          Text(
            title,
            textAlign: TextAlign.center,
            style: ScoutType.cardHeading(color: t.ink).copyWith(fontSize: 22, height: 28 / 22),
          ),
          if (subtitle != null) ...[
            const SizedBox(height: ScoutSpace.s8),
            Text(
              subtitle!,
              textAlign: TextAlign.center,
              style: ScoutType.uiLabel(color: t.muted).copyWith(fontWeight: FontWeight.w500, height: 22 / 14),
            ),
          ],
          if (action != null) ...[const SizedBox(height: ScoutSpace.s16), action!],
        ]),
      ),
    );
  }
}

class ErrorPanel extends StatelessWidget {
  const ErrorPanel({super.key, required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    const t = ScoutTokens.light;
    return Center(
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: ScoutSpace.s24),
        padding: const EdgeInsets.all(ScoutSpace.s24),
        decoration: BoxDecoration(
          color: t.card,
          borderRadius: BorderRadius.circular(ScoutRadii.r24),
          boxShadow: t.sh2,
        ),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Container(
            width: 48,
            height: 48,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: t.redTint, borderRadius: BorderRadius.circular(ScoutRadii.r16)),
            child: Icon(Icons.error_outline_rounded, color: t.red, size: 28),
          ),
          const SizedBox(height: ScoutSpace.s12),
          Text(
            "Couldn't load this page",
            textAlign: TextAlign.center,
            style: ScoutType.bodyL(color: t.ink).copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: ScoutSpace.s8),
          Text(message, textAlign: TextAlign.center, style: ScoutType.small(color: t.muted)),
          const SizedBox(height: ScoutSpace.s16),
          ScoutButton(label: 'Retry', icon: Icons.refresh_rounded, onPressed: onRetry),
        ]),
      ),
    );
  }
}

class LoadingView extends StatelessWidget {
  const LoadingView({super.key, this.layout = PlaceholderLayout.generic, this.refreshing = false});

  final PlaceholderLayout layout;
  final bool refreshing;

  @override
  Widget build(BuildContext context) =>
      refreshing ? ScoutRefreshShimmer(layout: layout) : ScoutAnimatedPlaceholder(layout: layout);
}
