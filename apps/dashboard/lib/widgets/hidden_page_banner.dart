import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../theme/app_theme.dart';

/// Shown when a deep link opens a page that Labs currently hides from nav/hubs.
class HiddenPageBanner extends StatelessWidget {
  const HiddenPageBanner({super.key, required this.projectId});

  final String projectId;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppTheme.warning.withValues(alpha: 0.12),
      child: ListTile(
        dense: true,
        leading: const Icon(Icons.visibility_off_outlined, size: 20, color: AppTheme.warning),
        title: const Text('This page is hidden — show it in Labs'),
        subtitle: const Text('Settings → Labs → Show … again'),
        trailing: TextButton(
          onPressed: () => context.go('/p/$projectId/settings?tab=labs'),
          child: const Text('Labs'),
        ),
      ),
    );
  }
}
