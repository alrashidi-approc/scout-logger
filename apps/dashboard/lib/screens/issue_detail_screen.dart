import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../services/dashboard_log_service.dart';
import '../services/api_client.dart';
import '../services/screen_cache.dart';
import '../theme/app_theme.dart';
import '../theme/scout_tokens.dart';
import '../theme/scout_typography.dart';
import '../widgets/event_card.dart';
import '../widgets/level_badge.dart';
import '../utils/display_safe.dart';
import '../utils/id_mask.dart';
import '../utils/issue_view.dart';
import '../utils/labels.dart';
import '../utils/nav.dart';
import '../utils/responsive.dart';
import '../utils/share_link.dart';
import '../widgets/notify_team_sheet.dart';
import '../widgets/panel.dart';
import '../widgets/similar_issues_panel.dart';
import '../widgets/smart_summary_card.dart';
import '../utils/screen_load.dart';
import '../utils/smart_issue_summary.dart';
import '../utils/user_identity.dart';
import '../widgets/affected_users_panel.dart';
import '../widgets/page_header.dart';
import '../widgets/ui/scout_button.dart';
import '../widgets/ui/scout_chip.dart';
import '../widgets/ui/severity_badge.dart';

class IssueDetailScreen extends StatefulWidget {
  const IssueDetailScreen({super.key, required this.projectId, required this.issueId, this.shareUrl})
      : shared = false,
        initialIssue = null;

  const IssueDetailScreen.viewOnly({super.key, required this.initialIssue, this.shareUrl})
      : shared = true,
        projectId = '',
        issueId = '';

  final String projectId;
  final String issueId;
  final bool shared;
  final Map<String, dynamic>? initialIssue;
  final String? shareUrl;

  @override
  State<IssueDetailScreen> createState() => _IssueDetailScreenState();
}

class _IssueDetailCache {
  const _IssueDetailCache({required this.issue, required this.members});
  final Map<String, dynamic> issue;
  final List<Map<String, dynamic>> members;
}

class _IssueDetailScreenState extends State<IssueDetailScreen> {
  final _api = ScoutApi();
  Map<String, dynamic>? _issue;
  bool _loading = true;
  bool _refreshing = false;
  bool _hasData = false;
  bool _updating = false;
  bool _sharing = false;
  bool _addingNote = false;
  List<Map<String, dynamic>> _members = [];
  bool _insightsReady = false;
  final _noteCtrl = TextEditingController();
  Object? _error;

  String? get _cacheKey => widget.shared
      ? null
      : screenCacheKey(
          'issue-detail',
          projectId: widget.projectId,
          extra: {'issueId': widget.issueId},
        );

