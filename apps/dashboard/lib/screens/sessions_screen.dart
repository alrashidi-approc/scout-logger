import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../services/dashboard_log_service.dart';
import '../services/api_client.dart';
import '../services/screen_cache.dart';
import '../theme/app_theme.dart';
import '../utils/date_range.dart';
import '../utils/responsive.dart';
import '../widgets/filter_bar.dart';
import '../utils/screen_load.dart';
import '../utils/friction_view.dart';
import '../utils/user_identity.dart';
import '../widgets/page_header.dart';
import '../widgets/period_picker.dart';

class SessionsScreen extends StatefulWidget {
  const SessionsScreen({
    super.key,
    required this.projectId,
    this.initialPeriod = const PeriodFilter.days(7),
    this.frictionOnly = false,
  });

  final String projectId;
  final PeriodFilter initialPeriod;
  final bool frictionOnly;

  @override
  State<SessionsScreen> createState() => _SessionsScreenState();
}

class _SessionsScreenState extends State<SessionsScreen> {
  static const _pageSize = 50;
  final _api = ScoutApi();
  final _scroll = ScrollController();
  List<Map<String, dynamic>> _sessions = [];
  Map<String, List<String>> _frictionKinds = {};
  bool _loading = true;
  bool _refreshing = false;
  bool _loadingMore = false;
  bool _hasMore = false;
  String? _cursor;
  bool _hasData = false;
  Object? _error;
  late PeriodFilter _period = widget.initialPeriod;

  String get _cacheKey => screenCacheKey(
        'sessions',
        projectId: widget.projectId,
        period: _period,
        extra: {'friction': widget.frictionOnly ? '1' : null},
      );

