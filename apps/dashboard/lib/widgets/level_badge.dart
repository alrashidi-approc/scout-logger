import 'package:flutter/material.dart';

import '../theme/scout_tokens.dart';
import '../theme/scout_typography.dart';
import 'ui/scout_chip.dart';
import 'ui/severity_badge.dart';

class LevelBadge extends StatelessWidget {
  const LevelBadge({
    super.key,
    required this.type,
    this.level,
    this.compact = false,
    this.transportOnly = false,
  });

  final String type;
  final String? level;
  final bool compact;
  /// Show transport kind (error/crash/network/log) instead of severity level.
  final bool transportOnly;

  @override
  Widget build(BuildContext context) {
    if (transportOnly) {
      final label = switch (type.toLowerCase()) {
        'crash' => 'Crash',
        'network' => compact ? 'Net' : 'Network',
        'session' => compact ? 'Sess' : 'Session',
        'log' => 'Log',
        'span' => 'Span',
        _ => type,
      };
      return ScoutChip(label: label);
    }

    final key = (level ?? type).toLowerCase();
    final severity = parseScoutSeverity(key);
    if (severity != null) {
      final label = switch (key) {
        'crash' || 'crashing' || 'fatal' => 'Crash',
        'network' => 'Network',
        'error' => 'Error',
        'warning' || 'warn' => 'Warn',
        'info' => 'Info',
        'success' || 'ok' => 'Ok',
        'high' => 'High',
        'medium' => 'Medium',
        'low' => 'Low',
        _ => key.isEmpty ? 'Low' : '${key[0].toUpperCase()}${key.substring(1)}',
      };
      return SeverityBadge(severity: severity, label: label);
    }

    return ScoutChip(label: key.toUpperCase());
  }
}

class GuestBadge extends StatelessWidget {
  const GuestBadge({super.key, this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    const t = ScoutTokens.light;
    return Container(
      height: compact ? 20 : 24,
      padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 10),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: t.slateTint,
        borderRadius: BorderRadius.circular(ScoutRadii.pill),
      ),
      child: Text('GUEST', style: ScoutType.pill(color: t.slate).copyWith(fontSize: compact ? 10 : 12.5)),
    );
  }
}

class NetworkFaultBadge extends StatelessWidget {
  const NetworkFaultBadge({super.key, required this.faultClass, required this.label, this.compact = false});

  final String faultClass;
  final String label;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    const t = ScoutTokens.light;
    final (bg, fg, tag) = switch (faultClass) {
      'critical' => (t.redTint, t.red, 'CRITICAL'),
      'user' => (t.blueTint, t.blueInk, 'USER'),
      'auth' => (t.amberTint, t.amber, 'AUTH'),
      'success' => (t.greenTint, t.green, 'OK'),
      _ => (t.slateTint, t.slate, faultClass.toUpperCase()),
    };
    return Container(
      height: compact ? 20 : 24,
      padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 10),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(ScoutRadii.pill),
      ),
      child: Text(
        compact ? tag : '$tag · $label',
        style: ScoutType.pill(color: fg).copyWith(fontSize: compact ? 10 : 12.5),
      ),
    );
  }
}
