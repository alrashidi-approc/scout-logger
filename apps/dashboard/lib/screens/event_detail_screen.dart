import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../services/dashboard_log_service.dart';
import '../services/api_client.dart';
import '../services/screen_cache.dart';
import '../theme/app_theme.dart';
import '../utils/event_view.dart';
import '../utils/nav.dart';
import '../utils/responsive.dart';
import '../utils/clipboard.dart';
import '../utils/share_link.dart';
import '../widgets/notify_team_sheet.dart';
import '../widgets/event_detail_widgets.dart';
import '../widgets/smart_summary_card.dart';
import '../utils/screen_load.dart';
import '../utils/labels.dart';
import '../utils/smart_issue_summary.dart';
import '../widgets/page_header.dart';

class EventDetailScreen extends StatefulWidget {
  const EventDetailScreen(
      {super.key,
      required this.projectId,
      required this.eventId,
      this.shareUrl})
      : shared = false,
        initialEvent = null;

  const EventDetailScreen.viewOnly(
      {super.key, required this.initialEvent, this.shareUrl})
      : shared = true,
        projectId = '',
        eventId = '';

  final String projectId;
  final String eventId;
  final bool shared;
  final Map<String, dynamic>? initialEvent;
  final String? shareUrl;

  @override
  State<EventDetailScreen> createState() => _EventDetailScreenState();
}

class _EventDetailScreenState extends State<EventDetailScreen> {
  final _api = ScoutApi();
  Map<String, dynamic>? _event;
  bool _loading = true;
  bool _refreshing = false;
  bool _hasData = false;
  bool _sharing = false;
  Object? _error;
  int _tab = 0;

  String? get _cacheKey => widget.shared
      ? null
      : screenCacheKey(
          'event-detail',
          projectId: widget.projectId,
          extra: {'eventId': widget.eventId},
        );

  @override
  void initState() {
    super.initState();
    if (widget.initialEvent != null) {
      _event = widget.initialEvent;
      _loading = false;
      _hasData = true;
    } else if (!_restore()) {
      _load();
    }
  }

  bool _restore() {
    final key = _cacheKey;
    if (key == null) return false;
    final cached = ScreenCache.instance.read<Map<String, dynamic>>(key);
    if (cached == null) return false;
    _event = cached;
    _hasData = true;
    _loading = false;
    _refreshing = false;
    _error = null;
    return true;
  }

