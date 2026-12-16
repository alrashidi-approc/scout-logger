import 'package:flutter/material.dart';

import '../../theme/scout_tokens.dart';

enum IconChipSize { sm, md, lg }

class IconChip extends StatelessWidget {
  const IconChip({
    super.key,
    required this.icon,
    required this.foreground,
    required this.background,
    this.size = IconChipSize.sm,
  });

  final IconData icon;
  final Color foreground;
  final Color background;
  final IconChipSize size;

  @override
  Widget build(BuildContext context) {
    final (dim, radius, iconSize) = switch (size) {
      IconChipSize.sm => (32.0, ScoutRadii.r12, 16.0),
      IconChipSize.md => (40.0, ScoutRadii.r16, 20.0),
      IconChipSize.lg => (48.0, ScoutRadii.r16, 24.0),
    };

    return Container(
      width: dim,
      height: dim,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(radius),
      ),
      child: Icon(icon, size: iconSize, color: foreground),
    );
  }
}
