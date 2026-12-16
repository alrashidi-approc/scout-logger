import 'package:flutter/material.dart';

import '../../theme/scout_tokens.dart';
import '../../theme/scout_typography.dart';
import 'scout_chip.dart';
import 'severity_badge.dart';
import 'sparkline.dart';

class IssueRow extends StatelessWidget {
  const IssueRow({
    super.key,
    required this.title,
    required this.onTap,
    this.severity,
    this.typeLabel,
    this.meta,
    this.people,
    this.sparkline,
    this.lastSeen,
    this.showSparkline = true,
  });

  final String title;
  final VoidCallback onTap;
  final ScoutSeverity? severity;
  final String? typeLabel;
  final String? meta;
  final int? people;
  final List<double>? sparkline;
  final String? lastSeen;
  final bool showSparkline;

  @override
  Widget build(BuildContext context) {
    const t = ScoutTokens.light;
    final stroke = switch (severity) {
      ScoutSeverity.high => t.redLine,
      ScoutSeverity.medium => t.amberLine,
      ScoutSeverity.low => t.slateLine,
      null => t.slateLine,
    };

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(ScoutRadii.r16),
        hoverColor: t.soft,
        child: Container(
          constraints: const BoxConstraints(minHeight: 80),
          padding: const EdgeInsets.symmetric(vertical: ScoutSpace.s12),
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: Color(0xFFE4E7F0))),
          ),
          child: Row(
            children: [
              SizedBox(
                width: 112,
                child: severity == null
                    ? const SizedBox.shrink()
                    : SeverityBadge(severity: severity!),
              ),
              const SizedBox(width: ScoutSpace.s16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: ScoutType.body(color: t.ink).copyWith(fontWeight: FontWeight.w700),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textDirection: TextDirection.ltr,
                    ),
                    if (meta != null || typeLabel != null) ...[
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          if (typeLabel != null) ...[
                            ScoutChip(label: typeLabel!),
                            const SizedBox(width: 8),
                          ],
                          if (meta != null)
                            Expanded(
                              child: Text(
                                meta!,
                                style: ScoutType.small(color: t.muted),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              SizedBox(
                width: 96,
                child: people == null
                    ? const SizedBox.shrink()
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('$people', style: ScoutType.cardHeading(color: t.ink).copyWith(fontSize: 20, height: 1)),
                          Text('people', style: ScoutType.small(color: t.muted).copyWith(fontSize: 12)),
                        ],
                      ),
              ),
              if (showSparkline) ...[
                const SizedBox(width: ScoutSpace.s16),
                SizedBox(
                  width: 112,
                  child: Sparkline(
                    values: sparkline ?? const [],
                    stroke: stroke,
                    width: 112,
                    height: 32,
                    empty: sparkline == null || sparkline!.length < 2,
                  ),
                ),
              ],
              SizedBox(
                width: 120,
                child: Text(
                  lastSeen ?? '',
                  style: ScoutType.mono(color: t.muted, size: 13.5),
                  textAlign: TextAlign.end,
                ),
              ),
              const SizedBox(
                width: 24,
                child: Icon(Icons.chevron_right_rounded, size: 20, color: Color(0xFF5B6178)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