  Future<void> _load() async {
    setState(() {
      _error = null;
      beginScreenLoad(
        hasData: _hasData,
        apply: ({required loading, required refreshing, error}) {
          _loading = loading;
          _refreshing = refreshing;
          _error = error;
        },
      );
    });
    try {
      final event = await _api.fetchEvent(widget.projectId, widget.eventId);
      final key = _cacheKey;
      if (key != null) ScreenCache.instance.write(key, event);
      if (mounted) {
        setState(() {
          _event = event;
          _hasData = true;
          _loading = false;
          _refreshing = false;
        });
      }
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

  void _copyJson(EventView v) => copyWithFeedback(context, prettyJson(v.event),
      message: 'Event JSON copied');

  void _copyTicket(EventView v) => copyWithFeedback(
        context,
        bugReport(v, widget.projectId),
        message: 'Bug report copied — paste into your ticket',
      );

  Future<void> _share() async {
    setState(() => _sharing = true);
    try {
      await copyShareLink(context,
          projectId: widget.projectId,
          type: 'event',
          resourceId: widget.eventId);
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AsyncScreenBody(
      loading: _loading && _event == null,
      refreshing: _refreshing,
      error: _error,
      onRetry: _load,
      placeholderLayout: PlaceholderLayout.detail,
      builder: _buildContent,
    );
  }

  Widget _buildContent(BuildContext context) {
    final v = EventView(_event!);
    final occurred = DateTime.tryParse(v.event['occurredAt'] as String? ?? '');
    final time = occurred != null
        ? DateFormat('EEEE, MMM d yyyy · HH:mm:ss').format(occurred.toLocal())
        : '—';
    final related = jsonListMaps(_event!['relatedEvents']);
    final sessionEvents = jsonListMaps(_event!['sessionEvents']);
    final pid = widget.projectId;
    final shared = widget.shared;
    final countryCode = v.event['country'] as String?;
    final pad = pagePad(context);
    final summary = SmartIssueSummary.fromEvent(v);
    final eventId = '${v.event['id'] ?? widget.eventId}';
    final shortId =
        eventId.length > 12 ? '${eventId.substring(0, 8)}…' : eventId;

    return Material(
      color: AppTheme.bg,
      child: ListView(
        padding: pageInsets(context, top: 16).copyWith(bottom: pad + 24),
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (!shared && !isCompact(context))
                TextButton.icon(
                  onPressed: () => popOrGo(context, '/p/$pid/events'),
                  icon: const Icon(Icons.arrow_back, size: 18),
                  label: const Text('Events'),
                ),
              if (!shared)
                FilledButton.tonalIcon(
                  onPressed: () => context.push(
                    '/p/$pid/events/${widget.eventId}/enhanced',
                    extra: _event,
                  ),
                  icon: const Icon(Icons.auto_awesome, size: 16),
                  label: Text(Labels.enhancedDetails.label),
                ),
              if (!shared)
                PopupMenuButton<String>(
                  tooltip: 'More',
                  icon: const Icon(Icons.more_horiz),
                  onSelected: (value) {
                    switch (value) {
                      case 'share':
                        _share();
                      case 'notify':
                        showNotifyTeamSheet(
                          context,
                          projectId: pid,
                          resourceType: 'event',
                          resourceId: widget.eventId,
                        );
                      case 'ticket':
                        _copyTicket(v);
                    }
                  },
                  itemBuilder: (context) => [
                    PopupMenuItem(
                      value: 'share',
                      enabled: !_sharing,
                      child: Text(_sharing ? 'Sharing…' : 'Share link'),
                    ),
                    const PopupMenuItem(value: 'notify', child: Text('Notify team')),
                    const PopupMenuItem(value: 'ticket', child: Text('Copy ticket')),
                  ],
                ),
              IconButton(onPressed: shared ? null : _load, icon: const Icon(Icons.refresh)),
            ],
          ),
          const SizedBox(height: 8),
          PageHeader(title: v.message, subtitle: '$time · $shortId'),
          const SizedBox(height: 12),
          EventErrorHeader(view: v, timeLabel: time),
          const SizedBox(height: 12),
          EventQuickFacts(
            view: v,
            onSessionTap: !shared && v.sessionId != '—'
                ? () => context.push('/p/$pid/sessions/${v.sessionId}')
                : null,
            onUserTap: !shared && v.userId != '—'
                ? () => context.go('/p/$pid/events?days=30&q=${Uri.encodeComponent(v.userId)}')
                : null,
            onCountryTap: !shared && countryCode != null ? () => context.go('/p/$pid/geo') : null,
          ),
          const SizedBox(height: 16),
          SegmentedButton<int>(
            segments: const [
              ButtonSegment(value: 0, label: Text('Details'), icon: Icon(Icons.list_alt_outlined, size: 16)),
              ButtonSegment(value: 1, label: Text('Context'), icon: Icon(Icons.account_tree_outlined, size: 16)),
              ButtonSegment(value: 2, label: Text('Raw JSON'), icon: Icon(Icons.data_object, size: 16)),
            ],
            selected: {_tab},
            onSelectionChanged: (s) => setState(() => _tab = s.first),
          ),
          const SizedBox(height: 16),
          if (_tab == 0) ..._detailsTab(context, v, summary, pid, shared),
          if (_tab == 1) ..._contextTab(context, v, related, sessionEvents, pid, shared),
          if (_tab == 2) ..._rawTab(v),
        ],
      ),
    );
  }

  List<Widget> _detailsTab(
    BuildContext context,
    EventView v,
    SmartSummary summary,
    String pid,
    bool shared,
  ) {
    final failure = v.failureFields();
    final failureSubtitle = [
      if (v.errorCode != null) v.errorCode!,
      if (v.statusCode.isNotEmpty) 'HTTP ${v.statusCode}',
    ].join(' · ');
    final networkSubtitle = [
      if (v.network.isNotEmpty) v.networkOutcome,
      if (v.networkInferred) 'from trail',
    ].where((s) => s.isNotEmpty && s != '—').join(' · ');

    return [
      if (summary.isRuleSpecific) ...[
        SmartSummaryCard(summary: summary),
        const SizedBox(height: 16),
      ],
      EventFlowDiagram(view: v),
      if (v.issue != null) ...[
        const SizedBox(height: 12),
        _IssueLink(projectId: pid, issue: v.issue!, shared: shared),
      ],
      if (v.hasDiagnosis) ...[
        const SizedBox(height: 12),
        InfoSection(
          title: 'Diagnosis',
          icon: Icons.troubleshoot_outlined,
          subtitle: 'What likely went wrong',
          child: DiagnosisPanel(view: v),
        ),
      ],
      if (failure.isNotEmpty) ...[
        const SizedBox(height: 12),
        InfoSection(
          title: 'Failure',
          icon: Icons.report_gmailerrorred_outlined,
          subtitle: failureSubtitle.isEmpty ? null : failureSubtitle,
          child: FieldGrid(fields: failure),
        ),
      ],
      const SizedBox(height: 12),
      InfoSection(
        title: 'What happened',
        icon: Icons.info_outline,
        child: SummaryList(lines: v.summaryLines()),
      ),
      if (v.productReadable.isNotEmpty && failure.isEmpty) ...[
        const SizedBox(height: 12),
        InfoSection(
          title: 'Product context',
          icon: Icons.business_outlined,
          child: ProductReadablePanel(view: v),
        ),
      ],
      if (v.stack.isNotEmpty) ...[
        const SizedBox(height: 12),
        InfoSection(
          title: 'Stack trace',
          icon: Icons.code,
          subtitle: 'Where the error occurred in code',
          child: StackTracePanel(stack: v.stack),
        ),
      ],
      const SizedBox(height: 12),
      InfoSection(
        title: 'Network',
        icon: Icons.lan_outlined,
        subtitle: networkSubtitle.isEmpty ? null : networkSubtitle,
        child: v.network.isEmpty
            ? Text(
                v.type == 'network' ? v.message : 'No network data captured',
                style: const TextStyle(color: AppTheme.muted),
              )
            : NetworkReadablePanel(view: v, projectId: shared ? null : pid),
      ),
    ];
  }

