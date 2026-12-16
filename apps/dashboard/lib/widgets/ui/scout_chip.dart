import 'package:flutter/material.dart';

import '../../theme/scout_tokens.dart';
import '../../theme/scout_typography.dart';

/// Compact type chip (Crash / Network / Error / Slow).
class ScoutChip extends StatelessWidget {
  const ScoutChip({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    const t = ScoutTokens.light;
    return Container(
      height: 20,
      padding: const EdgeInsets.symmetric(horizontal: ScoutSpace.s8),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: t.soft,
        borderRadius: BorderRadius.circular(ScoutRadii.pill),
      ),
      child: Text(label, style: ScoutType.small(color: t.slate).copyWith(fontSize: 12, fontWeight: FontWeight.w600, height: 1)),
    );
  }
}