  @override
  void dispose() {
    _noteCtrl.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    if (widget.initialIssue != null) {
      _issue = widget.initialIssue;
      _loading = false;
      _hasData = true;
    } else if (!_restore()) {
      _load();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _insightsReady = true);
    });
  }

  bool _restore() {
    final key = _cacheKey;
    if (key == null) return false;
    final cached = ScreenCache.instance.read<_IssueDetailCache>(key);
    if (cached == null) return false;
    _issue = cached.issue;
    _members = cached.members;
    _hasData = true;
    _loading = false;
    _refreshing = false;
    _error = null;
    return true;
  }

  void _writeCache() {
    final key = _cacheKey;
    final issue = _issue;
    if (key == null || issue == null) return;
    ScreenCache.instance.write(key, _IssueDetailCache(issue: issue, members: _members));
  }

  void _invalidateIssueLists() {
    ScreenCache.instance.invalidatePrefix('issues|${widget.projectId}');
    ScreenCache.instance.invalidatePrefix('overview|${widget.projectId}');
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
      final issue = await _api.fetchIssue(widget.projectId, widget.issueId);
      var members = _members;
      if (!widget.shared && members.isEmpty) {
        try {
          members = await _api.fetchAssignableMembers(widget.projectId);
        } catch (_) {}
      }
      if (mounted) setState(() {
        _issue = issue;
        _members = members;
        _hasData = true;
        _loading = false;
        _refreshing = false;
      });
      _writeCache();
    } catch (e) {
      DashboardLogService.record(projectId: widget.projectId, message: formatLoadError(e));
      if (mounted) setState(() {
        _error = e;
        _loading = false;

        _refreshing = false;
      });
    }
  }

  Future<void> _setStatus(String status) async {
    setState(() => _updating = true);
    try {
      final issue = await _api.updateIssueStatus(widget.projectId, widget.issueId, status);
      if (mounted) {
        setState(() {
          _issue = issue;
          _updating = false;
        });
        _writeCache();
        _invalidateIssueLists();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(switch (status) {
            'resolved' => 'Issue marked resolved',
            'ignored' => 'Issue muted — alerts paused',
            _ => 'Issue reopened',
          })),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _updating = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(formatLoadError(e))));
      }
    }
  }

  Future<void> _markAsExpected() async {
    setState(() => _updating = true);
    try {
      final issue = await _api.markIssueAsExpected(widget.projectId, widget.issueId);
      if (mounted) {
        setState(() {
          _issue = issue;
          _updating = false;
        });
        _writeCache();
        _invalidateIssueLists();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Marked as not an issue — muted and added expected-response rule'),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _updating = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(formatLoadError(e))));
      }
    }
  }

  Future<void> _assign(String? userId) async {
    setState(() => _updating = true);
    try {
      final issue = await _api.assignIssue(widget.projectId, widget.issueId, userId);
      if (mounted) setState(() {
        _issue = issue;
        _updating = false;
      });
      _writeCache();
    } catch (e) {
      if (mounted) {
        setState(() => _updating = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(formatLoadError(e))));
      }
    }
  }

  Future<void> _addNote() async {
    final text = _noteCtrl.text.trim();
    if (text.isEmpty) return;
    setState(() => _addingNote = true);
    try {
      final note = await _api.addIssueNote(widget.projectId, widget.issueId, text);
      if (mounted) {
        setState(() {
          (_issue!['notes'] as List).add(note);
          _noteCtrl.clear();
          _addingNote = false;
        });
        _writeCache();
      }
    } catch (e) {
      if (mounted) {
        setState(() => _addingNote = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(formatLoadError(e))));
      }
    }
  }

  Future<void> _share() async {
    setState(() => _sharing = true);
    try {
      await copyShareLink(context, projectId: widget.projectId, type: 'issue', resourceId: widget.issueId);
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AsyncScreenBody(
      loading: _loading && _issue == null,
      refreshing: _refreshing,
      error: _error,
      onRetry: _load,
      placeholderLayout: PlaceholderLayout.detail,
      builder: _buildContent,
    );
  }

  Widget _buildContent(BuildContext context) {
    final issue = _issue!;
    final events = jsonListMaps(issue['events']);
    final affected = affectedUsersFromEvents(events);
    final geo = jsonListMaps(issue['geoBreakdown']);
    final devices = jsonListMaps(issue['deviceBreakdown']);
    final status = issue['status'] as String? ?? 'open';
    final shared = widget.shared;
    final first = DateTime.tryParse(issue['firstSeenAt'] as String? ?? '');
    final last = DateTime.tryParse(issue['lastSeenAt'] as String? ?? '');

    return ListView(
      padding: pageInsets(context, top: 16, bottom: pagePad(context)),
      children: [
        // Compact: shell top bar owns "← Issues". Desktop keeps the crumb here.
        if (!shared && !isCompact(context))
          TextButton.icon(
            onPressed: () => popOrGo(context, '/p/${widget.projectId}/issues'),
            icon: const Icon(Icons.arrow_back, size: 18),
            label: const Text('Issues'),
          ),
        DashboardPanel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: ScoutSpace.s8,
                runSpacing: ScoutSpace.s8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  LevelBadge(type: issue['type'] as String? ?? 'error'),
                  if (parseScoutSeverity(issue['severity']?.toString() ?? issue['level']?.toString()) != null)
                    SeverityBadge(severity: parseScoutSeverity(issue['severity']?.toString() ?? issue['level']?.toString())!),
                  ScoutChip(label: status),
                ],
              ),
              const SizedBox(height: ScoutSpace.s16),
              Text(
                safeText(issue['title'] as String? ?? 'Issue', maxLen: 120),
                style: ScoutType.detailH1(
                  color: ScoutTokens.light.ink,
                  size: isCompact(context) ? 28 : 36,
                  height: isCompact(context) ? 34 : 44,
                ),
              ),
              const SizedBox(height: ScoutSpace.s8),
              Text(
                [
                  if (first != null) 'First seen ${DateFormat.yMMMd().format(first)}',
                  if (last != null) 'Last ${DateFormat.yMMMd().add_jm().format(last)}',
                  '${issue['affectedUsers'] ?? 0} people',
                  '${issue['eventCount']} events',
                ].join(' · '),
                style: ScoutType.uiLabel(color: ScoutTokens.light.muted).copyWith(fontWeight: FontWeight.w500),
              ),
              if (!shared) ...[
                const SizedBox(height: ScoutSpace.s16),
                Wrap(
                  spacing: ScoutSpace.s8,
                  runSpacing: ScoutSpace.s8,
                  children: [
                    if (status == 'open') ...[
                      ScoutButton(
                        label: 'Mark resolved',
                        icon: Icons.check_circle_outline_rounded,
                        onPressed: _updating ? null : () => _setStatus('resolved'),
                      ),
                      ScoutButton(
                        label: 'Mute',
                        variant: ScoutButtonVariant.secondary,
                        icon: Icons.notifications_off_outlined,
                        onPressed: _updating ? null : () => _setStatus('ignored'),
                      ),
                      ScoutButton(
                        label: 'Not an issue',
                        variant: ScoutButtonVariant.ghostLink,
                        onPressed: _updating ? null : _markAsExpected,
                      ),
                    ] else if (status == 'resolved')
                      ScoutButton(
                        label: 'Reopen',
                        variant: ScoutButtonVariant.secondary,
                        icon: Icons.replay_rounded,
                        onPressed: _updating ? null : () => _setStatus('open'),
                      )
                    else if (status == 'ignored')
                      ScoutButton(
                        label: 'Unmute',
                        variant: ScoutButtonVariant.secondary,
                        icon: Icons.notifications_active_outlined,
                        onPressed: _updating ? null : () => _setStatus('open'),
                      ),
                    PopupMenuButton<String>(
                      tooltip: 'More',
                      onSelected: (value) {
                        switch (value) {
                          case 'share':
                            _share();
                          case 'notify':
                            showNotifyTeamSheet(
                              context,
                              projectId: widget.projectId,
                              resourceType: 'issue',
                              resourceId: widget.issueId,
                            );
                        }
                      },
                      itemBuilder: (context) => [
                        PopupMenuItem(
                          value: 'share',
                          enabled: !_sharing,
                          child: Text(_sharing ? 'Sharing…' : 'Share link'),
                        ),
                        const PopupMenuItem(value: 'notify', child: Text('Notify team')),
                      ],
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: ScoutSpace.s24),
        _whatHappened(issue, events),
        if (issue['networkBreakdown'] is Map &&
            _breakdownHasRows(Map<String, dynamic>.from(issue['networkBreakdown'] as Map))) ...[
          const SizedBox(height: 20),
          _networkBreakdownCard(Map<String, dynamic>.from(issue['networkBreakdown'] as Map)),
        ],
        if (affected.isNotEmpty) ...[
          const SizedBox(height: 20),
          AffectedUsersPanel(
            projectId: widget.projectId,
            users: affected,
            totalCount: (issue['affectedUsers'] as num?)?.toInt(),
            shared: shared,
          ),
        ],
        if (!shared) ...[
          const SizedBox(height: 20),
          Card(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              _assigneeCard(issue, embedded: true),
              const Divider(height: 1),
              _notesCard(issue, embedded: true),
            ]),
          ),
        ],
        if (issue['insights'] is Map) ...[
          const SizedBox(height: 20),
          _collapsedCard(
            title: 'Insights',
            subtitle: _insightsPeek(Map<String, dynamic>.from(issue['insights'] as Map)),
            child: _insightsReady
                ? _insightsCard(Map<String, dynamic>.from(issue['insights'] as Map))
                : const Padding(
                    padding: EdgeInsets.symmetric(vertical: 24),
                    child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
                  ),
          ),
        ],
        if (devices.isNotEmpty) ...[
          const SizedBox(height: 20),
          _collapsedCard(
            title: 'Affected devices',
            subtitle: _devicesPeek(devices),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Tap a device to see its error events',
                    style: TextStyle(fontSize: 12, color: AppTheme.muted)),
                const SizedBox(height: 10),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final d in devices)
                    ActionChip(
                      avatar: const Icon(Icons.phone_android_outlined, size: 16),
                      label: Text(
                        (d['installs'] as int? ?? 0) > 0
                            ? '${d['device']} · ${d['installs']} devices · ${d['count']} ev'
                            : '${d['device']} · ${d['count']} ev',
                        style: const TextStyle(fontSize: 12),
                      ),
                      onPressed: shared
                          ? null
                          : () => context.go(Uri(
                                path: '/p/${widget.projectId}/events',
                                queryParameters: {'device': '${d['device']}', 'type': 'errors'},
                              ).toString()),
                    ),
                ]),
              ],
            ),
          ),
        ],
        if (geo.isNotEmpty) ...[
          const SizedBox(height: 20),
          _collapsedCard(
            title: 'Affected countries',
            subtitle: _countriesPeek(geo),
            child: Wrap(spacing: 8, runSpacing: 8, children: [
              for (final g in geo)
                Chip(
                  avatar: CircleAvatar(child: Text('${g['country']}', style: const TextStyle(fontSize: 10))),
                  label: Text('${g['count']} events'),
                ),
            ]),
          ),
        ],
        if (events.isNotEmpty) ...[
          const SizedBox(height: 20),
          const Text('Latest event', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
          const SizedBox(height: 12),
          EventCard(
            event: events.first,
            onTap: shared ? null : () => context.push('/p/${widget.projectId}/events/${events.first['id']}'),
          ),
        ],
        if (events.length > 1) ...[
          const SizedBox(height: 20),
          const Text('Events', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
          const SizedBox(height: 12),
          ...events.skip(1).map((e) => EventCard(
                event: e,
                onTap: shared ? null : () => context.push('/p/${widget.projectId}/events/${e['id']}'),
              )),
        ],
        if (!shared) ...[
          const SizedBox(height: 20),
          SimilarIssuesPanel(
            load: () => _api.fetchSimilarIssues(widget.projectId, widget.issueId),
            onOpen: (i) => context.push('/p/${widget.projectId}/issues/${i['id']}'),
          ),
        ],
      ],
    );
  }

  Widget _whatHappened(Map<String, dynamic> issue, List<Map<String, dynamic>> events) {
    final summary = SmartIssueSummary.fromIssue(issue, events);
    final triage = _triageSection(issue);
    final route = issue['routeHealth'] is Map ? Map<String, dynamic>.from(issue['routeHealth'] as Map) : null;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('What happened', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
          const SizedBox(height: 12),
          Text(
            [
              if ((issue['topCountry'] as String?)?.isNotEmpty == true) 'Mostly from ${issue['topCountry']}',
              'Status: ${issue['status'] as String? ?? 'open'}',
            ].join(' · '),
            style: const TextStyle(fontSize: 13, color: AppTheme.muted),
          ),
          if (route != null) ...[
            const SizedBox(height: 16),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Icon(Icons.health_and_safety_outlined, size: 18, color: AppTheme.muted),
              const SizedBox(width: 8),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(Labels.routeHealthTitle(route), style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                  Text(
                    '${route['installs'] ?? 0} installs · ${route['failures'] ?? 0} failures',
                    style: const TextStyle(fontSize: 12, color: AppTheme.muted),
                  ),
                ]),
              ),
            ]),
          ],
          if (triage != null) ...[
            const SizedBox(height: 16),
            const Divider(height: 1),
            const SizedBox(height: 12),
            triage,
          ],
          if (summary.isRuleSpecific) ...[
            const SizedBox(height: 16),
            const Divider(height: 1),
            const SizedBox(height: 12),
            SmartSummaryCard(summary: summary, embedded: true),
          ],
        ]),
      ),
    );
  }

  Widget _collapsedCard({required String title, String? subtitle, required Widget child}) => Card(
        clipBehavior: Clip.antiAlias,
        child: ExpansionTile(
          title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
          subtitle: subtitle == null || subtitle.isEmpty
              ? null
              : Text(subtitle, style: const TextStyle(fontSize: 12, color: AppTheme.muted)),
          childrenPadding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          children: [child],
        ),
      );

  String _insightsPeek(Map<String, dynamic> insights) {
    final severity = (insights['severity'] as String?)?.trim();
    final culprit = insights['culprit'] as String?;
    final correlations = (insights['correlations'] as List?) ?? const [];
    return [
      if (severity != null && severity.isNotEmpty) '${severity.toUpperCase()} severity',
      if (culprit != null && culprit.isNotEmpty) 'source known',
      if (correlations.isNotEmpty) '${correlations.length} factors',
    ].join(' · ');
  }

  String _devicesPeek(List<Map<String, dynamic>> devices) {
    final top = devices.first['device']?.toString();
    final n = devices.length;
    if (top == null || top.isEmpty) return n == 1 ? '1 device' : '$n devices';
    return n == 1 ? top : '$n devices · top $top';
  }

  String _countriesPeek(List<Map<String, dynamic>> geo) {
    final top = geo.first['country']?.toString();
    final n = geo.length;
    if (top == null || top.isEmpty) return n == 1 ? '1 country' : '$n countries';
    return n == 1 ? top : '$n countries · top $top';
  }

  bool _breakdownHasRows(Map<String, dynamic> breakdown) {
    for (final key in ['kinds', 'statuses', 'connectivity', 'countries']) {
      final rows = breakdown[key];
      if (rows is List && rows.isNotEmpty) return true;
    }
    return false;
  }

  String _memberLabel(Map<String, dynamic> m) {
    final name = (m['displayName'] as String?)?.trim();
    return name != null && name.isNotEmpty ? '$name (${m['email']})' : '${m['email']}';
  }

  Widget _networkBreakdownCard(Map<String, dynamic> breakdown) {
    Widget group(String title, dynamic rows) {
      final items = rows is List ? rows.whereType<Map>().toList() : const <Map>[];
      if (items.isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: AppTheme.muted)),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final item in items)
                Chip(label: Text('${item['key']} · ${item['count']}', style: const TextStyle(fontSize: 12))),
            ],
          ),
        ]),
      );
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Network details', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
          const SizedBox(height: 12),
          group('Failure kinds', breakdown['kinds']),
          group('Status codes', breakdown['statuses']),
          group('Connectivity', breakdown['connectivity']),
          group('Countries', breakdown['countries']),
        ]),
      ),
    );
  }

  Widget _assigneeCard(Map<String, dynamic> issue, {bool embedded = false}) {
    final current = issue['assigneeUserId'] as String?;
    final hasCurrent = current != null && _members.any((m) => m['userId'] == current);
    final suggested = issue['suggestedAssignee'] as String?;
    final suggestedId = suggested == null
        ? null
        : _members
            .where((m) => m['userId'] == suggested || '${m['email']}'.toLowerCase() == suggested.toLowerCase())
            .firstOrNull?['userId'] as String?;
    final body = Padding(
        padding: EdgeInsets.fromLTRB(16, embedded ? 12 : 16, 16, embedded ? 12 : 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.person_outline, size: 20, color: AppTheme.muted),
            const SizedBox(width: 12),
            const Text('Assignee', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
            const Spacer(),
            DropdownButton<String?>(
              value: hasCurrent ? current : null,
              hint: const Text('Unassigned'),
              onChanged: _updating ? null : _assign,
              items: [
                const DropdownMenuItem<String?>(value: null, child: Text('Unassigned')),
                for (final m in _members)
                  DropdownMenuItem<String?>(value: m['userId'] as String, child: Text(_memberLabel(m))),
              ],
            ),
          ]),
          if (suggested != null && (suggestedId == null || suggestedId != current))
            Row(children: [
              Expanded(
                child: Text(
                  'Suggested: $suggested${issue['suggestedOwnerPrefix'] != null ? ' (matches ${issue['suggestedOwnerPrefix']})' : ''}',
                  style: const TextStyle(fontSize: 12, color: AppTheme.muted),
                ),
              ),
              if (suggestedId != null)
                TextButton(onPressed: _updating ? null : () => _assign(suggestedId), child: const Text('Assign')),
            ]),
        ]),
      );
    if (embedded) return body;
    return Card(child: body);
  }

  Widget _notesCard(Map<String, dynamic> issue, {bool embedded = false}) {
    final notes = (issue['notes'] as List?)?.cast<Map<String, dynamic>>() ?? const [];
    final body = Padding(
        padding: EdgeInsets.fromLTRB(16, embedded ? 12 : 16, 16, embedded ? 12 : 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Notes', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
          const SizedBox(height: 8),
          if (notes.isEmpty)
            const Text('No notes yet', style: TextStyle(color: AppTheme.muted, fontSize: 13))
          else
            for (final n in notes) ...[
              Text(n['body'] as String? ?? '', style: const TextStyle(fontSize: 14)),
              Text(
                '${n['authorName'] ?? n['authorEmail'] ?? 'Unknown'} · ${_noteTime(n['createdAt'] as String?)}',
                style: const TextStyle(fontSize: 11, color: AppTheme.muted),
              ),
              const Divider(height: 20),
            ],
          if (notes.isEmpty) const SizedBox(height: 8),
          Row(children: [
            Expanded(
              child: TextField(
                controller: _noteCtrl,
                minLines: 1,
                maxLines: 4,
                decoration: const InputDecoration(
                  labelText: 'Note',
                  hintText: 'Add a note…',
                  isDense: true,
                ),
                onSubmitted: (_) => _addNote(),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: _addingNote ? null : _addNote,
              child: _addingNote
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('Add'),
            ),
          ]),
        ]),
    );
    if (embedded) return body;
    return Card(child: body);
  }

  String _noteTime(String? iso) {
    final d = DateTime.tryParse(iso ?? '');
    return d == null ? '' : DateFormat.yMMMd().add_jm().format(d.toLocal());
  }

  Color _sevColor(String s) => switch (s) {
        'high' => AppTheme.error,
        'medium' => AppTheme.warning,
        _ => AppTheme.muted,
      };

  Widget _insightsCard(Map<String, dynamic> insights) {
    final severity = insights['severity'] as String? ?? 'low';
    final reasons = (insights['severityReasons'] as List?)?.cast<String>() ?? const [];
    final culprit = insights['culprit'] as String?;
    final correlations = (insights['correlations'] as List?)?.cast<Map>() ?? const [];
    final color = _sevColor(severity);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.auto_awesome, size: 18, color: AppTheme.muted),
            const SizedBox(width: 8),
            const Text('Insights', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
            const Spacer(),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(color: color.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(20)),
              child: Text('${severity.toUpperCase()} severity',
                  style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 12)),
            ),
          ]),
          if (reasons.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(reasons.join(' · '), style: const TextStyle(fontSize: 12, color: AppTheme.muted)),
          ],
          if (culprit != null) ...[
            const SizedBox(height: 14),
            const Text('Likely source', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
            const SizedBox(height: 4),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: AppTheme.muted.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(8)),
              child: Text(maskUrlOrPath(culprit), style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
            ),
          ],
          if (correlations.isNotEmpty) ...[
            const SizedBox(height: 14),
            const Text('Common factors', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
            const SizedBox(height: 6),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final c in correlations)
                Chip(
                  visualDensity: VisualDensity.compact,
                  label: Text('${c['label']}: ${c['value']} · ${((c['ratio'] as num) * 100).round()}%',
                      style: const TextStyle(fontSize: 12)),
                ),
            ]),
          ],
    ]);
  }

  /// Server triage signals (priority, spike, noise, first release, diagnosis brief); null when none are set.
  Widget? _triageSection(Map<String, dynamic> issue) {
    final priority = issue['priority'] as int?;
    final reasons = (issue['priorityReasons'] as List?)?.cast<String>() ?? const [];
    final spikeAt = DateTime.tryParse(issue['spikeAt'] as String? ?? '');
    final noise = issue['noiseReason'] as String?;
    final release = issue['firstRelease'] as String?;
    final summary = issue['summary'] as String?;
    final cause = issue['likelyCause'] as String?;
    final culprit = issue['culprit'] as String?;
    final autoReason = issue['autoStatusReason'] as String?;
    final autoAt = DateTime.tryParse(issue['autoStatusAt'] as String? ?? '');
    final rows = <(String, String)>[
      if (autoReason != null)
        ('Auto status', [autoReason, if (autoAt != null) DateFormat.yMMMd().add_jm().format(autoAt.toLocal())].join(' · ')),
      if (culprit != null) (Labels.whereItHappens.label, maskUrlOrPath(culprit)),
      if (spikeAt != null) ('Spike', DateFormat.yMMMd().add_jm().format(spikeAt.toLocal())),
      if (noise != null) ('Noise', noise.replaceAll('_', ' ')),
      if (release != null) ('First release', release),
      if (summary != null) ('Summary', summary),
      if (cause != null) ('Likely cause', cause),
    ];
    if (priority == null && rows.isEmpty) return null;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.low_priority, size: 18, color: AppTheme.muted),
            const SizedBox(width: 8),
            const Text('Triage', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
            const Spacer(),
            if (priority != null)
              Text('Priority $priority',
                  style: TextStyle(color: priorityColor(priority), fontWeight: FontWeight.w700, fontSize: 12)),
          ]),
          if (reasons.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(reasons.join(' · '), style: const TextStyle(fontSize: 12, color: AppTheme.muted)),
          ],
          for (final (label, value) in rows) ...[
            const SizedBox(height: 10),
            Text(label, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
            SelectableText(value, style: const TextStyle(fontSize: 13)),
          ],
    ]);
  }
}