  List<Widget> _contextTab(
    BuildContext context,
    EventView v,
    List<Map<String, dynamic>> related,
    List<Map<String, dynamic>> sessionEvents,
    String pid,
    bool shared,
  ) {
    final custom = v.customFields();
    final screens = v.screenTrail;
    final activity = v.hasActivityBreadcrumbs ? v.breadcrumbs : const <Map<String, dynamic>>[];
    final hasTimeline = screens.isNotEmpty || sessionEvents.isNotEmpty || activity.isNotEmpty;
    return [
      if (hasTimeline)
        InfoSection(
          title: 'Session timeline',
          icon: Icons.timeline,
          subtitle: screens.isNotEmpty
              ? '${screens.length} screens'
              : '${sessionEvents.isNotEmpty ? sessionEvents.length : activity.length} steps',
          child: SessionTimeline(
            screens: screens,
            activity: activity,
            events: sessionEvents,
            onEventTap: shared ? null : (e) => context.push('/p/$pid/events/${e['id']}'),
          ),
        )
      else if (v.breadcrumbs.isNotEmpty)
        InfoSection(
          title: 'Activity',
          icon: Icons.timeline,
          subtitle: '${v.breadcrumbs.length} breadcrumbs',
          child: BreadcrumbTrail(items: v.breadcrumbs),
        ),
      if (!shared && related.isNotEmpty) ...[
        const SizedBox(height: 12),
        InfoSection(
          title: 'Same issue',
          icon: Icons.link,
          subtitle: '${related.length} other occurrences',
          child: SimpleTimeline(
            entries: related
                .map((e) => eventTimelineEntry(
                      e,
                      onTap: () => context.push('/p/$pid/events/${e['id']}'),
                    ))
                .toList(),
          ),
        ),
      ],
      if (v.issueFields().isNotEmpty) ...[
        const SizedBox(height: 12),
        InfoSection(
          title: 'Issue grouping',
          icon: Icons.fingerprint,
          child: FieldGrid(fields: v.issueFields()),
        ),
      ],
      const SizedBox(height: 12),
      InfoSection(
        title: 'Release & application',
        icon: Icons.rocket_launch_outlined,
        subtitle: v.environment,
        child: FieldGrid(fields: v.releaseFields()),
      ),
      const SizedBox(height: 12),
      InfoSection(
        title: 'Device & connectivity',
        icon: Icons.phone_android_outlined,
        child: FieldGrid(fields: v.deviceFields()),
      ),
      const SizedBox(height: 12),
      InfoSection(
        title: 'User & session',
        icon: Icons.person_outline,
        child: FieldGrid(fields: v.userFields()),
      ),
      const SizedBox(height: 12),
      InfoSection(
        title: 'Product context',
        icon: Icons.business_outlined,
        child: custom.isEmpty
            ? const Text('No extra context', style: TextStyle(color: AppTheme.muted))
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ProductReadablePanel(view: v),
                  const SizedBox(height: 16),
                  FieldGrid(fields: custom),
                ],
              ),
      ),
    ];
  }

  List<Widget> _rawTab(EventView v) {
    return [
      Align(
        alignment: Alignment.centerLeft,
        child: OutlinedButton.icon(
          onPressed: () => _copyJson(v),
          icon: const Icon(Icons.copy, size: 16),
          label: const Text('Copy'),
        ),
      ),
      const SizedBox(height: 12),
      InfoSection(
        title: 'Full event',
        icon: Icons.data_object,
        child: JsonPanel(data: v.event),
      ),
    ];
  }
}

class _IssueLink extends StatelessWidget {
  const _IssueLink(
      {required this.projectId, required this.issue, this.shared = false});

  final String projectId;
  final Map<String, dynamic> issue;
  final bool shared;

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: shared
            ? null
            : () => context.push('/p/$projectId/issues/${issue['id']}'),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(children: [
            const Icon(Icons.bug_report_outlined, color: AppTheme.primary),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(shared ? 'Issue group' : 'Linked issue',
                      style: const TextStyle(
                          fontSize: 11,
                          color: AppTheme.muted,
                          fontWeight: FontWeight.w600)),
                  Text(issue['title'] as String? ?? 'Issue',
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                  if (!shared)
                    Text('${issue['eventCount']} events · ${issue['status']}',
                        style: const TextStyle(
                            fontSize: 12, color: AppTheme.muted)),
                  if (shared && issue['status'] != null)
                    Text('${issue['status']}',
                        style: const TextStyle(
                            fontSize: 12, color: AppTheme.muted)),
                ],
              ),
            ),
            if (!shared) const Icon(Icons.chevron_right, color: AppTheme.muted),
          ]),
        ),
      ),
    );
  }
}
