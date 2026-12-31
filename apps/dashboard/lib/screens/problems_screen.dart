import 'package:flutter/material.dart';

import '../services/api_client.dart';
import '../services/dashboard_log_service.dart';
import '../utils/labels.dart';
import '../theme/app_theme.dart';
import '../utils/responsive.dart';
import '../utils/screen_load.dart';
import '../widgets/page_header.dart';

const problemLabelChoices = [
  ('real', 'Useful'),
  ('false_alarm', 'Not useful'),
  ('not_actionable', 'Not actionable'),
  ('duplicate', 'Duplicate'),
];

const _proxyPatterns = {'repeat_request', 'screen_bounce'};

class ProblemLabelBar extends StatelessWidget {
  const ProblemLabelBar({super.key, required this.onLabel, this.selected});

  final ValueChanged<String> onLabel;
  final String? selected;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Shadow mode — detections stay on this list. Nothing is sent.',
          style: TextStyle(fontSize: 12, color: AppTheme.muted),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final choice in problemLabelChoices)
              selected == choice.$1
                  ? FilledButton(onPressed: () => onLabel(choice.$1), child: Text(choice.$2))
                  : OutlinedButton(
                      onPressed: () => onLabel(choice.$1),
                      child: Text(choice.$2),
                    ),
          ],
        ),
      ],
    );
  }
}

class ProblemsScreen extends StatefulWidget {
  const ProblemsScreen({super.key, required this.projectId, this.api});

  final String projectId;
  final ScoutApi? api;

  @override
  State<ProblemsScreen> createState() => _ProblemsScreenState();
}

