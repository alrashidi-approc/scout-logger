import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../services/dashboard_log_service.dart';
import '../services/api_client.dart';
import '../services/period_state.dart';
import '../services/screen_cache.dart';
import '../theme/app_theme.dart';
import '../utils/date_range.dart';
import '../utils/responsive.dart';
import '../utils/screen_load.dart';
import '../utils/friction_view.dart';
import '../utils/user_identity.dart';
import '../widgets/page_header.dart';
import '../widgets/ui/search_field.dart';

class SessionsScreen extends StatefulWidget {
  const SessionsScreen({
    super.key,
    required this.projectId,
    this.initialPeriod = PeriodState.defaultPeriod,
    this.frictionOnly = false,
    this.api,
  });

  final String projectId;
  final PeriodFilter initialPeriod;
  final bool frictionOnly;
  final ScoutApi? api;

  @override
  State<SessionsScreen> createState() => _SessionsScreenState();
}

class _SessionsScreenState extends State<SessionsScreen> {
  static const _pageSize = 50;
  late final ScoutApi _api = widget.api ?? ScoutApi();
  final _scroll = ScrollController();
  final _screen = TextEditingController();
  final _endpoint = TextEditingController();
  final _session = TextEditingController();
  Timer? _debounce;
  var _gen = 0;
  List<Map<String, dynamic>> _sessions = [];
  Map<String, List<String>> _frictionKinds = {};
  bool _loading = true;
  bool _refreshing = false;
  bool _loadingMore = false;
  bool _hasMore = false;
  bool _scanLimited = false;
  bool _hideEmpty = false;
  String? _cursor;
  bool _hasData = false;
  Object? _error;
  late PeriodFilter _period = widget.initialPeriod;
  bool _ignoreGlobalPeriod = false;
  String? _loadedKey;
  String? _filterHint;
  bool _periodBlocked = false;

  static final _sessionId = RegExp(r'^[A-Za-z0-9_-]+$');
  static const _methods = {'GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'HEAD'};

  bool get _filtering =>
      _screen.text.trim().isNotEmpty ||
      _endpoint.text.trim().isNotEmpty ||
      _session.text.trim().isNotEmpty ||
      _hideEmpty;

  String get _cacheKey => screenCacheKey(
        'sessions',
        projectId: widget.projectId,
        period: _period,
        extra: {
          'v': '2',
          'friction': widget.frictionOnly ? '1' : null,
          'screen': _screen.text.trim().isEmpty ? null : _screen.text.trim(),
          'endpoint':
              _endpoint.text.trim().isEmpty ? null : _endpoint.text.trim(),
          'session': _session.text.trim().isEmpty ? null : _session.text.trim(),
          'hideEmpty': _hideEmpty ? '1' : null,
        },
      );

  String? _invalidFilterHint() {
    final screen = _screen.text.trim();
    if (screen.isNotEmpty && (screen.length < 3 || screen.length > 100)) {
      return 'Screen must be 3–100 characters';
    }
    var endpoint = _endpoint.text.trim();
    if (endpoint.isNotEmpty) {
      endpoint = endpoint.split('?').first.split('#').first.trim();
      final sp = endpoint.indexOf(' ');
      if (sp > 0) {
        final m = endpoint.substring(0, sp).toUpperCase();
        if (_methods.contains(m)) endpoint = endpoint.substring(sp + 1).trim();
      }
      if (endpoint.length < 3 || endpoint.length > 120) {
        return 'Endpoint must be 3–120 characters';
      }
    }
    final session = _session.text.trim();
    if (session.isNotEmpty &&
        (session.length < 4 ||
            session.length > 64 ||
            !_sessionId.hasMatch(session))) {
      return session.length < 4 || session.length > 64
          ? 'Session ID must be 4–64 characters'
          : 'Session ID may only contain letters, digits, - and _';
    }
    return null;
  }

  bool get _periodOverLimit {
    if (_period.days != null) return _period.days! > 7;
    if (_period.hours != null) return _period.hours! > 168;
    if (_period.from != null) return _period.spanDays > 7;
    return false;
  }

  bool get _blockFilteredPeriod => _filtering && _periodOverLimit;

  void _stopLoads() {
    _debounce?.cancel();
    _gen++;
    _loading = false;
    _refreshing = false;
    _loadingMore = false;
    _loadedKey = null;
  }

  bool _guardFilters() {
    final hint = _invalidFilterHint();
    if (hint != null) {
      _stopLoads();
      _filterHint = hint;
      _periodBlocked = false;
      return false;
    }
    _filterHint = null;
    if (_blockFilteredPeriod) {
      _stopLoads();
      _periodBlocked = true;
      _sessions = [];
      _cursor = null;
      _hasMore = false;
      _hasData = false;
      _error = null;
      _scanLimited = false;
      return false;
    }
    _periodBlocked = false;
    return true;
  }

  List<Map<String, dynamic>> get _visibleSessions => widget.frictionOnly
      ? [
          for (final s in _sessions)
            if (_frictionKinds.containsKey(s['id']?.toString())) s
        ]
      : _sessions;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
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
    _debounce?.cancel();
    _scroll.dispose();
    _screen.dispose();
    _endpoint.dispose();
    _session.dispose();
    super.dispose();
  }

