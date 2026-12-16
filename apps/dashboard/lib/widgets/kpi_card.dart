import 'package:flutter/material.dart';

import '../theme/scout_tokens.dart';
import '../theme/scout_typography.dart';
import '../utils/kpi_context.dart';
import 'ui/delta_pill.dart';
import 'ui/icon_chip.dart';
import 'ui/sparkline.dart';

/// Home KPI with value, sparkline, delta, meaning, and optional "See …" link.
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
    this.sparkline,
    this.usualLow,
    this.usualHigh,
    this.seeLabel,
    this.unit,
    this.empty = false,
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
  final List<double>? sparkline;
  final double? usualLow;
  final double? usualHigh;
  final String? seeLabel;
  final String? unit;
  final bool empty;

  @override
  Widget build(BuildContext context) {
    const t = ScoutTokens.light;
    final meaning = kpiMeaning(id: id, value: numericValue, delta: delta);
    final tone = empty ? KpiTone.neutral : meaning.tone;
    final (stroke, tintEnd, chipBg, chipFg) = switch (tone) {
      KpiTone.bad => (t.redLine, t.redTint, t.redTint, t.red),
      KpiTone.good => (t.greenLine, t.greenTint, t.greenTint, t.green),
      KpiTone.watch => (t.amberLine, t.amberTint, t.amberTint, t.amber),
      KpiTone.neutral => (t.slateLine, t.card, t.slateTint, t.slate),
    };

    final deltaLabel = empty ? 'Waiting' : formatKpiDelta(delta, unit: deltaUnit);
    final deltaTone = empty
        ? DeltaTone.neutral
        : deltaLabel == null
            ? DeltaTone.neutral
            : () {
                final d = delta ?? 0;
                final up = d >= 0;
                final good = deltaGoodWhenDown ? !up : up;
                if (d == 0) return DeltaTone.neutral;
                return good ? DeltaTone.ok : DeltaTone.bad;
              }();

    final soWhat = empty ? 'no data yet' : (hint ?? meaning.soWhat);
    final link = empty ? 'Connect SDK' : (seeLabel ?? 'See details');

    Widget card = AnimatedContainer(
      duration: ScoutMotion.duration,
      curve: ScoutMotion.curve,
      padding: const EdgeInsets.all(ScoutSpace.s16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(ScoutRadii.r24),
        boxShadow: t.sh2,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          transform: const GradientRotation(165 * 3.141592653589793 / 180),
          colors: tone == KpiTone.bad
              ? [t.card, Color.lerp(t.card, tintEnd, 0.55)!]
              : tone == KpiTone.good
                  ? [t.card, Color.lerp(t.card, tintEnd, 0.45)!]
                  : [t.card, t.card],
          stops: const [0.45, 1],
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              if (icon != null)
                IconChip(icon: icon!, foreground: chipFg, background: chipBg)
              else
                const SizedBox(width: 32, height: 32),
              const SizedBox(width: ScoutSpace.s8),
              Expanded(
                child: Text(
                  label,
                  style: ScoutType.uiLabel(color: t.muted).copyWith(height: 32 / 14),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: ScoutSpace.s8),
          SizedBox(
            height: 40,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Flexible(
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: empty ? '—' : value,
                          style: ScoutType.kpiNumber(color: t.ink),
                        ),
                        if (unit != null && !empty)
                          TextSpan(text: ' $unit', style: ScoutType.kpiUnit(color: t.muted)),
                      ],
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: ScoutSpace.s8),
                Sparkline(
                  values: sparkline ?? const [],
                  stroke: stroke,
                  usualLow: usualLow,
                  usualHigh: usualHigh,
                  empty: empty || sparkline == null || sparkline!.length < 2,
                ),
              ],
            ),
          ),
          const SizedBox(height: ScoutSpace.s8),
          Row(
            children: [
              DeltaPill(
                label: deltaLabel ?? 'no previous data (period too new)',
                tone: deltaTone,
              ),
              const SizedBox(width: ScoutSpace.s8),
              Expanded(
                child: Text(
                  soWhat,
                  style: ScoutType.small(color: t.muted),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          if (onTap != null) ...[
            const SizedBox(height: ScoutSpace.s8),
            Row(
              children: [
                Text(
                  link,
                  style: ScoutType.small(color: t.blueInk).copyWith(fontSize: 13.5, fontWeight: FontWeight.w700),
                ),
                const SizedBox(width: 4),
                Icon(Icons.arrow_forward_rounded, size: 13, color: t.blueInk),
              ],
            ),
          ],
        ],
      ),
    );

    if (onTap != null) {
      card = Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(ScoutRadii.r24),
          child: card,
        ),
      );
    }

    final semantics = Semantics(
      button: onTap != null,
      label: [
        label,
        empty ? 'no data' : value,
        if (deltaLabel != null) deltaLabel,
        soWhat,
        if (onTap != null) link,
      ].join(', '),
      child: card,
    );

    final tip = tooltip;
    if (tip == null || tip.isEmpty) return semantics;
    return Tooltip(message: tip, child: semantics);
  }
}
