import 'package:flutter/material.dart';

import '../../theme/scout_tokens.dart';
import '../../theme/scout_typography.dart';

class CountBadge extends StatelessWidget {
  const CountBadge({super.key, required this.count, this.semanticsLabel});

  final int count;
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    const t = ScoutTokens.light;
    final text = count > 99 ? '99+' : '$count';
    return Semantics(
      label: semanticsLabel ?? text,
      child: Container(
        constraints: const BoxConstraints(minWidth: 20, minHeight: 20),
        padding: const EdgeInsets.symmetric(horizontal: 6),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: t.redLine,
          borderRadius: BorderRadius.circular(ScoutRadii.pill),
        ),
        child: Text(
          text,
          style: ScoutType.pill(color: Colors.white).copyWith(fontSize: 12, height: 1),
        ),
      ),
    );
  }
}
