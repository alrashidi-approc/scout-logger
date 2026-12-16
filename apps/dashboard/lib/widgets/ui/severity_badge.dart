import 'package:flutter/material.dart';

import '../../theme/scout_tokens.dart';
import '../../theme/scout_typography.dart';

enum ScoutSeverity { high, medium, low }

ScoutSeverity? parseScoutSeverity(String? raw) {
  final key = (raw ?? '').toLowerCase();
  return switch (key) {
    'high' || 'critical' || 'crash' || 'crashing' || 'fatal' || 'error' => ScoutSeverity.high,
    'medium' || 'warning' || 'warn' || 'network' => ScoutSeverity.medium,
    'low' || 'info' || 'success' || 'ok' => ScoutSeverity.low,
    _ => null,
  };
}

class SeverityBadge extends StatelessWidget {
  const SeverityBadge({super.key, required this.severity, this.label});

  final ScoutSeverity severity;
  final String? label;

  @override
  Widget build(BuildContext context) {
    const t = ScoutTokens.light;
    final (bg, fg, icon, text) = switch (severity) {
      ScoutSeverity.high => (t.redTint, t.red, Icons.keyboard_double_arrow_up_rounded, 'High'),
      ScoutSeverity.medium => (t.amberTint, t.amber, Icons.remove_rounded, 'Medium'),
      ScoutSeverity.low => (t.slateTint, t.slate, Icons.south_east_rounded, 'Low'),
    };

    return Semantics(
      label: label ?? text,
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
            Text(label ?? text, style: ScoutType.pill(color: fg)),
          ],
        ),
      ),
    );
  }
}
