import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:scout_models/scout_models.dart';

import '../services/api_client.dart';
import '../services/auth_service.dart';
import '../services/dashboard_log_service.dart';
import '../services/period_state.dart';
import '../services/project_access_service.dart';
import '../services/screen_cache.dart';
import '../theme/app_theme.dart';
import '../utils/clipboard.dart';
import '../utils/date_range.dart';
import '../utils/download_file.dart';
import '../utils/friction_view.dart';
import '../utils/labels.dart';
import '../utils/responsive.dart';
import '../utils/screen_load.dart';
import '../widgets/page_header.dart';
import '../widgets/ui/delta_pill.dart';
import '../widgets/ui/scout_chip.dart';
import '../widgets/ui/scout_segmented.dart';
import '../widgets/ui/severity_badge.dart';

class FrictionScreen extends StatefulWidget {
  const FrictionScreen({
    super.key,
    required this.projectId,
    this.initialPeriod = PeriodState.defaultPeriod,
  });

  final String projectId;
  final PeriodFilter initialPeriod;

  @override
  State<FrictionScreen> createState() => _FrictionScreenState();
}

class _FrictionScreenState extends State<FrictionScreen> {
  final _api = ScoutApi();
  Map<String, dynamic> _friction = {};
  Map<String, dynamic> _previousFriction = {};
  Map<String, int> _previousGroupCounts = {};
  final Set<String> _expanded = {};
  final Set<String> _showAll = {};
  final Set<String> _kindFilter = {};
  bool _highImpactOnly = true;
  bool _loading = true;
  bool _refreshing = false;
  bool _hasData = false;
  bool _acting = false;
  Object? _error;
  late PeriodFilter _period = widget.initialPeriod;
  bool _ignoreGlobalPeriod = false;

  String get _cacheKey =>
      screenCacheKey('friction', projectId: widget.projectId, period: _period);

  List<Map<String, dynamic>> get _rows => jsonListMaps(_friction['sessions']);

  Map<String, dynamic> get _byKind => jsonMap(_friction['byKind']);

  List<Map<String, dynamic>> get _summaries {
    final raw = _friction['groups'];
    if (raw is List && raw.isNotEmpty) {
      return [
        for (final g in raw)
          if (g is Map) Map<String, dynamic>.from(g),
      ];
    }
    return summarizeFrictionGroups(
      _rows,
      totalSessions: _friction['totalSessions'] as int? ?? 0,
      previousCounts: _previousGroupCounts,
    );
  }

  List<Map<String, dynamic>> get _rankedSummaries =>
      applyFrictionPreviousCounts(
        _summaries,
        _previousGroupCounts,
        totalSessions: _friction['totalSessions'] as int? ?? 0,
      );

  bool get _canEditSettings {
    final auth = AuthService.instance;
    if (auth.isAdmin || auth.isPlatformOwner) return true;
    final role = ProjectAccessService.instance.role(widget.projectId);
    return role == 'owner' ||
        role == 'admin' ||
        role == 'member' ||
        role == 'developer' ||
        role == 'qa' ||
        role == 'project_manager';
  }

  @override
  void initState() {
    super.initState();
    PeriodState.instance.addListener(_onGlobalPeriod);
    if (_period != PeriodState.instance.period) {
      _ignoreGlobalPeriod = true;
      PeriodState.instance.setPeriod(_period);
      _ignoreGlobalPeriod = false;
    }
    if (!_restore()) _load();
  }

  @override
  void dispose() {
    PeriodState.instance.removeListener(_onGlobalPeriod);
    super.dispose();
  }

  void _onGlobalPeriod() {
    if (!mounted || _ignoreGlobalPeriod) return;
    final next = PeriodState.instance.period;
    if (next == _period) return;
    _period = next;
    context.go(Uri(
            path: '/p/${widget.projectId}/friction',
            queryParameters: next.toQuery())
        .toString());
    if (_restore()) {
      setState(() {});
    } else {
      _load();
    }
  }

