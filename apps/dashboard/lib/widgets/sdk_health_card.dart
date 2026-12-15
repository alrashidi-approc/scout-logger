import 'package:flutter/material.dart';

import '../services/api_client.dart';
import '../theme/app_theme.dart';

/// Coverage metrics shown on the SDK data-quality card.
const sdkHealthMetricDefs = <(String pctKey, String countKey, String label)>[
  ('withSessionPct', 'withSession', 'Session ID'),
  ('withInstallPct', 'withInstall', 'Install ID'),
  ('withScreenTrailPct', 'withScreenTrail', 'Screen trail'),
  ('withNavigationTypePct', 'withNavigationType', 'Nav type'),
];

/// Interprets overview/settings `sdkHealth` without changing the API.
abstract final class SdkHealthInsight {
  static const notReportedLabel = 'Not reported by this SDK version';
  static const lowPctThreshold = 80.0;
  static const minSampleForLow = 20;

  static int total(Map<String, dynamic> health) => (jsonNum(health['total']) ?? 0).round();

  static double? pctOf(Map<String, dynamic> health, String pctKey) {
    if (!health.containsKey(pctKey) || health[pctKey] == null) return null;
    return jsonNum(health[pctKey]);
  }

  /// All coverage fields missing, denominator 0, or stub zeros (rollup / old SDK).
  static bool isUnreported(Map<String, dynamic> health) {
    if (health.isEmpty) return true;
    final t = total(health);
    if (t == 0) return true;

    final pcts = [
      for (final m in sdkHealthMetricDefs) pctOf(health, m.$1),
    ];
    if (pcts.every((p) => p == null)) return true;
    if (pcts.every((p) => (p ?? 0) == 0)) {
      final counts = [
        for (final m in sdkHealthMetricDefs) (jsonNum(health[m.$2]) ?? 0).round(),
      ];
      // Rollup stub returns total > 0 with every coverage count still 0.
      if (counts.every((c) => c == 0)) return true;
    }
    return false;
  }

  static bool metricUnreported(Map<String, dynamic> health, String pctKey) {
    if (isUnreported(health)) return true;
    return pctOf(health, pctKey) == null;
  }

  /// Real low coverage with enough events — for the Home chip only.
  static bool hasActionableLowQuality(Map<String, dynamic> health) {
    if (isUnreported(health)) return false;
    if (total(health) < minSampleForLow) return false;
    for (final m in sdkHealthMetricDefs) {
      final pct = pctOf(health, m.$1);
      if (pct != null && pct < lowPctThreshold) return true;
    }
    return false;
  }

  static String? lowestMetricSummary(Map<String, dynamic> health) {
    if (!hasActionableLowQuality(health)) return null;
    (String, double)? worst;
    for (final m in sdkHealthMetricDefs) {
      final pct = pctOf(health, m.$1);
      if (pct == null) continue;
      if (worst == null || pct < worst.$2) worst = (m.$3, pct);
    }
    if (worst == null) return null;
    return '${worst.$1} ${worst.$2.toStringAsFixed(0)}%';
  }
}

class SdkHealthCard extends StatelessWidget {
  const SdkHealthCard({super.key, required this.health, this.onOpenSettings});

  final Map<String, dynamic> health;
  final VoidCallback? onOpenSettings;

  @override
  Widget build(BuildContext context) {
    if (health.isEmpty) return const SizedBox.shrink();

    final hints = health['hints'] is List ? [for (final h in health['hints'] as List) '$h'] : <String>[];
    final byLevel = health['byLevel'] is Map ? Map<String, dynamic>.from(health['byLevel'] as Map) : <String, dynamic>{};
    final unreported = SdkHealthInsight.isUnreported(health);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Expanded(
              child: Text('SDK data quality', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
            ),
            if (onOpenSettings != null) TextButton(onPressed: onOpenSettings, child: const Text('Settings')),
          ]),
          const SizedBox(height: 6),
          Text(
            unreported
                ? 'Coverage fields were not reported for this period (older SDK or rollup-only stats).'
                : 'How complete mobile events are in the last period.',
            style: const TextStyle(color: AppTheme.muted, fontSize: 13),
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final m in sdkHealthMetricDefs) _metric(health, m.$3, m.$1),
            ],
          ),
          if (byLevel.isNotEmpty) ...[
            const SizedBox(height: 16),
            const Text('Events by level', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final e in byLevel.entries)
                  Chip(
                    label: Text('${e.key.toUpperCase()} · ${e.value}'),
                    visualDensity: VisualDensity.compact,
                  ),
              ],
            ),
          ],
          if (hints.isNotEmpty && !unreported) ...[
            const SizedBox(height: 16),
            for (final hint in hints)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Icon(Icons.lightbulb_outline, size: 16, color: AppTheme.warning),
                  const SizedBox(width: 8),
                  Expanded(child: Text(hint, style: const TextStyle(fontSize: 13, color: AppTheme.muted))),
                ]),
              ),
          ],
        ]),
      ),
    );
  }

  Widget _metric(Map<String, dynamic> health, String label, String pctKey) {
    if (SdkHealthInsight.metricUnreported(health, pctKey)) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: AppTheme.muted.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: AppTheme.muted.withValues(alpha: 0.25)),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: const TextStyle(fontSize: 11, color: AppTheme.muted, fontWeight: FontWeight.w600)),
          const SizedBox(height: 2),
          const Text(
            SdkHealthInsight.notReportedLabel,
            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 11, color: AppTheme.muted),
          ),
        ]),
      );
    }

    final v = SdkHealthInsight.pctOf(health, pctKey) ?? 0;
    final color = v >= 80 ? AppTheme.success : v >= 50 ? AppTheme.warning : AppTheme.error;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.2)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: const TextStyle(fontSize: 11, color: AppTheme.muted, fontWeight: FontWeight.w600)),
        Text('${v.toStringAsFixed(1)}%', style: TextStyle(fontWeight: FontWeight.w800, color: color)),
      ]),
    );
  }
}

/// Compact Home warning — only when coverage is really low with enough samples.
class SdkHealthChip extends StatelessWidget {
  const SdkHealthChip({super.key, required this.health, this.onOpenSettings});

  final Map<String, dynamic> health;
  final VoidCallback? onOpenSettings;

  @override
  Widget build(BuildContext context) {
    if (!SdkHealthInsight.hasActionableLowQuality(health)) return const SizedBox.shrink();
    final summary = SdkHealthInsight.lowestMetricSummary(health) ?? 'SDK data quality';

    return Align(
      alignment: Alignment.centerLeft,
      child: ActionChip(
        avatar: const Icon(Icons.warning_amber_outlined, size: 16, color: AppTheme.warning),
        label: Text('SDK quality low · $summary', style: const TextStyle(fontSize: 12)),
        onPressed: onOpenSettings,
        tooltip: 'Open Settings → Capture for full SDK data quality',
      ),
    );
  }
}
