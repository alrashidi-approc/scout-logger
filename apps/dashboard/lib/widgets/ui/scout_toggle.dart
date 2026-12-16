import 'package:flutter/material.dart';

import '../../theme/scout_tokens.dart';
import '../../theme/scout_typography.dart';

class ScoutToggle extends StatelessWidget {
  const ScoutToggle({
    super.key,
    required this.value,
    required this.onChanged,
    this.visibleLabel = true,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final bool visibleLabel;

  @override
  Widget build(BuildContext context) {
    const t = ScoutTokens.light;
    return Semantics(
      toggled: value,
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onChanged == null ? null : () => onChanged!(!value),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (visibleLabel) ...[
              Icon(
                value ? Icons.visibility_rounded : Icons.visibility_off_rounded,
                size: 16,
                color: value ? t.green : t.muted,
              ),
              const SizedBox(width: 6),
              Text(
                value ? 'Visible' : 'Hidden · data kept',
                style: ScoutType.small(color: value ? t.green : t.muted),
              ),
              const SizedBox(width: ScoutSpace.s12),
            ],
            AnimatedContainer(
              duration: ScoutMotion.duration,
              curve: ScoutMotion.curve,
              width: 52,
              height: 32,
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: value ? t.blue : const Color(0xFFC8CCDA),
                borderRadius: BorderRadius.circular(ScoutRadii.pill),
              ),
              alignment: value ? Alignment.centerRight : Alignment.centerLeft,
              child: Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(ScoutRadii.pill),
                  boxShadow: const [
                    BoxShadow(color: Color(0x330F1222), offset: Offset(0, 1), blurRadius: 2),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