  bool _restore() {
    final cached = ScreenCache.instance.read<Map<String, Object>>(_cacheKey);
    if (cached == null) return false;
    final friction = cached['friction'];
    final previousSummary = cached['previousFriction'];
    final previous = cached['previousGroupCounts'];
    if (friction is! Map) return false;
    _friction = Map<String, dynamic>.from(friction);
    _previousFriction = previousSummary is Map
        ? Map<String, dynamic>.from(previousSummary)
        : {};
    _previousGroupCounts = {
      if (previous is Map)
        for (final e in previous.entries)
          e.key.toString(): (e.value as num?)?.toInt() ?? 0,
    };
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
      final previousPeriod = frictionPreviousPeriod(_period);
      final results = await Future.wait([
        withScreenLoadTimeout(
            _api.fetchFriction(widget.projectId, period: _period)),
        withScreenLoadTimeout(
            _api.fetchFriction(widget.projectId, period: previousPeriod)),
      ]);
      if (!mounted) return;
      final friction = results[0];
      final previous = results[1];
      final previousCounts =
          frictionGroupCounts(jsonListMaps(previous['sessions']));
      setState(() {
        _friction = friction;
        _previousFriction = previous;
        _previousGroupCounts = previousCounts;
        _hasData = true;
        _loading = false;
        _refreshing = false;
      });
      ScreenCache.instance.write(_cacheKey, {
        'friction': friction,
        'previousFriction': previous,
        'previousGroupCounts': previousCounts,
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

  Future<void> _exportMarkdown() async {
    var name = widget.projectId;
    try {
      final projects = await _api.fetchProjects();
      name = projects.firstWhere((p) => p['id'] == widget.projectId,
              orElse: () => const {})['name'] as String? ??
          name;
    } catch (_) {}
    final md = frictionMarkdownDump(
      projectName: name,
      periodLabel: _period.displayLabel(),
      summary: _friction,
    );
    final slug = name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-');
    final file = 'user-friction-$slug.md';
    final saved = await downloadTextFile(file, md, mimeType: 'text/markdown');
    if (!mounted) return;
    if (saved) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Saved $file')));
    } else {
      await copyWithFeedback(context, md, message: 'Friction markdown copied');
    }
  }

  Future<bool> _confirm(String title, String body) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Confirm')),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _markExpected(Map<String, dynamic> group) async {
    final path = '${group['screen']}';
    final method = _groupMethod(group);
    if (!await _confirm('Mark as expected',
        'Silence $method $path in User Friction for this project?')) {
      return;
    }
    setState(() => _acting = true);
    try {
      final settings = await _api.fetchProjectSettings(widget.projectId);
      final sdk = jsonMap(settings['sdk']);
      final current =
          normalizeExpectedNetworkResponses(sdk['expectedNetworkResponses']);
      final next = upsertExpectedNetworkResponse(
        current,
        ExpectedNetworkResponse(
            method: method,
            path: path,
            outcomes: const ['any'],
            label: 'Marked expected from Friction'),
      );
      final friction = jsonMap(settings['friction']);
      final ignored = [
        for (final e in (friction['ignoredEndpoints'] as List? ?? const []))
          '$e',
      ];
      final normalized = normalizeRoute(path);
      final slowSuccess = frictionGroupIsSlowSuccess(group);
      await _api.updateProjectSettings(widget.projectId, {
        'sdk': {
          'expectedNetworkResponses': [for (final r in next) r.toJson()]
        },
        if (slowSuccess)
          'friction': {
            ...friction,
            'ignoredEndpoints':
                {...ignored, if (normalized.isNotEmpty) normalized}.toList(),
          },
      });
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Marked $path as expected'),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () async {
            await _api.updateProjectSettings(widget.projectId, {
              'sdk': {
                'expectedNetworkResponses': [
                  for (final r in current) r.toJson()
                ]
              },
              'friction': friction,
            });
            if (mounted) await _load();
          },
        ),
      ));
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(formatLoadError(e))));
      }
    } finally {
      if (mounted) setState(() => _acting = false);
    }
  }

  Future<void> _treatAsHub(Map<String, dynamic> group) async {
    final screen = '${group['screen']}';
    if (!await _confirm(
        'Treat as hub', 'Stop flagging navigation loops on $screen?')) {
      return;
    }
    setState(() => _acting = true);
    try {
      final settings = await _api.fetchProjectSettings(widget.projectId);
      final friction = jsonMap(settings['friction']);
      final hubs = {
        for (final e in (friction['hubScreens'] as List? ?? const [])) '$e',
        screen,
      };
      await _api.updateProjectSettings(widget.projectId, {
        'friction': {...friction, 'hubScreens': hubs.toList()},
      });
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('$screen treated as a hub'),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () async {
            await _api.updateProjectSettings(
                widget.projectId, {'friction': friction});
            if (mounted) await _load();
          },
        ),
      ));
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(formatLoadError(e))));
      }
    } finally {
      if (mounted) setState(() => _acting = false);
    }
  }

  String _groupMethod(Map<String, dynamic> group) {
    for (final id in (group['sessionIds'] as List? ?? const [])) {
      final method =
          '${_signalForSession('$id', group)?['method'] ?? ''}'.trim();
      if (method.isNotEmpty) return method.toUpperCase();
    }
    return '*';
  }

  Map<String, dynamic>? _sessionRow(String id) {
    for (final row in _rows) {
      if ('${row['id']}' == id) return row;
    }
    return null;
  }

  Map<String, dynamic>? _signalForSession(
      String id, Map<String, dynamic> group) {
    final row = _sessionRow(id);
    if (row == null) return null;
    for (final raw in (row['signals'] as List? ?? const [])) {
      if (raw is! Map) continue;
      final s = Map<String, dynamic>.from(raw);
      if ('${s['kind']}' == '${group['kind']}' &&
          frictionSignalScreen(s) == '${group['screen']}') {
        return s;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final summaries = _rankedSummaries;
    final visible = filterFrictionGroups(summaries,
        kinds: _kindFilter, highImpactOnly: _highImpactOnly);
    final hidden = _highImpactOnly
        ? hiddenLowImpactGroupCount(summaries, kinds: _kindFilter)
        : 0;
    final frictionSessions =
        _friction['frictionSessions'] as int? ?? _rows.length;
    final totalSessions = _friction['totalSessions'] as int? ?? 0;
    final rate = totalSessions == 0 ? 0.0 : frictionSessions / totalSessions;
    final rateLabel = '${(rate * 100).toStringAsFixed(1)}%';
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: pageInsets(context, top: pagePad(context)),
        child: PageHeader(
          title: Labels.userFriction.label,
          subtitle:
              '${_period.displayLabel()} · $frictionSessions of $totalSessions sessions ($rateLabel) · ${visible.length} groups',
          period: _period,
          actions: [
            IconButton(
              tooltip: 'Download markdown dump',
              onPressed: _hasData ? _exportMarkdown : null,
              icon: const Icon(Icons.download_outlined),
            ),
            IconButton(onPressed: _load, icon: const Icon(Icons.refresh)),
          ],
        ),
      ),
      Expanded(
        child: AsyncScreenBody(
          loading: _loading,
          refreshing: _refreshing,
          error: _error,
          onRetry: _load,
          placeholderLayout: PlaceholderLayout.list,
          builder: (context) => RefreshIndicator(
            onRefresh: _load,
            child: ListView(
              key: PageStorageKey('friction-${widget.projectId}'),
              padding: pageInsets(context, top: 12, bottom: pagePad(context)),
              children: [
                _summaryCard(frictionSessions, totalSessions, rateLabel, rate),
                const SizedBox(height: 12),
                _filterBar(),
                if (hidden > 0) ...[
                  const SizedBox(height: 8),
                  Text('+$hidden low-impact groups',
                      style:
                          const TextStyle(fontSize: 12, color: AppTheme.muted)),
                ],
                const SizedBox(height: 16),
                if (visible.isEmpty)
                  const EmptyState(
                    icon: Icons.report_gmailerrorred_outlined,
                    title: 'No friction sessions',
                    subtitle:
                        'No stuck loads, navigation loops, or failed drop-offs in this period.',
                  )
                else
                  for (final group in visible) _groupCard(group),
              ],
            ),
          ),
        ),
      ),
    ]);
  }

  Widget _summaryCard(
      int frictionSessions, int totalSessions, String rateLabel, double rate) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.panel,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.border),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '$frictionSessions of $totalSessions sessions · $rateLabel',
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
            ),
          ),
          if (_previousFriction.isNotEmpty)
            DeltaPill(
              label: _rateDeltaLabel(rate),
              tone: _rateDeltaTone(rate),
            ),
        ],
      ),
    );
  }

  String _rateDeltaLabel(double rate) {
    final prevFlagged = _previousFriction['frictionSessions'] as int? ?? 0;
    final prevTotal = _previousFriction['totalSessions'] as int? ?? 0;
    final prevRate = prevTotal == 0 ? 0.0 : prevFlagged / prevTotal;
    final delta = ((rate - prevRate) * 100);
    final abs = delta.abs().toStringAsFixed(1);
    if (delta.abs() < 0.05) return 'same vs prior';
    return delta > 0 ? '▲ $abs pp vs prior' : '▼ $abs pp vs prior';
  }

  DeltaTone _rateDeltaTone(double rate) {
    final prevFlagged = _previousFriction['frictionSessions'] as int? ?? 0;
    final prevTotal = _previousFriction['totalSessions'] as int? ?? 0;
    final prevRate = prevTotal == 0 ? 0.0 : prevFlagged / prevTotal;
    if ((rate - prevRate).abs() < 0.0005) return DeltaTone.neutral;
    return rate > prevRate ? DeltaTone.bad : DeltaTone.ok;
  }

  Widget _filterBar() {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        FilterChip(
          label: const Text('All'),
          selected: _kindFilter.isEmpty,
          onSelected: (_) => setState(_kindFilter.clear),
        ),
        for (final kind in frictionKpiKinds(_byKind))
          FilterChip(
            label: Text('${frictionKindLabel(kind)} · ${_byKind[kind] ?? 0}'),
            selected: _kindFilter.contains(kind),
            onSelected: (on) => setState(() {
              if (on) {
                _kindFilter.add(kind);
              } else {
                _kindFilter.remove(kind);
              }
            }),
          ),
        ScoutSegmented<bool>(
          compactHeight: true,
          value: _highImpactOnly,
          onChanged: (v) => setState(() => _highImpactOnly = v),
          options: const [
            ScoutSegmentOption(value: true, label: 'High impact'),
            ScoutSegmentOption(value: false, label: 'All'),
          ],
        ),
      ],
    );
  }

  Widget _groupCard(Map<String, dynamic> group) {
    final key = '${group['screen']}|${group['kind']}';
    final open = _expanded.contains(key);
    final severity =
        parseScoutSeverity('${group['severity']}') ?? ScoutSeverity.low;
    final previous = _previousGroupCounts[key] ??
        (group['previousSessionCount'] as num?)?.toInt() ??
        0;
    final count = (group['sessionCount'] as num?)?.toInt() ?? 0;
    final delta = count - previous;
    final chips = frictionGroupEvidenceChips(group);
    final ids = [
      for (final id in (group['sessionIds'] as List? ?? const [])) '$id',
    ];
    final sorted = sortFrictionSessionIds(
      ids,
      _rows,
      FrictionGroup(
          screen: '${group['screen']}',
          kind: '${group['kind']}',
          sessionIds: ids),
    );
    final showAll = _showAll.contains(key);
    final shown = showAll ? sorted : sorted.take(5).toList();
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: AppTheme.panel,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () => setState(() {
              if (open) {
                _expanded.remove(key);
              } else {
                _expanded.add(key);
              }
            }),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      SeverityBadge(
                        severity: severity,
                        label: switch ('${group['severity']}') {
                          'critical' => 'Critical',
                          'warning' => 'Warning',
                          _ => 'Info',
                        },
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${group['screen']} · ${frictionKindLabel('${group['kind']}')}',
                          style: const TextStyle(
                              fontWeight: FontWeight.w700, fontSize: 13),
                        ),
                      ),
                      Text('$count',
                          style: const TextStyle(fontWeight: FontWeight.w800)),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '${group['diagnosis'] ?? frictionGroupDiagnosis(group)}',
                    style: const TextStyle(fontSize: 12, color: AppTheme.muted),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      DeltaPill(
                        label: delta > 0
                            ? '▲ $delta vs prior'
                            : delta < 0
                                ? '▼ ${delta.abs()} vs prior'
                                : 'same vs prior',
                        tone: delta > 0
                            ? DeltaTone.bad
                            : (delta < 0 ? DeltaTone.ok : DeltaTone.neutral),
                      ),
                      for (final chip in chips.take(4)) ScoutChip(label: chip),
                    ],
                  ),
                  if (_canEditSettings) ...[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      children: [
                        if (frictionGroupIsEndpoint(group) &&
                            {
                              'slow_request',
                              'silent_failure',
                              'rate_anomaly',
                              'drop_off'
                            }.contains('${group['kind']}'))
                          TextButton(
                            onPressed:
                                _acting ? null : () => _markExpected(group),
                            child: const Text('Mark as expected'),
                          ),
                        if ('${group['kind']}' == 'nav_loop')
                          TextButton(
                            onPressed:
                                _acting ? null : () => _treatAsHub(group),
                            child: const Text('Treat as hub'),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (open) ...[
            const Divider(height: 1),
            for (final id in shown) _sessionTile(id, group),
            if (!showAll && sorted.length > 5)
              TextButton(
                onPressed: () => setState(() => _showAll.add(key)),
                child: Text('Show all ${sorted.length} sessions'),
              ),
          ],
        ],
      ),
    );
  }

  Widget _sessionTile(String id, Map<String, dynamic> group) {
    final row = _sessionRow(id);
    final signal = _signalForSession(id, group);
    final title = frictionSessionTitle(session: row, signal: signal);
    final chips =
        frictionSessionEvidenceChips(signal, durationMs: row?['durationMs']);
    return ListTile(
      onTap: () => context.push('/p/${widget.projectId}/sessions/$id'),
      dense: true,
      title: Tooltip(
        message: id,
        child: Text(title,
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12)),
      ),
      subtitle: chips.isEmpty
          ? null
          : Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [for (final c in chips) ScoutChip(label: c)]),
            ),
      trailing:
          const Icon(Icons.chevron_right, size: 18, color: AppTheme.muted),
    );
  }
}
