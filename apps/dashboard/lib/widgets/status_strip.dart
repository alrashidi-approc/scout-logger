import 'package:flutter/material.dart';

import '../services/api_client.dart';
import 'status_hero.dart';

enum HomeStatusTone { ok, watch, bad }

class HomeStatus {
  const HomeStatus({required this.tone, required this.message, this.empty = false});

  final HomeStatusTone tone;
  final String message;
  final bool empty;

  /// Client-side strip from overview payload only (no S4 detections).
  static HomeStatus fromOverview(
    Map<String, dynamic> d, {
    required double errorsDeltaPct,
    required double eventsDeltaPct,
  }) {
    final crashFree = jsonNum(d['crashFreeRatePct']) ?? 100.0;
    final errorRate = jsonNum(d['errorRatePct']) ?? 0.0;
    final errors = jsonNum(d['errors'] ?? d['errorsToday']) ?? 0.0;
    final events = jsonNum(d['events'] ?? d['eventsToday']) ?? 0.0;
    final newSince = (d['newIssuesSinceLatestRelease'] as num?)?.toInt() ?? 0;
    final release = d['latestRelease']?.toString();

    if (events <= 0) {
      return const HomeStatus(
        tone: HomeStatusTone.ok,
        message: 'Waiting for your first event.',
        empty: true,
      );
    }

    final errorRateUpClearly = _errorRateUpClearly(
      errorRate: errorRate,
      errors: errors,
      events: events,
      errorsDeltaPct: errorsDeltaPct,
      eventsDeltaPct: eventsDeltaPct,
    );

    if (crashFree < 99 || errorRateUpClearly) {
      final parts = <String>[
        if (crashFree < 99) 'crash-free ${crashFree.toStringAsFixed(1)}%',
        if (errorRateUpClearly) 'error rate ${errorRate.toStringAsFixed(1)}% (up vs prior period)',
      ];
      return HomeStatus(tone: HomeStatusTone.bad, message: 'Needs attention — ${parts.join(' · ')}');
    }

    if (newSince > 0) {
      final rel = release == null || release.isEmpty ? 'latest release' : release;
      return HomeStatus(
        tone: HomeStatusTone.watch,
        message: 'Needs a look — $newSince new issue${newSince == 1 ? '' : 's'} since $rel',
      );
    }

    return HomeStatus(
      tone: HomeStatusTone.ok,
      message: 'Healthy — crash-free ${crashFree.toStringAsFixed(1)}%, error rate ${errorRate.toStringAsFixed(1)}%',
    );
  }

  /// Reconstruct prior rate from % deltas; "clear" = ≥ 0.5 pp higher.
  static bool _errorRateUpClearly({
    required double errorRate,
    required double errors,
    required double events,
    required double errorsDeltaPct,
    required double eventsDeltaPct,
  }) {
    if (events <= 0) return false;
    final prevErrors = _previousCount(errors, errorsDeltaPct);
    final prevEvents = _previousCount(events, eventsDeltaPct);
    if (prevEvents <= 0) return errorsDeltaPct >= 25 && errorRate > 0.5;
    final prevRate = prevErrors / prevEvents * 100;
    return errorRate - prevRate >= 0.5;
  }

  static double _previousCount(double current, double deltaPct) {
    final factor = 1 + deltaPct / 100;
    if (factor.abs() < 0.01) return current;
    return current / factor;
  }
}

class StatusStrip extends StatelessWidget {
  const StatusStrip({
    super.key,
    required this.status,
    this.onPrimary,
    this.onSecondary,
    this.primaryLabel,
    this.secondaryLabel,
    this.likelyCause,
  });

  final HomeStatus status;
  final VoidCallback? onPrimary;
  final VoidCallback? onSecondary;
  final String? primaryLabel;
  final String? secondaryLabel;
  final String? likelyCause;

  @override
  Widget build(BuildContext context) {
    final kind = status.empty
        ? StatusHeroKind.empty
        : switch (status.tone) {
            HomeStatusTone.bad || HomeStatusTone.watch => StatusHeroKind.problem,
            HomeStatusTone.ok => StatusHeroKind.healthy,
          };

    final title = switch (kind) {
      StatusHeroKind.problem => status.message.startsWith('Needs')
          ? status.message
          : 'Problems need you now.',
      StatusHeroKind.healthy => 'Everything is running smoothly.',
      StatusHeroKind.empty => 'Waiting for your first event.',
    };
    // Dense hero shows one message line — skip duplicate subtitle when title is the message.
    final subtitle = switch (kind) {
      StatusHeroKind.problem when title == status.message => '',
      StatusHeroKind.empty => status.message,
      _ => status.message,
    };

    return StatusHero(
      kind: kind,
      title: title,
      subtitle: subtitle,
      chipLabel: switch (kind) {
        StatusHeroKind.problem => 'Needs attention',
        StatusHeroKind.healthy => 'Healthy',
        StatusHeroKind.empty => 'Getting started',
      },
      primaryLabel: primaryLabel ??
          (kind == StatusHeroKind.empty
              ? 'Connect your app'
              : kind == StatusHeroKind.problem
                  ? 'Review issues'
                  : null),
      onPrimary: onPrimary,
      secondaryLabel: secondaryLabel,
      onSecondary: onSecondary,
      likelyCause: likelyCause,
    );
  }
}
