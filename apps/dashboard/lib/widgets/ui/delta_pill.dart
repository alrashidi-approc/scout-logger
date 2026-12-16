import 'package:flutter/material.dart';

import '../../theme/scout_tokens.dart';
import '../../theme/scout_typography.dart';

enum DeltaTone { bad, ok, warn, neutral }

class DeltaPill extends StatelessWidget {
  const DeltaPill({super.key, required this.label, required this.tone});

  final String label;
  final DeltaTone tone;

  @override
  Widget build(BuildContext context) {
    const t = ScoutTokens.light;
    final (bg, fg, icon) = switch (tone) {
      DeltaTone.bad => (t.redTint, t.red, Icons.north_east_rounded),
      DeltaTone.ok => (t.greenTint, t.green, Icons.check_circle_rounded),
      DeltaTone.warn => (t.amberTint, t.amber, Icons.warning_amber_rounded),
      DeltaTone.neutral => (t.slateTint, t.slate, Icons.schedule_rounded),
    };

    return Semantics(
      label: label,
      child: Container(
        height: 24,
        padding: const EdgeInsets.symmetric(horizontal: ScoutSpace.s8),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(ScoutRadii.pill),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 12, color: fg),
            const SizedBox(width: 4),
            Text(label, style: ScoutType.pill(color: fg)),
          ],
        ),
      ),
    );
  }
}
