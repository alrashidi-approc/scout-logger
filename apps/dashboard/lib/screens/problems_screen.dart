import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../services/api_client.dart';
import '../services/dashboard_log_service.dart';
import '../utils/labels.dart';
import '../theme/app_theme.dart';
import '../utils/responsive.dart';
import '../utils/screen_load.dart';
import '../utils/time_zone.dart';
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
                  ? FilledButton(
                      onPressed: () => onLabel(choice.$1),
                      child: Text(choice.$2))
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
  bool _currentVersionOnly = true;
  bool _includeStale = false;
  bool _includeResolved = false;
  final _selected = <String>{};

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
      final problems = await _api.fetchProblems(
        widget.projectId,
        includeResolved: _includeResolved,
        includeStale: _includeStale,
        currentVersionOnly: _currentVersionOnly,
      );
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
      DashboardLogService.record(
          projectId: widget.projectId, message: formatLoadError(e));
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
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(formatLoadError(e))));
    }
  }

  Future<void> _labelSelected(String label) async {
    if (_selected.isEmpty) return;
    try {
      await _api.labelProblems(widget.projectId, _selected.toList(), label);
      _selected.clear();
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(formatLoadError(e))));
    }
  }

  Future<void> _labelDuplicates(Map<String, dynamic> p, String label) async {
    final detector = '${p['detector']}';
    final payload = p['payload'] is Map
        ? Map<String, dynamic>.from(p['payload'] as Map)
        : <String, dynamic>{};
    final scope = payload['scope'] is Map
        ? Map<String, dynamic>.from(payload['scope'] as Map)
        : <String, dynamic>{};
    final ids = [
      for (final row in _problems)
        if ('${row['detector']}' == detector && _sameScope(row, scope))
          '${row['id']}',
    ];
    if (ids.isEmpty) return;
    try {
      await _api.labelProblems(widget.projectId, ids, label);
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(formatLoadError(e))));
    }
  }

  bool _sameScope(Map<String, dynamic> row, Map<String, dynamic> scope) {
    final payload = row['payload'] is Map
        ? Map<String, dynamic>.from(row['payload'] as Map)
        : <String, dynamic>{};
    final other = payload['scope'] is Map
        ? Map<String, dynamic>.from(payload['scope'] as Map)
        : <String, dynamic>{};
    if (scope.isEmpty) return other.isEmpty;
    for (final e in scope.entries) {
      if ('${other[e.key]}' != '${e.value}') return false;
    }
    return true;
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
            actions: [
              IconButton(onPressed: _load, icon: const Icon(Icons.refresh))
            ],
          ),
        ),
        Padding(
          padding: pageInsets(context),
          child: Wrap(
            spacing: 8,
            children: [
              ChoiceChip(
                  label: const Text('Findings'),
                  selected: _tab == 0,
                  onSelected: (_) => setState(() => _tab = 0)),
              ChoiceChip(
                  label: const Text('Patterns'),
                  selected: _tab == 1,
                  onSelected: (_) => setState(() => _tab = 1)),
              if (_tab == 0) ...[
                FilterChip(
                  label: const Text('Unlabeled'),
                  selected: _unlabeledOnly,
                  onSelected: (v) => setState(() => _unlabeledOnly = v),
                ),
                FilterChip(
                  label: const Text('New since this version'),
                  selected: _currentVersionOnly,
                  onSelected: (v) {
                    setState(() => _currentVersionOnly = v);
                    _load();
                  },
                ),
                FilterChip(
                  label: const Text('Include stale'),
                  selected: _includeStale,
                  onSelected: (v) {
                    setState(() => _includeStale = v);
                    _load();
                  },
                ),
                FilterChip(
                  label: const Text('Include resolved'),
                  selected: _includeResolved,
                  onSelected: (v) {
                    setState(() => _includeResolved = v);
                    _load();
                  },
                ),
              ],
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
                  if (_tab == 1)
                    ..._patternTiles()
                  else
                    ..._findingTiles(context),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  List<Widget> _findingTiles(BuildContext context) {
    final labeled = _problems
        .where((p) => (p['label']?.toString() ?? '').isNotEmpty)
        .length;
    final visible = [
      for (final p in _problems)
        if (!_unlabeledOnly || (p['label']?.toString() ?? '').isEmpty) p,
    ];
    if (_problems.isEmpty) {
      return [
        const Text('No shadow detections yet.',
            style: TextStyle(color: AppTheme.muted))
      ];
    }
    final arabic = Localizations.localeOf(context).languageCode == 'ar';
    return [
      Text('Labeled $labeled of ${_problems.length}',
          style: const TextStyle(color: AppTheme.muted)),
      for (final p in _patterns)
        Text('${p['id']}: labeled ${p['labeled'] ?? 0} / 10',
            style: const TextStyle(fontSize: 12, color: AppTheme.muted)),
      if (_selected.isNotEmpty) ...[
        const SizedBox(height: 8),
        Wrap(spacing: 8, children: [
          Text('${_selected.length} selected'),
          for (final choice in problemLabelChoices)
            OutlinedButton(
              onPressed: () => _labelSelected(choice.$1),
              child: Text(choice.$2),
            ),
        ]),
      ],
      const SizedBox(height: 12),
      if (visible.isEmpty)
        const Text('No unlabeled findings.',
            style: TextStyle(color: AppTheme.muted))
      else
        for (final p in visible) _findingCard(p, arabic),
    ];
  }

  Widget _findingCard(Map<String, dynamic> p, bool arabic) {
    final payload = p['payload'] is Map
        ? Map<String, dynamic>.from(p['payload'] as Map)
        : <String, dynamic>{};
    final signal = payload['signal'] is Map
        ? Map<String, dynamic>.from(payload['signal'] as Map)
        : <String, dynamic>{};
    final scope = payload['scope'] is Map
        ? Map<String, dynamic>.from(payload['scope'] as Map)
        : <String, dynamic>{};
    final title = arabic
        ? (payload['title_ar'] ?? p['title'])
        : (payload['title_en'] ?? p['title']);
    final hint = arabic
        ? (payload['hint_ar'] ?? payload['hint'])
        : (payload['hint_en'] ?? payload['hint']);
    final action = arabic
        ? (payload['action_ar'] ?? payload['action'])
        : (payload['action_en'] ?? payload['action']);
    final detector = '${p['detector']}';
    final countDown = signal['ratio'] != null ||
        signal['observed'] != null ||
        detector == 'traffic_drop' ||
        payload['patternId'] == 'traffic_drop';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Checkbox(
                value: _selected.contains('${p['id']}'),
                onChanged: (v) => setState(() {
                  final id = '${p['id']}';
                  if (v == true) {
                    _selected.add(id);
                  } else {
                    _selected.remove(id);
                  }
                }),
              ),
              Expanded(
                child: Text('$title · ${p['severity']}',
                    style: const TextStyle(fontWeight: FontWeight.w700)),
              ),
            ]),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                if (p['status'] != null) _chip('${p['status']}'),
                if (p['patternVer'] != null) _chip('v${p['patternVer']}'),
                if (p['stale'] == true) _chip('Stale'),
              ],
            ),
            if (_seenLine(p) != null)
              Text(_seenLine(p)!,
                  style: const TextStyle(fontSize: 12, color: AppTheme.muted)),
            if (signal.isNotEmpty)
              Text(_signalLine(signal, countDown),
                  style: const TextStyle(fontSize: 12, color: AppTheme.muted)),
            if (scope.isNotEmpty)
              Text(
                [for (final e in scope.entries) '${e.key}: ${e.value}']
                    .join(' · '),
                style: const TextStyle(fontSize: 12),
              ),
            if (hint != null) Text('$hint'),
            if (action != null)
              Text('$action',
                  style: const TextStyle(fontWeight: FontWeight.w600)),
            if (_proxyPatterns.contains(detector) ||
                _proxyPatterns.contains(payload['patternId']))
              const Text(
                'inferred from repeated requests/navigation, not taps',
                style: TextStyle(fontSize: 12, color: AppTheme.muted),
              ),
            const SizedBox(height: 8),
            ProblemLabelBar(
              selected: p['label']?.toString(),
              onLabel: (label) => _label('${p['id']}', label),
            ),
            TextButton(
              onPressed: () => _labelDuplicates(p, 'duplicate'),
              child: const Text('Label duplicates of this pattern + scope'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _chip(String label) => Chip(
        label: Text(label, style: const TextStyle(fontSize: 11)),
        visualDensity: VisualDensity.compact,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      );

  String? _seenLine(Map<String, dynamic> p) {
    final first = _localStamp(p['firstDetectedAt'] ?? p['detectedAt']);
    final last =
        _localStamp(p['lastDetectedAt'] ?? p['updatedAt'] ?? p['detectedAt']);
    if (first == null && last == null) return null;
    return 'First seen ${first ?? '—'} · Last seen ${last ?? '—'}';
  }

  String? _localStamp(Object? raw) {
    final parsed = DateTime.tryParse('$raw')?.toLocal();
    if (parsed == null) return null;
    return '${DateFormat('MMM d · HH:mm').format(parsed)} ${localTimeZone()}';
  }

  String _signalLine(Map<String, dynamic> signal, bool countDown) {
    final window = signal['window'] ?? '';
    if (countDown) {
      final expected = signal['expected'] ?? signal['before'] ?? '';
      final observed = signal['observed'] ?? signal['after'] ?? '';
      return '$expected → $observed events/hour · $window';
    }
    return '${_fmtSignal(signal['before'])} → ${_fmtSignal(signal['after'])} · $window';
  }

  String _fmtSignal(Object? value) {
    if (value is num && value != value.roundToDouble())
      return value.toStringAsFixed(2);
    return '${value ?? ''}';
  }

  List<Widget> _patternTiles() {
    if (_patterns.isEmpty) {
      return [
        const Text('No starter patterns loaded.',
            style: TextStyle(color: AppTheme.muted))
      ];
    }
    return [
      for (final p in _patterns)
        ListTile(
          title: Text('${p['id']}'),
          subtitle: Text(
            [
              '${p['status']}',
              p['precision'] == null
                  ? 'precision —'
                  : 'precision ${(p['precision'] as num).toStringAsFixed(2)}',
              'labeled ${p['labeled'] ?? 0} / 10',
              'useful ${p['useful'] ?? 0} · not useful ${p['notUseful'] ?? 0} · not actionable ${p['notActionable'] ?? 0} · duplicate ${p['duplicate'] ?? 0}',
              'days ${p['daysOnVersion'] ?? 0} / 14',
              if (p['missing'] is List && (p['missing'] as List).isNotEmpty)
                (p['missing'] as List).join(', '),
              if (p['needs'] != null) '${p['needs']}',
              if (p['eligible'] == true) 'eligible',
              if (p['noisy'] == true) 'noisy',
            ].join(' · '),
          ),
        ),
    ];
  }
}
