import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

class PrivacyDefaultsBanner extends StatelessWidget {
  const PrivacyDefaultsBanner({
    super.key,
    required this.networkLogScope,
    required this.captureSuccessBodies,
    required this.successEvents,
    this.onSwitch,
  });

  final String networkLogScope;
  final bool captureSuccessBodies;
  final int successEvents;
  final VoidCallback? onSwitch;

  bool get _noisy => networkLogScope == 'all' || captureSuccessBodies;

  @override
  Widget build(BuildContext context) {
    if (!_noisy) return const SizedBox.shrink();
    return Card(
      color: AppTheme.warning.withValues(alpha: 0.08),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Privacy and volume cost', style: TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          Text(
            'This project logs $networkLogScope network calls'
            '${captureSuccessBodies ? ' and success bodies' : ''}. '
            'About $successEvents success events were stored. '
            'Healthy-call counts can come from later aggregates.',
            style: const TextStyle(fontSize: 13, color: AppTheme.muted),
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: onSwitch,
            child: const Text('Switch to privacy defaults'),
          ),
        ]),
      ),
    );
  }
}
