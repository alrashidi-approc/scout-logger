import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

/// Hub chrome: horizontal tabs driven by `?tab=` on the current path.
class TabHub extends StatelessWidget {
  const TabHub({
    super.key,
    required this.tabs,
    required this.builder,
    this.defaultTab,
  });

  /// Stable tab ids used in the URL (`?tab=`).
  final List<({String id, String label})> tabs;
  final Widget Function(BuildContext context, String tabId) builder;
  final String? defaultTab;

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
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Row(
              children: [
                for (var i = 0; i < tabs.length; i++) ...[
                  if (i > 0) const SizedBox(width: 8),
                  ChoiceChip(
                    label: Text(tabs[i].label),
                    selected: selected == tabs[i].id,
                    onSelected: (_) => _select(context, tabs[i].id),
                  ),
                ],
              ],
            ),
          ),
        ),
        const Divider(height: 1),
        Expanded(child: builder(context, selected)),
      ],
    );
  }
}
