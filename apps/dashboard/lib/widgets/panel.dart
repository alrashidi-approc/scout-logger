import 'package:flutter/material.dart';

import '../theme/scout_tokens.dart';
import '../theme/scout_typography.dart';

/// Hide empty or single-value breakdown panels by default.
bool shouldAutoHidePanel(int itemCount, {bool hideSingleValue = true}) {
  if (itemCount <= 0) return true;
  if (hideSingleValue && itemCount == 1) return true;
  return false;
}

class DashboardPanel extends StatelessWidget {
  const DashboardPanel({
    super.key,
    this.title,
    this.subtitle,
    required this.child,
    this.trailing,
    this.padding,
    this.margin,
    this.hide = false,
  });

  final String? title;
  final String? subtitle;
  final Widget child;
  final Widget? trailing;
  final EdgeInsets? padding;
  final EdgeInsets? margin;

  /// When true, renders nothing (used for auto-hide empty/single-value panels).
  final bool hide;

  @override
  Widget build(BuildContext context) {
    if (hide) return const SizedBox.shrink();
    const t = ScoutTokens.light;
    final compact = isCompact(context);
    final pad = padding ?? EdgeInsets.all(compact ? ScoutSpace.cardPaddingCompact : ScoutSpace.cardPadding);

    return Container(
      margin: margin,
      decoration: BoxDecoration(
        color: t.card,
        borderRadius: BorderRadius.circular(ScoutRadii.r24),
        boxShadow: t.sh2,
      ),
      child: Padding(
        padding: pad,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (title != null) ...[
            if (compact && trailing != null)
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text(title!, style: ScoutType.cardHeading(color: t.ink)),
                if (subtitle != null) ...[
                  const SizedBox(height: 4),
                  Text(subtitle!, style: ScoutType.small(color: t.muted)),
                ],
                const SizedBox(height: 8),
                trailing!,
              ])
            else
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(title!, style: ScoutType.cardHeading(color: t.ink)),
                    if (subtitle != null) ...[
                      const SizedBox(height: 4),
                      Text(subtitle!, style: ScoutType.small(color: t.muted)),
                    ],
                  ]),
                ),
                if (trailing != null) trailing!,
              ]),
            const SizedBox(height: ScoutSpace.s12),
          ],
          child,
        ]),
      ),
    );
  }
}

/// Small control: "N hidden empty widgets" with optional reveal.
class HiddenWidgetsHint extends StatelessWidget {
  const HiddenWidgetsHint({
    super.key,
    required this.count,
    required this.revealed,
    required this.onToggle,
  });

  final int count;
  final bool revealed;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    if (count <= 0) return const SizedBox.shrink();
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton(
        onPressed: onToggle,
        child: Text(revealed ? 'Hide empty widgets again' : '$count hidden empty widgets'),
      ),
    );
  }
}