class _ProblemsScreenState extends State<ProblemsScreen> {
  late final _api = widget.api ?? ScoutApi();
  List<Map<String, dynamic>> _problems = [];
  List<Map<String, dynamic>> _patterns = [];
  bool _loading = true;
  bool _refreshing = false;
  bool _hasData = false;
  Object? _error;
  int _tab = 0;
  bool _unlabeledOnly = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => beginScreenLoad(
          hasData: _hasData,
          apply: ({required loading, required refreshing, error}) {
            _loading = loading;
            _refreshing = refreshing;
            _error = error;
          },
        ));
    try {
      final problems = await _api.fetchProblems(widget.projectId);
      List<Map<String, dynamic>> patterns = const [];
      try {
        patterns = await _api.fetchPatterns(widget.projectId);
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _problems = problems;
        _patterns = patterns;
        _hasData = true;
        _loading = false;
        _refreshing = false;
      });
    } catch (e) {
      DashboardLogService.record(projectId: widget.projectId, message: formatLoadError(e));
      if (mounted) {
        setState(() {
          _error = e;
          _loading = false;
          _refreshing = false;
        });
      }
    }
  }

  Future<void> _label(String id, String label) async {
    try {
      await _api.labelProblem(widget.projectId, id, label);
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(formatLoadError(e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: pageInsets(context, top: pagePad(context)),
          child: PageHeader(
            title: Labels.detectionsLabs.label,
            subtitle: 'Shadow detections for labelling. Alerts stay off.',
            actions: [IconButton(onPressed: _load, icon: const Icon(Icons.refresh))],
          ),
        ),
        Padding(
          padding: pageInsets(context),
          child: Wrap(
            spacing: 8,
            children: [
              ChoiceChip(label: const Text('Findings'), selected: _tab == 0, onSelected: (_) => setState(() => _tab = 0)),
              ChoiceChip(label: const Text('Patterns'), selected: _tab == 1, onSelected: (_) => setState(() => _tab = 1)),
              if (_tab == 0)
                FilterChip(
                  label: const Text('Unlabeled'),
                  selected: _unlabeledOnly,
                  onSelected: (v) => setState(() => _unlabeledOnly = v),
                ),
            ],
          ),
        ),
        Expanded(
          child: AsyncScreenBody(
            loading: _loading,
            refreshing: _refreshing,
            error: _error,
            onRetry: _load,
            placeholderLayout: PlaceholderLayout.issues,
            builder: (context) => RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: pageInsets(context, top: 12, bottom: pagePad(context)),
                children: [
                  const Text(
                    'Shadow mode — detections stay on this list. Nothing is sent.',
                    style: TextStyle(fontSize: 12, color: AppTheme.muted),
                  ),
                  const SizedBox(height: 16),
                  if (_tab == 1) ..._patternTiles() else ..._findingTiles(context),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  List<Widget> _findingTiles(BuildContext context) {
    final labeled = _problems.where((p) => (p['label']?.toString() ?? '').isNotEmpty).length;
    final visible = [
      for (final p in _problems)
        if (!_unlabeledOnly || (p['label']?.toString() ?? '').isEmpty) p,
    ];
    if (_problems.isEmpty) {
      return [const Text('No shadow detections yet.', style: TextStyle(color: AppTheme.muted))];
    }
    final arabic = Localizations.localeOf(context).languageCode == 'ar';
    return [
      Text('Labeled $labeled of ${_problems.length}', style: const TextStyle(color: AppTheme.muted)),
      const SizedBox(height: 12),
      if (visible.isEmpty)
        const Text('No unlabeled findings.', style: TextStyle(color: AppTheme.muted))
      else
        for (final p in visible) _findingCard(p, arabic),
    ];
  }

  Widget _findingCard(Map<String, dynamic> p, bool arabic) {
    final payload = p['payload'] is Map ? Map<String, dynamic>.from(p['payload'] as Map) : <String, dynamic>{};
    final signal = payload['signal'] is Map ? Map<String, dynamic>.from(payload['signal'] as Map) : <String, dynamic>{};
    final scope = payload['scope'] is Map ? Map<String, dynamic>.from(payload['scope'] as Map) : <String, dynamic>{};
    final title = arabic
        ? (payload['title_ar'] ?? p['title'])
        : (payload['title_en'] ?? p['title']);
    final hint = arabic ? (payload['hint_ar'] ?? payload['hint']) : (payload['hint_en'] ?? payload['hint']);
    final action = arabic ? (payload['action_ar'] ?? payload['action']) : (payload['action_en'] ?? payload['action']);
    final detector = '${p['detector']}';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('$title · ${p['severity']}', style: const TextStyle(fontWeight: FontWeight.w700)),
            if (signal.isNotEmpty)
              Text(
                '${signal['before'] ?? ''} → ${signal['after'] ?? ''} · ${signal['window'] ?? ''}',
                style: const TextStyle(fontSize: 12, color: AppTheme.muted),
              ),
            if (scope.isNotEmpty)
              Text(
                [for (final e in scope.entries) '${e.key}: ${e.value}'].join(' · '),
                style: const TextStyle(fontSize: 12),
              ),
            if (hint != null) Text('$hint'),
            if (action != null) Text('$action', style: const TextStyle(fontWeight: FontWeight.w600)),
            if (_proxyPatterns.contains(detector) || _proxyPatterns.contains(payload['patternId']))
              const Text(
                'inferred from repeated requests/navigation, not taps',
                style: TextStyle(fontSize: 12, color: AppTheme.muted),
              ),
            const SizedBox(height: 8),
            ProblemLabelBar(
              selected: p['label']?.toString(),
              onLabel: (label) => _label('${p['id']}', label),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _patternTiles() {
    if (_patterns.isEmpty) {
      return [const Text('No starter patterns loaded.', style: TextStyle(color: AppTheme.muted))];
    }
    return [
      for (final p in _patterns)
        ListTile(
          title: Text('${p['id']}'),
          subtitle: Text(
            [
              '${p['status']}',
              p['precision'] == null ? 'precision —' : 'precision ${(p['precision'] as num).toStringAsFixed(2)}',
              'labeled ${p['labeled'] ?? 0} / 10',
              'useful ${p['useful'] ?? 0} · not useful ${p['notUseful'] ?? 0} · not actionable ${p['notActionable'] ?? 0} · duplicate ${p['duplicate'] ?? 0}',
              'days ${p['daysOnVersion'] ?? 0} / 14',
              if (p['missing'] is List && (p['missing'] as List).isNotEmpty) (p['missing'] as List).join(', '),
              if (p['needs'] != null) '${p['needs']}',
              if (p['eligible'] == true) 'eligible',
              if (p['noisy'] == true) 'noisy',
            ].join(' · '),
          ),
        ),
    ];
  }
}
