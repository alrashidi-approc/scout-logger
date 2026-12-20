import 'package:flutter/material.dart';

import '../services/api_client.dart';
import '../theme/app_theme.dart';

class CriticalScreensSettings extends StatefulWidget {
  const CriticalScreensSettings({super.key, required this.projectId});
  final String projectId;

  @override
  State<CriticalScreensSettings> createState() => _CriticalScreensSettingsState();
}

class _CriticalScreensSettingsState extends State<CriticalScreensSettings> {
  final _api = ScoutApi();
  List<Map<String, dynamic>> _screens = [];
  List<Map<String, dynamic>> _suggestions = [];
  Set<String> _selected = {};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final catalog = await _api.fetchScreens(widget.projectId);
      final selected = await _api.fetchCriticalScreens(widget.projectId);
      if (!mounted) return;
      setState(() {
        _screens = [
          for (final s in (catalog['screens'] as List? ?? const [])) Map<String, dynamic>.from(s as Map),
        ];
        _suggestions = [
          for (final s in (catalog['suggestions'] as List? ?? const [])) Map<String, dynamic>.from(s as Map),
        ];
        _selected = selected.toSet();
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Padding(padding: EdgeInsets.all(16), child: CircularProgressIndicator());
    return CriticalScreensPanel(
      screens: _screens,
      selected: _selected,
      suggestions: _suggestions,
      onSave: (keys) async {
        await _api.saveCriticalScreens(widget.projectId, keys.toList());
        await _load();
      },
      onMerge: (keep, alias) async {
        await _api.mergeScreens(widget.projectId, keep: keep, alias: alias);
        await _load();
      },
      onUnmerge: (alias) async {
        await _api.unmergeScreen(widget.projectId, alias);
        await _load();
      },
    );
  }
}

class CriticalScreensPanel extends StatefulWidget {
  const CriticalScreensPanel({
    super.key,
    required this.screens,
    required this.selected,
    required this.suggestions,
    required this.onSave,
    required this.onMerge,
    required this.onUnmerge,
  });

  final List<Map<String, dynamic>> screens;
  final Set<String> selected;
  final List<Map<String, dynamic>> suggestions;
  final ValueChanged<Set<String>> onSave;
  final void Function(String keep, String alias) onMerge;
  final ValueChanged<String> onUnmerge;

  @override
  State<CriticalScreensPanel> createState() => _CriticalScreensPanelState();
}

class _CriticalScreensPanelState extends State<CriticalScreensPanel> {
  late Set<String> _selected = {...widget.selected};

  @override
  void didUpdateWidget(covariant CriticalScreensPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected) _selected = {...widget.selected};
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('The tool never decides this for you', style: TextStyle(color: AppTheme.muted)),
        const SizedBox(height: 12),
        for (final s in widget.screens)
          if (s['aliasOf'] == null)
            CheckboxListTile(
              dense: true,
              value: _selected.contains('${s['canonicalKey']}'),
              title: Text('${s['displayName'] ?? s['canonicalKey']}'),
              subtitle: Text(
                '${s['canonicalKey']} · ${s['sessions'] ?? 0} sessions · ${s['lastSeen'] ?? ''}',
                style: const TextStyle(fontSize: 12, color: AppTheme.muted),
              ),
              onChanged: (v) {
                setState(() {
                  final key = '${s['canonicalKey']}';
                  if (v == true) {
                    _selected.add(key);
                  } else {
                    _selected.remove(key);
                  }
                });
              },
            ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: FilledButton(
            onPressed: () => widget.onSave({..._selected}),
            child: const Text('Save critical screens'),
          ),
        ),
        if (widget.suggestions.isNotEmpty) ...[
          const SizedBox(height: 16),
          const Text('Merge suggestions', style: TextStyle(fontWeight: FontWeight.w700)),
          for (final sug in widget.suggestions)
            ListTile(
              dense: true,
              title: Text('${sug['label'] ?? '${sug['a']} ↔ ${sug['b']}'}'),
              trailing: Wrap(
                children: [
                  TextButton(
                    onPressed: () => widget.onMerge('${sug['a']}', '${sug['b']}'),
                    child: const Text('Confirm'),
                  ),
                  TextButton(
                    onPressed: () {},
                    child: const Text('Dismiss'),
                  ),
                ],
              ),
            ),
        ],
      ],
    );
  }
}
