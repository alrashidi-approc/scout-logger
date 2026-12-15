import 'package:flutter/material.dart';

import '../services/api_client.dart';
import '../theme/app_theme.dart';

enum HomeStatusTone { ok, watch, bad }

class HomeStatus {
  const HomeStatus({required this.tone, required this.message});

  final HomeStatusTone tone;
  final String message;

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
  const StatusStrip({super.key, required this.status});

  final HomeStatus status;

  @override
  Widget build(BuildContext context) {
    final (color, icon) = switch (status.tone) {
      HomeStatusTone.ok => (AppTheme.success, Icons.check_circle_outline),
      HomeStatusTone.watch => (AppTheme.warning, Icons.warning_amber_outlined),
      HomeStatusTone.bad => (AppTheme.error, Icons.error_outline),
    };

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 20, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              status.message,
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: color, height: 1.35),
            ),
          ),
        ],
      ),
    );
  }
}
