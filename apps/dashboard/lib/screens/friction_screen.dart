import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../services/api_client.dart';
import '../services/dashboard_log_service.dart';
import '../services/period_state.dart';
import '../services/screen_cache.dart';
import '../utils/labels.dart';
import '../theme/app_theme.dart';
import '../utils/date_range.dart';
import '../utils/friction_view.dart';
import '../utils/responsive.dart';
import '../utils/screen_load.dart';
import '../utils/user_identity.dart';
import '../widgets/page_header.dart';
import '../widgets/stat_card.dart';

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
  Map<String, int> _previousGroupCounts = {};
  Map<String, Map<String, dynamic>> _sessionsById = {};
  final Set<String> _expanded = {};
  bool _loading = true;
  bool _refreshing = false;
  bool _hasData = false;
  Object? _error;
  late PeriodFilter _period = widget.initialPeriod;
  bool _ignoreGlobalPeriod = false;

  String get _cacheKey => screenCacheKey('friction', projectId: widget.projectId, period: _period);

  List<Map<String, dynamic>> get _rows => jsonListMaps(_friction['sessions']);

  Map<String, dynamic> get _byKind => jsonMap(_friction['byKind']);

  List<FrictionGroup> get _groups =>
      attachFrictionPreviousCounts(groupFrictionSessions(_rows), _previousGroupCounts);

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
    context.go(Uri(path: '/p/${widget.projectId}/friction', queryParameters: next.toQuery()).toString());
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
    final sessions = cached['sessionsById'];
    final previous = cached['previousGroupCounts'];
    if (friction is! Map || sessions is! Map) return false;
    _friction = Map<String, dynamic>.from(friction);
    _sessionsById = {
      for (final e in sessions.entries)
        if (e.value is Map) e.key.toString(): Map<String, dynamic>.from(e.value as Map),
    };
    _previousGroupCounts = {
      if (previous is Map)
        for (final e in previous.entries) e.key.toString(): (e.value as num?)?.toInt() ?? 0,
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
        withScreenLoadTimeout(_api.fetchFriction(widget.projectId, period: _period)),
        withScreenLoadTimeout(_api.fetchFriction(widget.projectId, period: previousPeriod)),
      ]);
      if (!mounted) return;
      final friction = results[0];
      final previous = results[1];
      final previousCounts = frictionGroupCounts(jsonListMaps(previous['sessions']));
      setState(() {
        _friction = friction;
        _previousGroupCounts = previousCounts;
        _hasData = true;
        _loading = false;
        _refreshing = false;
      });
      ScreenCache.instance.write(_cacheKey, {
        'friction': friction,
        'sessionsById': _sessionsById,
        'previousGroupCounts': previousCounts,
      });
      unawaited(_loadSessionsEnrichment());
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

  Future<void> _loadSessionsEnrichment() async {
    try {
      final sessions = await _api.fetchSessions(widget.projectId, period: _period, limit: 100);
      final sessionsById = {
        for (final s in sessions)
          if (s['id'] != null) '${s['id']}': s,
      };
      if (!mounted) return;
      setState(() => _sessionsById = sessionsById);
      ScreenCache.instance.write(_cacheKey, {
        'friction': _friction,
        'sessionsById': sessionsById,
        'previousGroupCounts': _previousGroupCounts,
      });
    } catch (_) {}
  }

  String _fmtDur(dynamic ms) {
    if (ms == null) return '—';
    final sec = ((ms is num ? ms.toInt() : int.tryParse('$ms')) ?? 0) ~/ 1000;
    if (sec < 60) return '${sec}s';
    return '${sec ~/ 60}m ${sec % 60}s';
  }

  String _deltaLabel(FrictionGroup group) {
    final d = group.delta;
    if (d > 0) return '▲ $d vs prior';
    if (d < 0) return '▼ ${d.abs()} vs prior';
    return '● same vs prior';
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    final groups = _groups;
    final frictionSessions = _friction['frictionSessions'] as int? ?? rows.length;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: pageInsets(context, top: pagePad(context)),
        child: PageHeader(
          title: Labels.userFriction.label,
          subtitle: '${_period.displayLabel()} · $frictionSessions sessions · ${groups.length} groups',
          period: _period,
          actions: [IconButton(onPressed: _load, icon: const Icon(Icons.refresh))],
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
                KpiWrap(
                  children: [
                    StatCard(
                      label: 'Friction sessions',
                      value: '$frictionSessions',
                      icon: Icons.report_gmailerrorred_outlined,
                      color: AppTheme.warning,
                    ),
                    for (final kind in frictionKindLabels.keys)
                      StatCard(
                        label: frictionKindLabel(kind),
                        value: '${_byKind[kind] ?? 0}',
                        icon: Icons.warning_amber_outlined,
                        color: AppTheme.warning,
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                if (groups.isEmpty)
                  const EmptyState(
                    icon: Icons.report_gmailerrorred_outlined,
                    title: 'No friction sessions',
                    subtitle: 'No navigation loops, long waits, or failed drop-offs in this period.',
                  )
                else
                  for (final group in groups) _groupTile(group),
              ],
            ),
          ),
        ),
      ),
    ]);
  }

  Widget _groupTile(FrictionGroup group) {
    final open = _expanded.contains(group.key);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: AppTheme.panel,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.border),
      ),
      child: Column(
        children: [
          ListTile(
            onTap: () => setState(() {
              if (open) {
                _expanded.remove(group.key);
              } else {
                _expanded.add(group.key);
              }
            }),
            leading: Icon(open ? Icons.expand_more : Icons.chevron_right, color: AppTheme.warning),
            title: Text(
              '${group.screen} · ${frictionKindLabel(group.kind)}',
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
            ),
            subtitle: Text(
              '${group.sessionCount} sessions · ${_deltaLabel(group)}',
              style: const TextStyle(fontSize: 12, color: AppTheme.muted),
            ),
            trailing: Text(
              '${group.sessionCount}',
              style: const TextStyle(fontWeight: FontWeight.w800, color: AppTheme.warning),
            ),
          ),
          if (open) ...[
            const Divider(height: 1),
            for (final id in group.sessionIds) _sessionTile(id),
          ],
        ],
      ),
    );
  }

  Widget _sessionTile(String id) {
    final session = _sessionsById[id];
    final started = DateTime.tryParse(session?['startedAt'] as String? ?? '');
    final open = session != null && (session['isActive'] == true || session['endedAt'] == null);
    final summary = session?['summary'] is Map ? Map<String, dynamic>.from(session!['summary'] as Map) : null;
    final guest = session?['isGuest'] == true || isGuestAppUser(userId: session?['userId']?.toString());
    return ListTile(
      onTap: () => context.push('/p/${widget.projectId}/sessions/$id'),
      dense: true,
      leading: Icon(open ? Icons.sensors : Icons.timeline, color: open ? AppTheme.primary : AppTheme.muted, size: 20),
      title: Text(
        started != null ? DateFormat('MMM d · HH:mm:ss').format(started.toLocal()) : id,
        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
      ),
      subtitle: Text(
        [
          if (session?['userId'] != null) guest ? 'Guest device' : 'Logged-in · ${session!['userId']}',
          if (session?['release'] != null) '${session!['release']}',
          if (session != null) _fmtDur(session['durationMs']),
          if (summary != null) '${summary['screensVisited'] ?? 0} screens',
        ].join(' · '),
        style: const TextStyle(fontSize: 11, color: AppTheme.muted),
      ),
      trailing: const Icon(Icons.chevron_right, size: 18, color: AppTheme.muted),
    );
  }
}
