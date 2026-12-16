import 'package:flutter/material.dart';

import '../../theme/scout_tokens.dart';
import '../../theme/scout_typography.dart';
import 'scout_chip.dart';
import 'severity_badge.dart';

class AttentionItem extends StatefulWidget {
  const AttentionItem({
    super.key,
    required this.title,
    required this.onTap,
    this.severity,
    this.typeLabel,
    this.meta,
  });

  final String title;
  final VoidCallback onTap;
  final ScoutSeverity? severity;
  final String? typeLabel;
  final String? meta;

  @override
  State<AttentionItem> createState() => _AttentionItemState();
}

class _AttentionItemState extends State<AttentionItem> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    const t = ScoutTokens.light;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: ScoutMotion.duration,
        curve: ScoutMotion.curve,
        margin: const EdgeInsets.only(bottom: ScoutSpace.s8),
        decoration: BoxDecoration(
          color: _hover ? t.card : t.soft,
          borderRadius: BorderRadius.circular(ScoutRadii.r16),
          boxShadow: _hover ? t.sh2 : null,
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: widget.onTap,
            borderRadius: BorderRadius.circular(ScoutRadii.r16),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: ScoutSpace.s16, vertical: ScoutSpace.s12),
              child: Row(
                children: [
                  if (widget.severity != null) ...[
                    SeverityBadge(severity: widget.severity!),
                    const SizedBox(width: ScoutSpace.s8),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.title,
                          style: ScoutType.body(color: t.ink).copyWith(fontWeight: FontWeight.w700),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (widget.meta != null || widget.typeLabel != null)
                          Row(
                            children: [
                              if (widget.typeLabel != null) ...[
                                ScoutChip(label: widget.typeLabel!),
                                const SizedBox(width: 6),
                              ],
                              if (widget.meta != null)
                                Expanded(
                                  child: Text(
                                    widget.meta!,
                                    style: ScoutType.small(color: t.muted),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                            ],
                          ),
                      ],
                    ),
                  ),
                  Icon(Icons.chevron_right_rounded, color: t.muted, size: 18),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
