import 'package:flutter/material.dart';

import '../theme/scout_tokens.dart';
import '../theme/scout_typography.dart';
import 'ui/scout_button.dart';

enum StatusHeroKind { problem, healthy, empty }

class StatusHero extends StatelessWidget {
  const StatusHero({
    super.key,
    required this.kind,
    required this.title,
    required this.subtitle,
    this.chipLabel,
    this.primaryLabel,
    this.onPrimary,
    this.secondaryLabel,
    this.onSecondary,
    this.likelyCause,
  });

  final StatusHeroKind kind;
  final String title;
  final String subtitle;
  final String? chipLabel;
  final String? primaryLabel;
  final VoidCallback? onPrimary;
  final String? secondaryLabel;
  final VoidCallback? onSecondary;
  final String? likelyCause;

  /// Tall marketing hero only for empty/onboarding; ops states stay dense.
  bool get _dense => kind != StatusHeroKind.empty;

  Color get _dotColor => switch (kind) {
        StatusHeroKind.problem => const Color(0xFFFF8D78),
        StatusHeroKind.healthy => const Color(0xFF4FD39C),
        StatusHeroKind.empty => const Color(0xFF8FAAFF),
      };

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(_dense ? ScoutRadii.r16 : ScoutRadii.r24),
      child: Stack(
        children: [
          Positioned.fill(child: _MeshBackground(kind: kind, dense: _dense)),
          Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(_dense ? ScoutRadii.r16 : ScoutRadii.r24),
              border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
            ),
            child: _dense ? _buildDense(context) : _buildTall(context),
          ),
        ],
      ),
    );
  }

  Widget _chip() {
    if (chipLabel == null) return const SizedBox.shrink();
    return Container(
      height: _dense ? 28 : 32,
      padding: const EdgeInsets.symmetric(horizontal: ScoutSpace.s12),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(ScoutRadii.pill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: _dotColor, shape: BoxShape.circle),
          ),
          const SizedBox(width: 8),
          Text(chipLabel!, style: ScoutType.uiLabel(color: Colors.white)),
        ],
      ),
    );
  }

  Widget _buildDense(BuildContext context) {
    final compact = isCompact(context);
    final showSub = subtitle.isNotEmpty && subtitle != title;

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? ScoutSpace.s12 : ScoutSpace.s16,
        vertical: ScoutSpace.s12,
      ),
      child: compact
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (chipLabel != null) ...[_chip(), const SizedBox(width: ScoutSpace.s8)],
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            style: ScoutType.cardHeading(color: Colors.white),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (showSub) ...[
                            const SizedBox(height: 2),
                            Text(
                              subtitle,
                              style: ScoutType.small(color: Colors.white.withValues(alpha: 0.9)),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
                if (primaryLabel != null || secondaryLabel != null || likelyCause != null) ...[
                  const SizedBox(height: ScoutSpace.s8),
                  _actions(expanded: true),
                ],
              ],
            )
          : Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (chipLabel != null) ...[_chip(), const SizedBox(width: ScoutSpace.s12)],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        style: ScoutType.cardHeading(color: Colors.white),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (showSub) ...[
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
                          style: ScoutType.small(color: Colors.white.withValues(alpha: 0.9)),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ],
                  ),
                ),
                if (primaryLabel != null || secondaryLabel != null || likelyCause != null) ...[
                  const SizedBox(width: ScoutSpace.s12),
                  _actions(expanded: false),
                ],
              ],
            ),
    );
  }

  Widget _buildTall(BuildContext context) {
    final compact = isCompact(context);
    final medium = isMedium(context);
    final displaySize = compact ? 34.0 : medium ? 44.0 : 52.0;
    final displayHeight = compact ? 38.0 : medium ? 48.0 : 56.0;
    final padH = compact ? ScoutSpace.s24 : ScoutSpace.s32;

    return Padding(
      padding: EdgeInsets.symmetric(horizontal: padH, vertical: ScoutSpace.s24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (chipLabel != null) _chip(),
          const SizedBox(height: ScoutSpace.s16),
          Text(
            title,
            style: ScoutType.display(
              color: Colors.white,
              size: displaySize,
              height: displayHeight,
            ),
          ),
          if (subtitle.isNotEmpty) ...[
            const SizedBox(height: ScoutSpace.s8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: Text(
                subtitle,
                style: ScoutType.bodyL(color: Colors.white.withValues(alpha: 0.94)),
              ),
            ),
          ],
          const SizedBox(height: ScoutSpace.s16),
          _actions(expanded: compact),
        ],
      ),
    );
  }

  Widget _actions({required bool expanded}) {
    return Wrap(
      spacing: ScoutSpace.s8,
      runSpacing: ScoutSpace.s8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (primaryLabel != null)
          SizedBox(
            width: expanded ? double.infinity : null,
            child: ScoutButton(
              label: primaryLabel!,
              variant: ScoutButtonVariant.onHero,
              onPressed: onPrimary,
              expanded: expanded,
            ),
          ),
        if (secondaryLabel != null)
          SizedBox(
            width: expanded ? double.infinity : null,
            child: ScoutButton(
              label: secondaryLabel!,
              variant: ScoutButtonVariant.ghost,
              onPressed: onSecondary,
              expanded: expanded,
            ),
          ),
        if (likelyCause != null)
          Container(
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: ScoutSpace.s12),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(ScoutRadii.pill),
              border: Border.all(color: Colors.white.withValues(alpha: 0.28)),
            ),
            child: Text(
              'Likely cause: $likelyCause',
              style: ScoutType.small(color: Colors.white).copyWith(fontSize: 13.5),
            ),
          ),
      ],
    );
  }
}

class _MeshBackground extends StatelessWidget {
  const _MeshBackground({required this.kind, this.dense = false});

  final StatusHeroKind kind;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final (base, blobA, blobB, blobC) = switch (kind) {
      StatusHeroKind.problem => (
          const [Color(0xFF1637C4), Color(0xFF1C46E0), Color(0xFF2457F0)],
          const Color(0x8C24C8DE),
          const Color(0x61FF8C6E),
          const Color(0x8C4678FF),
        ),
      StatusHeroKind.healthy => (
          const [Color(0xFF0E4A6B), Color(0xFF0F5E7D), Color(0xFF12786F)],
          const Color(0x8C3CDCAA),
          const Color(0x663CDCAA),
          const Color(0x5534C48B),
        ),
      StatusHeroKind.empty => (
          const [Color(0xFF1B2447), Color(0xFF232E5C), Color(0xFF2A3A78)],
          const Color(0x737896FF),
          const Color(0x557896FF),
          const Color(0x447896FF),
        ),
    };

    final scale = dense ? 0.55 : 1.0;

    return Stack(
      fit: StackFit.expand,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              transform: const GradientRotation(120 * 3.141592653589793 / 180),
              colors: base,
              stops: const [0, 0.55, 1],
            ),
          ),
        ),
        Align(
          alignment: const Alignment(1.1, 0.9),
          child: Container(
            width: 280 * scale,
            height: 220 * scale,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(colors: [blobA, blobA.withValues(alpha: 0)]),
            ),
          ),
        ),
        Align(
          alignment: const Alignment(1.05, -0.7),
          child: Container(
            width: 220 * scale,
            height: 180 * scale,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(colors: [blobB, blobB.withValues(alpha: 0)]),
            ),
          ),
        ),
        Align(
          alignment: const Alignment(0.7, 1.1),
          child: Container(
            width: 200 * scale,
            height: 160 * scale,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(colors: [blobC, blobC.withValues(alpha: 0)]),
            ),
          ),
        ),
      ],
    );
  }
}
