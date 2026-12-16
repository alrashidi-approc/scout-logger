import 'package:flutter/material.dart';

import '../../theme/scout_tokens.dart';
import '../../theme/scout_typography.dart';
import 'scout_chip.dart';
import 'severity_badge.dart';

class IssueCard extends StatelessWidget {
  const IssueCard({
    super.key,
    required this.title,
    required this.onTap,
    this.severity,
    this.typeLabel,
    this.meta,
    this.people,
    this.lastSeen,
    this.progress,
  });

  final String title;
  final VoidCallback onTap;
  final ScoutSeverity? severity;
  final String? typeLabel;
  final String? meta;
  final int? people;
  final String? lastSeen;
  final double? progress;

  @override
  Widget build(BuildContext context) {
    const t = ScoutTokens.light;
    final fill = switch (severity) {
      ScoutSeverity.high => t.redLine,
      ScoutSeverity.medium => t.amberLine,
      ScoutSeverity.low => t.slateLine,
      null => t.blue,
    };

    return Material(
      color: t.card,
      borderRadius: BorderRadius.circular(ScoutRadii.r24),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(ScoutRadii.r24),
        child: Container(
          padding: const EdgeInsets.all(ScoutSpace.s16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(ScoutRadii.r24),
            boxShadow: t.sh2,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (severity != null) SeverityBadge(severity: severity!),
                  if (typeLabel != null) ...[
                    const SizedBox(width: 8),
                    ScoutChip(label: typeLabel!),
                  ],
                  const Spacer(),
                  if (lastSeen != null)
                    Text(lastSeen!, style: ScoutType.small(color: t.muted)),
                ],
              ),
              const SizedBox(height: ScoutSpace.s8),
              Text(
                title,
                style: ScoutType.bodyL(color: t.ink).copyWith(fontWeight: FontWeight.w700),
              ),
              if (meta != null) ...[
                const SizedBox(height: 4),
                Text(meta!, style: ScoutType.small(color: t.muted)),
              ],
              if (people != null) ...[
                const SizedBox(height: ScoutSpace.s12),
                Row(
                  children: [
                    Text('$people people', style: ScoutType.small(color: t.ink).copyWith(fontWeight: FontWeight.w600)),
                    const SizedBox(width: ScoutSpace.s8),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(ScoutRadii.pill),
                        child: LinearProgressIndicator(
                          value: (progress ?? 0).clamp(0.0, 1.0),
                          minHeight: 8,
                          backgroundColor: t.line,
                          color: fill,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
