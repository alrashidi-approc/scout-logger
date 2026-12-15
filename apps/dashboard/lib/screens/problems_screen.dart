import 'package:flutter/material.dart';

import '../services/api_client.dart';
import '../services/dashboard_log_service.dart';
import '../utils/labels.dart';
import '../theme/app_theme.dart';
import '../utils/responsive.dart';
import '../utils/screen_load.dart';
import '../widgets/page_header.dart';

const problemLabelChoices = [
  ('real', 'Real'),
  ('false_alarm', 'False alarm'),
  ('duplicate', 'Duplicate'),
  ('not_actionable', 'Not actionable'),
];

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
              OutlinedButton(
                onPressed: () => onLabel(choice.$1),
                style: OutlinedButton.styleFrom(
                  foregroundColor: selected == choice.$1 ? AppTheme.primary : AppTheme.text,
                ),
                child: Text(choice.$2),
              ),
          ],
        ),
      ],
    );
  }
}

class ProblemsScreen extends StatefulWidget {
  const ProblemsScreen({super.key, required this.projectId});

  final String projectId;

  @override
  State<ProblemsScreen> createState() => _ProblemsScreenState();
}

class _ProblemsScreenState extends State<ProblemsScreen> {
  final _api = ScoutApi();
  List<Map<String, dynamic>> _problems = [];
  bool _loading = true;
  bool _refreshing = false;
  bool _hasData = false;
  Object? _error;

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
      if (!mounted) return;
      setState(() {
        _problems = problems;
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
    await _api.labelProblem(widget.projectId, id, label);
    await _load();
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
                  if (_problems.isEmpty)
                    const Text('No shadow detections yet.', style: TextStyle(color: AppTheme.muted))
                  else
                    for (final p in _problems)
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('${p['title']}', style: const TextStyle(fontWeight: FontWeight.w700)),
                              Text(
                                '${p['detector']} · ${p['severity']}${p['label'] == null ? '' : ' · ${p['label']}'}',
                                style: const TextStyle(fontSize: 12, color: AppTheme.muted),
                              ),
                              const SizedBox(height: 8),
                              ProblemLabelBar(
                                selected: p['label']?.toString(),
                                onLabel: (label) => _label('${p['id']}', label),
                              ),
                            ],
                          ),
                        ),
                      ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
