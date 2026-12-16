import 'package:flutter/material.dart';

import '../../theme/scout_tokens.dart';
import '../../theme/scout_typography.dart';

class ScoutSegmentOption<T> {
  const ScoutSegmentOption({required this.value, required this.label, this.count, this.countAlert = false});

  final T value;
  final String label;
  final int? count;
  final bool countAlert;
}

/// Pill segmented control (time range / tabs).
class ScoutSegmented<T> extends StatelessWidget {
  const ScoutSegmented({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
    this.compactHeight = false,
  });

  final List<ScoutSegmentOption<T>> options;
  final T? value;
  final ValueChanged<T> onChanged;
  final bool compactHeight;

  @override
  Widget build(BuildContext context) {
    const t = ScoutTokens.light;
    final h = compactHeight || isCompact(context) ? 32.0 : ScoutSpace.segmentedInnerHeight;
    final pad = isCompact(context) ? 12.0 : 16.0;

    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: t.card,
        borderRadius: BorderRadius.circular(ScoutRadii.pill),
        boxShadow: t.sh1,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final opt in options)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: _SegButton(
                label: opt.label,
                count: opt.count,
                countAlert: opt.countAlert,
                selected: value == opt.value,
                height: h,
                padH: pad,
                onTap: () => onChanged(opt.value),
              ),
            ),
        ],
      ),
    );
  }
}

class _SegButton extends StatelessWidget {
  const _SegButton({
    required this.label,
    required this.selected,
    required this.height,
    required this.padH,
    required this.onTap,
    this.count,
    this.countAlert = false,
  });

  final String label;
  final bool selected;
  final double height;
  final double padH;
  final VoidCallback onTap;
  final int? count;
  final bool countAlert;

  @override
  Widget build(BuildContext context) {
    const t = ScoutTokens.light;
    final fg = selected ? t.card : t.ink;
    return Material(
      color: selected ? t.ink : Colors.transparent,
      borderRadius: BorderRadius.circular(ScoutRadii.pill),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(ScoutRadii.pill),
        child: Container(
          height: height,
          padding: EdgeInsets.symmetric(horizontal: padH),
          alignment: Alignment.center,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: ScoutType.uiLabel(color: fg).copyWith(
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                  fontSize: 13,
                ),
              ),
              if (count != null) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                  decoration: BoxDecoration(
                    color: countAlert && !selected
                        ? t.redLine
                        : (selected ? Colors.white.withValues(alpha: 0.2) : t.soft),
                    borderRadius: BorderRadius.circular(ScoutRadii.pill),
                  ),
                  child: Text(
                    '$count',
                    style: ScoutType.mono(
                      color: countAlert && !selected ? Colors.white : fg,
                      size: 12,
                      weight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
