import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/api_client.dart';
import '../services/dashboard_log_service.dart';
import '../utils/labels.dart';
import '../theme/app_theme.dart';
import '../utils/date_range.dart';
import '../utils/issue_view.dart';
import '../utils/responsive.dart';
import '../utils/screen_load.dart';
import '../widgets/event_card.dart';
import '../widgets/page_header.dart';

/// Open, non-noise issues from the last week by priority, bucketed for triage.
class TriageScreen extends StatefulWidget {
  const TriageScreen({super.key, required this.projectId});

  final String projectId;

  @override
  State<TriageScreen> createState() => _TriageScreenState();
}

class _TriageScreenState extends State<TriageScreen> {
  static const _period = PeriodFilter.days(7);

  final _api = ScoutApi();
  List<Map<String, dynamic>> _issues = [];
  DateTime? _lastVisit;
  DateTime _since = DateTime.now();
  bool _loading = true;
  bool _refreshing = false;
  bool _hasData = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _readLastVisit();
    _load();
  }

  Future<void> _readLastVisit() async {
    final prefs = await SharedPreferences.getInstance();
    final key = 'triage_last_visit_${widget.projectId}';
    final previous = DateTime.tryParse(prefs.getString(key) ?? '');
    await prefs.setString(key, DateTime.now().toUtc().toIso8601String());
    if (mounted) setState(() => _lastVisit = previous);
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
      final since = DateTime.now().subtract(const Duration(days: 7));
      final issues = await _api.fetchIssues(
        widget.projectId,
        status: 'open',
        period: _period,
        hideNoise: true,
        byPriority: true,
      );
      if (!mounted) return;
      setState(() {
        _issues = issues;
        _since = since;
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

  @override
  Widget build(BuildContext context) {
    final lastVisit = _lastVisit;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: pageInsets(context, top: pagePad(context)),
          child: PageHeader(
            title: Labels.needsAttentionTriage.label,
            subtitle: [
              'Open issues · noise hidden · ${_period.label()}',
              if (lastVisit != null) 'last visit ${DateFormat.yMMMd().add_jm().format(lastVisit.toLocal())}',
            ].join(' · '),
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
            builder: (context) {
              final s = needsAttentionGroups(_issues, since: _since);
              final sections = <({IconData icon, String title, List<Map<String, dynamic>> issues})>[
                (icon: Icons.fiber_new_outlined, title: 'New since release', issues: s.newSinceRelease),
                (icon: Icons.trending_up, title: 'Getting worse', issues: s.gettingWorse),
                (icon: Icons.inbox_outlined, title: 'Also open', issues: s.alsoOpen),
              ].where((e) => e.issues.isNotEmpty).toList();
              return RefreshIndicator(
                onRefresh: _load,
                child: ListView(
                  padding: pageInsets(context, top: 12, bottom: pagePad(context)),
                  children: [
                    if (sections.isEmpty)
                      const Padding(
                        padding: EdgeInsets.only(top: 24),
                        child: Text('Inbox zero — nothing needs attention right now.', style: TextStyle(color: AppTheme.muted)),
                      )
                    else
                      for (final sec in sections) ..._section(sec.icon, sec.title, sec.issues),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  List<Widget> _section(IconData icon, String title, List<Map<String, dynamic>> issues) => [
        Padding(
          padding: const EdgeInsets.only(top: 16, bottom: 8),
          child: Row(children: [
            Icon(icon, size: 18, color: AppTheme.muted),
            const SizedBox(width: 8),
            Text('$title (${issues.length})', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
          ]),
        ),
        for (final i in issues)
          IssueCard(
            issue: i,
            sinceLastVisit: issueSinceVisit(i, _lastVisit),
            attentionReason: attentionReasonFor(i, since: _since),
            plainLanguage: true,
            onTap: () => context.push('/p/${widget.projectId}/issues/${i['id']}'),
          ),
      ];
}