  List<Map<String, dynamic>> get _visibleSessions => widget.frictionOnly
      ? [for (final s in _sessions) if (_frictionKinds.containsKey(s['id']?.toString())) s]
      : _sessions;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    if (!_restore()) _load();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients || !_hasMore || _loadingMore || _loading) return;
    if (_scroll.position.pixels >= _scroll.position.maxScrollExtent - 240) _loadMore();
  }

  bool _restore() {
    final cached = ScreenCache.instance.read<Map<String, Object>>(_cacheKey);
    if (cached == null) return false;
    final sessions = cached['sessions'];
    final kinds = cached['frictionKinds'];
    if (sessions is! List || kinds is! Map) return false;
    _sessions = sessions.cast<Map<String, dynamic>>();
    _cursor = cached['cursor'] as String?;
    _hasMore = cached['hasMore'] == true;
    _frictionKinds = {
      for (final e in kinds.entries)
        e.key.toString(): (e.value as List).map((k) => k.toString()).toList(),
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
      final page = await _api.fetchSessionsPage(widget.projectId, period: _period, limit: _pageSize);
      final sessions = (page['sessions'] as List).cast<Map<String, dynamic>>();
      _hasMore = page['hasMore'] == true;
      _cursor = page['nextCursor'] as String?;
      var kinds = <String, List<String>>{};
      try {
        final friction = await _api.fetchFriction(widget.projectId, period: _period);
        for (final row in (friction['sessions'] as List? ?? const [])) {
          if (row is! Map) continue;
          final id = row['id']?.toString();
          if (id == null || id.isEmpty) continue;
          kinds[id] = [for (final k in (row['kinds'] as List? ?? const [])) k.toString()];
        }
      } catch (_) {}
      ScreenCache.instance.write(_cacheKey, {
        'sessions': sessions,
        'frictionKinds': kinds,
        'cursor': _cursor,
        'hasMore': _hasMore,
      });
      if (mounted) setState(() {
        _sessions = sessions;
        _frictionKinds = kinds;
        _hasData = true;
        _loading = false;

        _refreshing = false;
      });
    } catch (e) {
      DashboardLogService.record(projectId: widget.projectId, message: formatLoadError(e));
      if (mounted) setState(() {
        _error = e;
        _loading = false;

        _refreshing = false;
      });
    }
  }

  void _setPeriod(PeriodFilter p) {
    _period = p;
    context.go(Uri(
      path: '/p/${widget.projectId}/sessions',
      queryParameters: {...p.toQuery(), if (widget.frictionOnly) 'friction': '1'},
    ).toString());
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

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore || _cursor == null) return;
    setState(() => _loadingMore = true);
    try {
      final page = await _api.fetchSessionsPage(widget.projectId, period: _period, limit: _pageSize, cursor: _cursor);
      if (!mounted) return;
      final more = (page['sessions'] as List).cast<Map<String, dynamic>>();
      setState(() {
        _sessions = [..._sessions, ...more];
        _hasMore = page['hasMore'] == true;
        _cursor = page['nextCursor'] as String?;
        _loadingMore = false;
      });
      ScreenCache.instance.write(_cacheKey, {
        'sessions': _sessions,
        'frictionKinds': _frictionKinds,
        'cursor': _cursor,
        'hasMore': _hasMore,
      });
    } catch (_) {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  void _openPeriodPicker() => showPeriodPicker(context, current: _period, onSelected: _setPeriod);

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: pageInsets(context, top: pagePad(context)),
        child: PageHeader(
          title: widget.frictionOnly ? 'Friction sessions' : 'Sessions',
          subtitle: '${_visibleSessions.length} sessions',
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
          empty: !_loading && _visibleSessions.isEmpty
              ? EmptyState(
                  icon: Icons.play_circle_outline,
                  title: widget.frictionOnly ? 'No friction sessions' : 'No sessions yet',
                  subtitle: widget.frictionOnly
                      ? 'No navigation loops, long waits, or failed drop-offs in this period.'
                      : 'Sessions are recorded when your app sends session start/end events.',
                )
              : null,
          builder: (context) => RefreshIndicator(
            onRefresh: _load,
            child: ListView.builder(
              key: PageStorageKey('sessions-${widget.projectId}'),
              controller: _scroll,
              padding: pageInsets(context, top: 12, bottom: pagePad(context)),
              itemCount: _visibleSessions.length + (_hasMore ? 1 : 0),
              itemBuilder: (_, i) {
                if (i >= _visibleSessions.length) {
                  return Center(
                    child: TextButton(
                      onPressed: _loadingMore ? null : _loadMore,
                      child: Text(_loadingMore ? 'Loading…' : 'Load more'),
                    ),
                  );
                }
                final s = _visibleSessions[i];
                final started = DateTime.tryParse(s['startedAt'] as String? ?? '');
                final open = s['isActive'] == true || s['endedAt'] == null;
                final summary = s['summary'] is Map ? Map<String, dynamic>.from(s['summary'] as Map) : null;
                final guest = s['isGuest'] == true || isGuestAppUser(userId: s['userId']?.toString());
                final kinds = _frictionKinds[s['id']?.toString()] ?? const <String>[];
                return Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  decoration: BoxDecoration(color: AppTheme.panel, borderRadius: BorderRadius.circular(12), border: Border.all(color: open ? AppTheme.primary.withValues(alpha: 0.4) : AppTheme.border)),
                  child: ListTile(
                    onTap: () => context.push('/p/${widget.projectId}/sessions/${s['id']}'),
                    leading: Icon(open ? Icons.sensors : Icons.play_circle_outline, color: open ? AppTheme.primary : AppTheme.muted),
                    title: Text(started != null ? DateFormat('MMM d · HH:mm:ss').format(started.toLocal()) : '${s['id']}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                    subtitle: Text(
                      [
                        if (s['userId'] != null) guest ? 'Guest device' : 'Logged-in · ${s['userId']}',
                        if (s['release'] != null) '${s['release']}',
                        _fmtDur(s['durationMs']),
                        if (summary != null) '${summary['screensVisited'] ?? 0} screens',
                        if (kinds.isNotEmpty) kinds.map(frictionKindLabel).join(', '),
                      ].join(' · '),
                      style: const TextStyle(fontSize: 12, color: AppTheme.muted),
                    ),
                    trailing: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      if (kinds.isNotEmpty)
                        const Text('FRICTION', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: AppTheme.warning)),
                      if (open) const Text('LIVE', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: AppTheme.primary)),
                      const Icon(Icons.chevron_right, size: 18, color: AppTheme.muted),
                    ]),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    ]);
  }
}
