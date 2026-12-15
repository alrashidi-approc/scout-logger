import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../utils/kpi_context.dart';

/// Home KPI with value, delta vs prior, usual/target, meaning color, and so-what.
class KpiCard extends StatelessWidget {
  const KpiCard({
    super.key,
    required this.id,
    required this.label,
    required this.value,
    required this.numericValue,
    this.icon,
    this.onTap,
    this.tooltip,
    this.delta,
    this.deltaUnit = KpiDeltaUnit.percent,
    this.deltaGoodWhenDown = false,
    this.hint,
  });

  final String id;
  final String label;
  final String value;
  final num? numericValue;
  final IconData? icon;
  final VoidCallback? onTap;
  final String? tooltip;
  final double? delta;
  final KpiDeltaUnit deltaUnit;
  final bool deltaGoodWhenDown;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final meaning = kpiMeaning(id: id, value: numericValue, delta: delta);
    final accent = meaning.color;
    final deltaLabel = formatKpiDelta(delta, unit: deltaUnit);

    Widget card = Container(
      decoration: BoxDecoration(
        color: AppTheme.panel,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: accent.withValues(alpha: 0.22)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                if (icon != null) ...[
                  Icon(icon, color: accent, size: 14),
                  const SizedBox(width: 6),
                ],
                Expanded(
                  child: Text(
                    label,
                    style: const TextStyle(color: AppTheme.muted, fontSize: 11, fontWeight: FontWeight.w500, height: 1.2),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                _DeltaChip(label: deltaLabel, delta: delta, goodWhenDown: deltaGoodWhenDown),
              ],
            ),
            const SizedBox(height: 5),
            Text(
              value,
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: accent, height: 1),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 4),
            Text(
              meaning.usual,
              style: const TextStyle(fontSize: 10, color: AppTheme.muted, height: 1.2),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            if (meaning.soWhat.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                meaning.soWhat,
                style: TextStyle(fontSize: 10, color: accent.withValues(alpha: 0.9), fontWeight: FontWeight.w600, height: 1.25),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ],
            if (hint != null) ...[
              const SizedBox(height: 2),
              Text(hint!, style: const TextStyle(fontSize: 10, color: AppTheme.muted), maxLines: 1, overflow: TextOverflow.ellipsis),
            ],
          ],
        ),
      ),
    );

    if (onTap != null) {
      card = Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          hoverColor: accent.withValues(alpha: 0.06),
          child: card,
        ),
      );
    }
    final tip = tooltip;
    if (tip == null || tip.isEmpty) return card;
    return Tooltip(message: tip, child: card);
  }
}

class _DeltaChip extends StatelessWidget {
  const _DeltaChip({required this.label, required this.delta, required this.goodWhenDown});

  final String? label;
  final double? delta;
  final bool goodWhenDown;

  @override
  Widget build(BuildContext context) {
    if (label == null) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
        decoration: BoxDecoration(color: AppTheme.muted.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(5)),
        child: const Text('no comparison yet', style: TextStyle(fontSize: 9, fontWeight: FontWeight.w600, color: AppTheme.muted)),
      );
    }
    final d = delta ?? 0;
    final up = d >= 0;
    final good = goodWhenDown ? !up : up;
    final color = d == 0 ? AppTheme.muted : (good ? AppTheme.success : AppTheme.error);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(5)),
      child: Text(label!, style: TextStyle(fontSize: 9, fontWeight: FontWeight.w700, color: color)),
    );
  }
}
