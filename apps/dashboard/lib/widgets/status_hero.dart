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

  @override
  Widget build(BuildContext context) {
    final compact = isCompact(context);
    final medium = isMedium(context);
    final displaySize = compact ? 34.0 : medium ? 44.0 : 52.0;
    final displayHeight = compact ? 38.0 : medium ? 48.0 : 56.0;
    final padH = compact ? ScoutSpace.s24 : ScoutSpace.s32;

    return ClipRRect(
      borderRadius: BorderRadius.circular(ScoutRadii.r24),
      child: Stack(
        children: [
          Positioned.fill(child: _MeshBackground(kind: kind)),
          Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(ScoutRadii.r24),
              border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
            ),
            padding: EdgeInsets.symmetric(horizontal: padH, vertical: ScoutSpace.s24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (chipLabel != null)
                  Container(
                    height: 32,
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
                          decoration: BoxDecoration(
                            color: switch (kind) {
                              StatusHeroKind.problem => const Color(0xFFFF8D78),
                              StatusHeroKind.healthy => const Color(0xFF4FD39C),
                              StatusHeroKind.empty => const Color(0xFF8FAAFF),
                            },
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          chipLabel!,
                          style: ScoutType.uiLabel(color: Colors.white),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: ScoutSpace.s16),
                Text(
                  title,
                  style: ScoutType.display(
                    color: Colors.white,
                    size: displaySize,
                    height: displayHeight,
                  ),
                ),
                const SizedBox(height: ScoutSpace.s8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 640),
                  child: Text(
                    subtitle,
                    style: ScoutType.bodyL(color: Colors.white.withValues(alpha: 0.94)),
                  ),
                ),
                const SizedBox(height: ScoutSpace.s16),
                Wrap(
                  spacing: ScoutSpace.s8,
                  runSpacing: ScoutSpace.s8,
                  children: [
                    if (primaryLabel != null)
                      SizedBox(
                        width: compact ? double.infinity : null,
                        child: ScoutButton(
                          label: primaryLabel!,
                          variant: ScoutButtonVariant.onHero,
                          onPressed: onPrimary,
                          expanded: compact,
                        ),
                      ),
                    if (secondaryLabel != null)
                      SizedBox(
                        width: compact ? double.infinity : null,
                        child: ScoutButton(
                          label: secondaryLabel!,
                          variant: ScoutButtonVariant.ghost,
                          onPressed: onSecondary,
                          expanded: compact,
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
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MeshBackground extends StatelessWidget {
  const _MeshBackground({required this.kind});

  final StatusHeroKind kind;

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
            width: 280,
            height: 220,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(colors: [blobA, blobA.withValues(alpha: 0)]),
            ),
          ),
        ),
        Align(
          alignment: const Alignment(1.05, -0.7),
          child: Container(
            width: 220,
            height: 180,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(colors: [blobB, blobB.withValues(alpha: 0)]),
            ),
          ),
        ),
        Align(
          alignment: const Alignment(0.7, 1.1),
          child: Container(
            width: 200,
            height: 160,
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
