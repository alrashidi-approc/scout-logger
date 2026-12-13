import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../services/api_client.dart';
import '../services/dashboard_log_service.dart';
import '../services/screen_cache.dart';
import '../theme/app_theme.dart';
import '../utils/date_range.dart';
import '../utils/friction_view.dart';
import '../utils/responsive.dart';
import '../utils/screen_load.dart';
import '../utils/user_identity.dart';
import '../widgets/filter_bar.dart';
import '../widgets/page_header.dart';
import '../widgets/period_picker.dart';
import '../widgets/stat_card.dart';

class FrictionScreen extends StatefulWidget {
  const FrictionScreen({
    super.key,
    required this.projectId,
    this.initialPeriod = const PeriodFilter.days(7),
  });

  final String projectId;
  final PeriodFilter initialPeriod;

  @override
  State<FrictionScreen> createState() => _FrictionScreenState();
}

class _FrictionScreenState extends State<FrictionScreen> {
  final _api = ScoutApi();
  Map<String, dynamic> _friction = {};
  Map<String, Map<String, dynamic>> _sessionsById = {};
  bool _loading = true;
  bool _refreshing = false;
  bool _hasData = false;
  Object? _error;
  late PeriodFilter _period = widget.initialPeriod;

  String get _cacheKey => screenCacheKey('friction', projectId: widget.projectId, period: _period);

  List<Map<String, dynamic>> get _rows => jsonListMaps(_friction['sessions']);

  Map<String, dynamic> get _byKind => jsonMap(_friction['byKind']);

  @override
  void initState() {
    super.initState();
    if (!_restore()) _load();
  }

  bool _restore() {
    final cached = ScreenCache.instance.read<Map<String, Object>>(_cacheKey);
    if (cached == null) return false;
    final friction = cached['friction'];
    final sessions = cached['sessionsById'];
    if (friction is! Map || sessions is! Map) return false;
    _friction = Map<String, dynamic>.from(friction);
    _sessionsById = {
      for (final e in sessions.entries)
        if (e.value is Map) e.key.toString(): Map<String, dynamic>.from(e.value as Map),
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
      final friction = await _api.fetchFriction(widget.projectId, period: _period);
      var sessionsById = <String, Map<String, dynamic>>{};
      try {
        final sessions = await _api.fetchSessions(widget.projectId, period: _period, limit: 100);
        sessionsById = {
          for (final s in sessions)
            if (s['id'] != null) '${s['id']}': s,
        };
      } catch (_) {}
      ScreenCache.instance.write(_cacheKey, {'friction': friction, 'sessionsById': sessionsById});
      if (mounted) {
        setState(() {
          _friction = friction;
          _sessionsById = sessionsById;
          _hasData = true;
          _loading = false;
          _refreshing = false;
        });
      }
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

  void _setPeriod(PeriodFilter p) {
    _period = p;
    context.go(Uri(path: '/p/${widget.projectId}/friction', queryParameters: p.toQuery()).toString());
    if (_restore()) {
      setState(() {});
    } else {
      _load();
    }
  }

  String _fmtDur(dynamic ms) {
    if (ms == null) return '—';
    final sec = ((ms is num ? ms.toInt() : int.tryParse('$ms')) ?? 0) ~/ 1000;
    if (sec < 60) return '${sec}s';
    return '${sec ~/ 60}m ${sec % 60}s';
  }

  void _openPeriodPicker() => showPeriodPicker(context, current: _period, onSelected: _setPeriod);

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: pageInsets(context, top: pagePad(context)),
        child: PageHeader(
          title: 'Friction',
          subtitle: '${_friction['frictionSessions'] ?? rows.length} sessions',
          period: _period,
          onPeriodTap: _openPeriodPicker,
          actions: [IconButton(onPressed: _load, icon: const Icon(Icons.refresh))],
        ),
      ),
      Padding(padding: pageInsets(context, top: 12), child: FilterBar(period: _period, onPeriodChanged: _setPeriod)),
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
                      value: '${_friction['frictionSessions'] ?? rows.length}',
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
                if (rows.isEmpty)
                  const EmptyState(
                    icon: Icons.report_gmailerrorred_outlined,
                    title: 'No friction sessions',
                    subtitle: 'No navigation loops, long waits, or failed drop-offs in this period.',
                  )
                else
                  for (final row in rows) _sessionTile(row),
              ],
            ),
          ),
        ),
      ),
    ]);
  }

  Widget _sessionTile(Map<String, dynamic> row) {
    final id = row['id']?.toString() ?? '';
    final session = _sessionsById[id];
    final started = DateTime.tryParse(session?['startedAt'] as String? ?? '');
    final open = session != null && (session['isActive'] == true || session['endedAt'] == null);
    final summary = session?['summary'] is Map ? Map<String, dynamic>.from(session!['summary'] as Map) : null;
    final guest = session?['isGuest'] == true || isGuestAppUser(userId: session?['userId']?.toString());
    final kinds = [for (final k in (row['kinds'] as List? ?? const [])) k.toString()];
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: AppTheme.panel,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: open ? AppTheme.primary.withValues(alpha: 0.4) : AppTheme.border),
      ),
      child: ListTile(
        onTap: id.isEmpty ? null : () => context.push('/p/${widget.projectId}/sessions/$id'),
        leading: Icon(open ? Icons.sensors : Icons.report_gmailerrorred_outlined, color: open ? AppTheme.primary : AppTheme.warning),
        title: Text(
          started != null ? DateFormat('MMM d · HH:mm:ss').format(started.toLocal()) : id,
          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
        ),
        subtitle: Text(
          [
            if (session?['userId'] != null) guest ? 'Guest device' : 'Logged-in · ${session!['userId']}',
            if (session?['release'] != null) '${session!['release']}',
            if (session != null) _fmtDur(session['durationMs']),
            if (summary != null) '${summary['screensVisited'] ?? 0} screens',
            if (kinds.isNotEmpty) kinds.map(frictionKindLabel).join(', '),
          ].join(' · '),
          style: const TextStyle(fontSize: 12, color: AppTheme.muted),
        ),
        trailing: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          const Text('FRICTION', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: AppTheme.warning)),
          if (open) const Text('LIVE', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: AppTheme.primary)),
          const Icon(Icons.chevron_right, size: 18, color: AppTheme.muted),
        ]),
      ),
    );
  }
}
