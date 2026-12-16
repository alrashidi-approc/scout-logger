import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../theme/scout_tokens.dart';
import 'ui/scout_segmented.dart';

/// Hub chrome: horizontal tabs driven by `?tab=` on the current path.
class TabHub extends StatelessWidget {
  const TabHub({
    super.key,
    required this.tabs,
    required this.builder,
    this.defaultTab,
    this.counts,
    this.alertTabIds = const {},
  });

  /// Stable tab ids used in the URL (`?tab=`).
  final List<({String id, String label})> tabs;
  final Widget Function(BuildContext context, String tabId) builder;
  final String? defaultTab;
  final Map<String, int>? counts;
  final Set<String> alertTabIds;

  String _resolveTab(BuildContext context) {
    final q = GoRouterState.of(context).uri.queryParameters['tab'];
    final fallback = defaultTab ?? tabs.first.id;
    if (q == null || q.isEmpty) return fallback;
    for (final t in tabs) {
      if (t.id == q) return t.id;
    }
    return fallback;
  }

  void _select(BuildContext context, String id) {
    final uri = GoRouterState.of(context).uri;
    final q = Map<String, String>.from(uri.queryParameters);
    q['tab'] = id;
    context.go(uri.replace(queryParameters: q).toString());
  }

  @override
  Widget build(BuildContext context) {
    final selected = _resolveTab(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color: Theme.of(context).scaffoldBackgroundColor,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(ScoutSpace.s16, ScoutSpace.s8, ScoutSpace.s16, 0),
            child: ScoutSegmented<String>(
              value: selected,
              options: [
                for (final t in tabs)
                  ScoutSegmentOption(
                    value: t.id,
                    label: t.label,
                    count: counts?[t.id],
                    countAlert: alertTabIds.contains(t.id),
                  ),
              ],
              onChanged: (id) => _select(context, id),
            ),
          ),
        ),
        const SizedBox(height: ScoutSpace.s8),
        Expanded(child: builder(context, selected)),
      ],
    );
  }
}