  void _onGlobalPeriod() {
    if (!mounted || _ignoreGlobalPeriod) return;
    final next = PeriodState.instance.period;
    if (next == _period) return;
    _period = next;
    context.go(Uri(
      path: '/p/${widget.projectId}/sessions',
      queryParameters: {
        ...next.toQuery(),
        if (widget.frictionOnly) 'friction': '1'
      },
    ).toString());
    if (_restore()) {
      setState(() {});
    } else {
      _load();
    }
  }

  void _onScroll() {
    if (!_scroll.hasClients || !_hasMore || _loadingMore || _loading) return;
    if (_filtering && _visibleSessions.isEmpty) return;
    if (_scroll.position.pixels >= _scroll.position.maxScrollExtent - 240) {
      _loadMore();
    }
  }

  void _scheduleFilter() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 400), _applyFilters);
  }

  void _onFilterInput() {
    final hint = _invalidFilterHint();
    if (hint != null) {
      setState(() {
        _stopLoads();
        _filterHint = hint;
        _periodBlocked = false;
      });
      return;
    }
    if (_filterHint != null) setState(() => _filterHint = null);
    _scheduleFilter();
  }

  void _applyFilters() {
    _debounce?.cancel();
    if (!_guardFilters()) {
      setState(() {});
      return;
    }
    if (_cacheKey == _loadedKey && _error == null) return;
    _cursor = null;
    if (_restore()) {
      setState(() {});
      return;
    }
    _load(refreshFriction: false);
  }

  void _clearFilters() {
    _debounce?.cancel();
    _screen.clear();
    _endpoint.clear();
    _session.clear();
    _hideEmpty = false;
    _applyFilters();
  }

  bool _restore() {
    if (!_guardFilters()) return false;
    final cached = ScreenCache.instance.read<Map<String, Object>>(_cacheKey);
    if (cached == null) return false;
    final sessions = cached['sessions'];
    final kinds = cached['frictionKinds'];
    if (sessions is! List || kinds is! Map) return false;
    _sessions = sessions.cast<Map<String, dynamic>>();
    _cursor = cached['cursor'] as String?;
    _hasMore = cached['hasMore'] == true;
    _scanLimited = cached['scanLimited'] == true;
    _frictionKinds = {
      for (final e in kinds.entries)
        e.key.toString(): (e.value as List).map((k) => k.toString()).toList(),
    };
    _hasData = true;
    _loading = false;
    _refreshing = false;
    _error = null;
    _loadedKey = _cacheKey;
    return true;
  }

  Future<void> _load({bool refreshFriction = true}) async {
    if (!_guardFilters()) {
      if (mounted) setState(() {});
      return;
    }
    _loadedKey = _cacheKey;
    final gen = ++_gen;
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
      final page = await withScreenLoadTimeout(
        _api.fetchSessionsPage(
          widget.projectId,
          period: _period,
          limit: _pageSize,
          screen: _screen.text.trim(),
          endpoint: _endpoint.text.trim(),
          session: _session.text.trim(),
          hideEmpty: _hideEmpty,
        ),
      );
      if (!mounted || gen != _gen) return;
      final sessions = (page['sessions'] as List).cast<Map<String, dynamic>>();
      _hasMore = page['hasMore'] == true;
      _cursor = page['nextCursor'] as String?;
      _scanLimited = page['scanLimited'] == true;
      setState(() {
        _sessions = sessions;
        _hasData = true;
        _loading = false;
        _refreshing = false;
      });
      ScreenCache.instance.write(_cacheKey, {
        'sessions': sessions,
        'frictionKinds': _frictionKinds,
        'cursor': _cursor,
        'hasMore': _hasMore,
        'scanLimited': _scanLimited,
      });
      if (refreshFriction) unawaited(_loadFrictionKinds());
    } catch (e) {
      DashboardLogService.record(
          projectId: widget.projectId, message: formatLoadError(e));
      if (mounted && gen == _gen) {
        setState(() {
          if (_filtering) _sessions = [];
          _error = e;
          _loading = false;
          _refreshing = false;
        });
      }
    }
  }

  Future<void> _loadFrictionKinds() async {
    try {
      final friction =
          await _api.fetchFriction(widget.projectId, period: _period);
      final kinds = <String, List<String>>{};
      for (final row in (friction['sessions'] as List? ?? const [])) {
        if (row is! Map) continue;
        final id = row['id']?.toString();
        if (id == null || id.isEmpty) continue;
        kinds[id] = [
          for (final k in (row['kinds'] as List? ?? const [])) k.toString()
        ];
      }
      if (!mounted) return;
      setState(() => _frictionKinds = kinds);
      ScreenCache.instance.write(_cacheKey, {
        'sessions': _sessions,
        'frictionKinds': kinds,
        'cursor': _cursor,
        'hasMore': _hasMore,
        'scanLimited': _scanLimited,
      });
    } catch (_) {}
  }

  Future<void> _useLast7Days() async {
    const next = PeriodFilter.days(7);
    if (PeriodState.instance.period.days == 7) {
      if (_period.days != 7) {
        _period = next;
        if (_restore()) {
          setState(() {});
        } else {
          await _load();
        }
      }
      return;
    }
    await PeriodState.instance.setPeriod(next);
  }

  String _fmtDur(dynamic ms) {
    if (ms == null) return '—';
    final sec = ((ms is num ? ms.toInt() : int.tryParse('$ms')) ?? 0) ~/ 1000;
    if (sec < 60) return '${sec}s';
    return '${sec ~/ 60}m ${sec % 60}s';
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore || _cursor == null) return;
    if (!_guardFilters()) {
      if (mounted) setState(() {});
      return;
    }
    if (_cacheKey != _loadedKey) return;
    final gen = _gen;
    setState(() => _loadingMore = true);
    try {
      final page = await _api.fetchSessionsPage(
        widget.projectId,
        period: _period,
        limit: _pageSize,
        cursor: _cursor,
        screen: _screen.text.trim(),
        endpoint: _endpoint.text.trim(),
        session: _session.text.trim(),
        hideEmpty: _hideEmpty,
      );
      if (!mounted || gen != _gen) return;
      final more = (page['sessions'] as List).cast<Map<String, dynamic>>();
      setState(() {
        _sessions = [..._sessions, ...more];
        _hasMore = page['hasMore'] == true;
        _cursor = page['nextCursor'] as String?;
        _scanLimited = _scanLimited || page['scanLimited'] == true;
        _loadingMore = false;
      });
      ScreenCache.instance.write(_cacheKey, {
        'sessions': _sessions,
        'frictionKinds': _frictionKinds,
        'cursor': _cursor,
        'hasMore': _hasMore,
        'scanLimited': _scanLimited,
      });
    } catch (_) {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: pageInsets(context, top: pagePad(context)),
        child: PageHeader(
          title: widget.frictionOnly ? 'Friction sessions' : 'Sessions',
          subtitle:
              '${_period.displayLabel()} · ${_visibleSessions.length} sessions',
          period: _period,
          actions: [
            IconButton(
                onPressed: () => _load(), icon: const Icon(Icons.refresh))
          ],
        ),
      ),
      Padding(
        padding: pageInsets(context, top: 8),
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: 220,
              child: ScoutSearchField(
                hint: 'Screen',
                controller: _screen,
                onChanged: (_) => _onFilterInput(),
                onSubmitted: (_) => _applyFilters(),
              ),
            ),
            SizedBox(
              width: 220,
              child: ScoutSearchField(
                hint: 'Endpoint',
                controller: _endpoint,
                onChanged: (_) => _onFilterInput(),
                onSubmitted: (_) => _applyFilters(),
              ),
            ),
            SizedBox(
              width: 220,
              child: ScoutSearchField(
                hint: 'Session ID',
                controller: _session,
                onChanged: (_) => _onFilterInput(),
                onSubmitted: (_) => _applyFilters(),
              ),
            ),
            FilterChip(
              label: const Text('Hide empty / 0s'),
              selected: _hideEmpty,
              onSelected: (v) {
                setState(() => _hideEmpty = v);
                _applyFilters();
              },
            ),
            TextButton(onPressed: _applyFilters, child: const Text('Apply')),
            if (_filtering)
              TextButton(
                  onPressed: _clearFilters, child: const Text('Clear filters')),
          ],
        ),
      ),
      if (_filterHint != null)
        Padding(
          padding: pageInsets(context, top: 4),
          child: Text(
            _filterHint!,
            style: const TextStyle(fontSize: 12, color: AppTheme.muted),
          ),
        ),
      if (_scanLimited && !_periodBlocked)
        Padding(
          padding: pageInsets(context, top: 4),
          child: const Text(
            'Matching checks the latest 100 events per session.',
            style: TextStyle(fontSize: 12, color: AppTheme.muted),
          ),
        ),
      Expanded(
        child: _periodBlocked
            ? Center(
                child: Padding(
                  padding: pageInsets(context),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text(
                        'Session filters work with periods up to 7 days.',
                        textAlign: TextAlign.center,
                      ),
                      TextButton(
                        onPressed: _useLast7Days,
                        child: const Text('Use last 7 days'),
                      ),
                    ],
                  ),
                ),
              )
            : AsyncScreenBody(
                loading: _loading,
                refreshing: _refreshing,
                error: _error,
                onRetry: () => _load(),
                placeholderLayout: PlaceholderLayout.list,
                empty: !_loading &&
                        _visibleSessions.isEmpty &&
                        !(_filtering && _hasMore)
                    ? EmptyState(
                        icon: Icons.play_circle_outline,
                        title: widget.frictionOnly
                            ? 'No friction sessions'
                            : (_filtering
                                ? 'No matching sessions'
                                : 'No sessions yet'),
                        subtitle: widget.frictionOnly
                            ? 'No navigation loops, long waits, or failed drop-offs in this period.'
                            : 'Sessions are recorded when your app sends session start/end events.',
                      )
                    : null,
                builder: (context) => RefreshIndicator(
                  onRefresh: () => _load(),
                  child: ListView.builder(
                    key: PageStorageKey('sessions-${widget.projectId}'),
                    controller: _scroll,
                    padding:
                        pageInsets(context, top: 12, bottom: pagePad(context)),
                    itemCount:
                        _visibleSessions.isEmpty && _filtering && _hasMore
                            ? 1
                            : _visibleSessions.length + (_hasMore ? 1 : 0),
                    itemBuilder: (_, i) {
                      if (_visibleSessions.isEmpty && _filtering && _hasMore) {
                        return Padding(
                          padding: const EdgeInsets.only(top: 32),
                          child: Column(children: [
                            const Text(
                              'No matching sessions in the sessions checked so far',
                              textAlign: TextAlign.center,
                            ),
                            TextButton(
                              onPressed: _loadingMore ? null : _loadMore,
                              child: Text(_loadingMore
                                  ? 'Searching…'
                                  : 'Continue searching'),
                            ),
                          ]),
                        );
                      }
                      if (i >= _visibleSessions.length) {
                        return Center(
                          child: TextButton(
                            onPressed: _loadingMore ? null : _loadMore,
                            child:
                                Text(_loadingMore ? 'Loading…' : 'Load more'),
                          ),
                        );
                      }
                      final s = _visibleSessions[i];
                      final started =
                          DateTime.tryParse(s['startedAt'] as String? ?? '');
                      final open =
                          s['isActive'] == true || s['endedAt'] == null;
                      final summary = s['summary'] is Map
                          ? Map<String, dynamic>.from(s['summary'] as Map)
                          : null;
                      final action = s['mainAction'] is Map
                          ? Map<String, dynamic>.from(s['mainAction'] as Map)
                          : null;
                      final guest = s['isGuest'] == true ||
                          isGuestAppUser(userId: s['userId']?.toString());
                      final kinds = _frictionKinds[s['id']?.toString()] ??
                          const <String>[];
                      return Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        decoration: BoxDecoration(
                            color: AppTheme.panel,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                                color: open
                                    ? AppTheme.primary.withValues(alpha: 0.4)
                                    : AppTheme.border)),
                        child: Material(
                          type: MaterialType.transparency,
                          child: ListTile(
                            onTap: () => context.push(
                                '/p/${widget.projectId}/sessions/${s['id']}'),
                            leading: Icon(
                                open
                                    ? Icons.sensors
                                    : Icons.play_circle_outline,
                                color:
                                    open ? AppTheme.primary : AppTheme.muted),
                            title: Text(
                                started != null
                                    ? DateFormat('MMM d · HH:mm:ss')
                                        .format(started.toLocal())
                                    : '${s['id']}',
                                style: const TextStyle(
                                    fontWeight: FontWeight.w700, fontSize: 13)),
                            subtitle: Text(
                              [
                                if (s['userId'] != null)
                                  guest
                                      ? 'Guest device'
                                      : 'Logged-in · ${s['userId']}',
                                if (s['release'] != null) '${s['release']}',
                                _fmtDur(s['durationMs']),
                                if (action != null)
                                  [
                                    action['label'],
                                    if (action['result'] == 'failed') 'failed',
                                    if (action['result'] == 'expected')
                                      'Expected',
                                    if (action['result'] == 'ignored')
                                      'ignored',
                                    if (action['statusCode'] != null)
                                      '${action['statusCode']}',
                                  ].whereType<Object>().join(' '),
                                if (summary != null)
                                  '${summary['screensVisited'] ?? 0} screens',
                                if (kinds.isNotEmpty)
                                  kinds.map(frictionKindLabel).join(', '),
                              ].join(' · '),
                              style: const TextStyle(
                                  fontSize: 12, color: AppTheme.muted),
                            ),
                            trailing: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  if (kinds.isNotEmpty)
                                    const Text('FRICTION',
                                        style: TextStyle(
                                            fontSize: 10,
                                            fontWeight: FontWeight.w800,
                                            color: AppTheme.warning)),
                                  if (open)
                                    const Text('LIVE',
                                        style: TextStyle(
                                            fontSize: 10,
                                            fontWeight: FontWeight.w800,
                                            color: AppTheme.primary)),
                                  const Icon(Icons.chevron_right,
                                      size: 18, color: AppTheme.muted),
                                ]),
                          ),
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
