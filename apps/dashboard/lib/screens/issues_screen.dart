import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../services/api_client.dart';
import '../services/screen_cache.dart';
import '../widgets/event_card.dart';
import '../widgets/route_link.dart';
import '../widgets/filter_bar.dart';
import '../theme/app_theme.dart';
import '../services/environment_state.dart';
import '../services/period_state.dart';
import '../utils/project_list_filters.dart';
import '../widgets/page_header.dart';
import '../utils/date_range.dart';
import '../utils/labels.dart';
import '../utils/responsive.dart';

/// Server `sort=priority` and omitted `sort` both mean priority.
/// `newest` is `last_seen_at DESC`. `users` / `events` sort the loaded page.
enum _IssueSort {
  priority('priority', 'Priority'),
  newest('newest', 'Newest'),
  users('users', 'Most users'),
  events('events', 'Most events');

  const _IssueSort(this.query, this.label);
  final String query;
  final String label;

  static _IssueSort fromQuery(String? raw) => switch (raw) {
        'newest' => newest,
        'users' => users,
        'events' => events,
        _ => priority,
      };
}

class IssuesScreen extends StatefulWidget {
  const IssuesScreen({
    super.key,
    required this.projectId,
    this.initialType,
    this.initialStatus = 'open',
    this.initialPeriod = PeriodState.defaultPeriod,
    this.initialQuery,
    this.initialEnvironment,
    this.initialAppVersion,
    this.initialDeviceName,
    this.initialHideNoise = true,
    this.initialSort,
    this.initialFirstRelease,
  });

  final String projectId;
  final String? initialType;
  final String? initialStatus;
  final PeriodFilter initialPeriod;
  final String? initialQuery;
  final String? initialEnvironment;
  final String? initialAppVersion;
  final String? initialDeviceName;
  final bool initialHideNoise;
  final String? initialSort;
  final String? initialFirstRelease;

  @override
  State<IssuesScreen> createState() => _IssuesScreenState();
}

class _IssuesScreenState extends State<IssuesScreen> with ProjectListFilters {
  static const _pageSize = 50;
  @override
  final api = ScoutApi();
  final _scroll = ScrollController();
  List<Map<String, dynamic>> _issues = [];
  String? _cursor;
  bool _hasMore = false;
  bool _loadingMore = false;
  late _IssueSort _sort = _IssueSort.fromQuery(widget.initialSort);

  List<Map<String, dynamic>> get _displayIssues {
    final key = switch (_sort) {
      _IssueSort.users => 'affectedUsers',
      _IssueSort.events => 'eventCount',
      _ => null,
    };
    if (key == null) return _issues;
    final indexed = _issues.indexed.toList();
    indexed.sort((a, b) {
      final byCount = _metric(b.$2, key).compareTo(_metric(a.$2, key));
      if (byCount != 0) return byCount;
      return a.$1.compareTo(b.$1);
    });
    return [for (final row in indexed) row.$2];
  }

  int _metric(Map<String, dynamic> issue, String key) {
    final value = issue[key];
    if (value is int) return value;
    if (value is num) return value.toInt();
    return 0;
  }

  late String? _typeFilter;
  late String? _statusFilter;
  late bool _hideNoise = widget.initialHideNoise;
  late String? _firstRelease = widget.initialFirstRelease;

  @override
  String get projectId => widget.projectId;

  String get _cacheKey => screenCacheKey(
        'issues',
        projectId: widget.projectId,
        period: period,
        extra: {
          'type': _typeFilter,
          'status': _statusFilter,
          'q': search.isEmpty ? null : search,
          'environment': environment,
          'appVersion': appVersion,
          'device': deviceName,
          'noise': _hideNoise ? 'hide' : null,
          'sort': _sort.query,
          'firstRelease': _firstRelease,
        },
      );

  bool _ignoreGlobalPeriod = false;
  bool _ignoreGlobalEnv = false;

  @override
  void initState() {
    super.initState();
    _typeFilter = widget.initialType;
    _statusFilter = widget.initialStatus ?? 'open';
    period = widget.initialPeriod;
    search = widget.initialQuery ?? '';
    environment = widget.initialEnvironment;
    appVersion = widget.initialAppVersion;
    deviceName = widget.initialDeviceName;
    _scroll.addListener(_onScroll);
    PeriodState.instance.addListener(_onGlobalPeriod);
    EnvironmentState.instance.addListener(_onGlobalEnvironment);
    if (period != PeriodState.instance.period) {
      _ignoreGlobalPeriod = true;
      PeriodState.instance.setPeriod(period);
      _ignoreGlobalPeriod = false;
    }
    if (environment != EnvironmentState.instance.environment) {
      _ignoreGlobalEnv = true;
      EnvironmentState.instance.bindProject(widget.projectId);
      EnvironmentState.instance.setEnvironment(environment);
      _ignoreGlobalEnv = false;
    }
    if (!_restore()) _load();
  }

  @override
  void dispose() {
    PeriodState.instance.removeListener(_onGlobalPeriod);
    EnvironmentState.instance.removeListener(_onGlobalEnvironment);
    _scroll.dispose();
    super.dispose();
  }

  void _onGlobalPeriod() {
    if (!mounted || _ignoreGlobalPeriod) return;
    final next = PeriodState.instance.period;
    if (next == period) return;
    setState(() => period = next);
    _syncUrl();
    if (_restore()) {
      setState(() {});
    } else {
      _load();
    }
  }

  void _onGlobalEnvironment() {
    if (!mounted || _ignoreGlobalEnv) return;
    if (EnvironmentState.instance.projectId != widget.projectId) return;
    final next = EnvironmentState.instance.environment;
    if (next == environment) return;
    setState(() => environment = next);
    _syncUrl();
    if (_restore()) {
      setState(() {});
    } else {
      _load();
    }
  }

  void _onScroll() {
    if (!_scroll.hasClients || !_hasMore || _loadingMore || loading) return;
    if (_scroll.position.pixels >= _scroll.position.maxScrollExtent - 240)
      _loadMore();
  }

  bool _restore() {
    final cached = ScreenCache.instance.read<Map<String, Object>>(_cacheKey);
    if (cached == null) return false;
    final issues = cached['issues'];
    if (issues is! List) return false;
    _issues = issues.cast<Map<String, dynamic>>();
    _cursor = cached['cursor'] as String?;
    _hasMore = cached['hasMore'] == true;
    restoreFacets(cached);
    return true;
  }

  @override
  void writeCache() => ScreenCache.instance.write(_cacheKey, {
        'issues': _issues,
        'cursor': _cursor,
        'hasMore': _hasMore,
        ...facetCache,
      });

  void _syncUrl() {
    final q = <String, String>{};
    if (_typeFilter != null) q['type'] = _typeFilter!;
    if (_statusFilter != null) q['status'] = _statusFilter!;
    q.addAll(period.toQuery());
    if (search.isNotEmpty) q['q'] = search;
    q.addAll(facetQuery);
    q['noise'] = _hideNoise ? 'hide' : 'all';
    q['sort'] = _sort.query;
    if (_firstRelease case final r?) q['firstRelease'] = r;
    context.go(Uri(
            path: '/p/${widget.projectId}/issues',
            queryParameters: q.isEmpty ? null : q)
        .toString());
  }

  Future<void> _load() => loadList(
        () => api.fetchIssuesPage(
          widget.projectId,
          type: _typeFilter,
          status: _statusFilter,
          period: period,
          q: search.isEmpty ? null : search,
          environment: environment,
          appVersion: appVersion,
          deviceName: deviceName,
          hideNoise: _hideNoise,
          byPriority: _sort == _IssueSort.priority,
          firstRelease: _firstRelease,
          limit: _pageSize,
        ),
        (page) {
          _issues = (page['issues'] as List).cast<Map<String, dynamic>>();
          _hasMore = page['hasMore'] == true;
          _cursor = page['nextCursor'] as String?;
        },
      );

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore || _cursor == null) return;
    setState(() => _loadingMore = true);
    try {
      final page = await api.fetchIssuesPage(
        widget.projectId,
        type: _typeFilter,
        status: _statusFilter,
        period: period,
        q: search.isEmpty ? null : search,
        environment: environment,
        appVersion: appVersion,
        deviceName: deviceName,
        hideNoise: _hideNoise,
        byPriority: _sort == _IssueSort.priority,
        firstRelease: _firstRelease,
        limit: _pageSize,
        cursor: _cursor,
      );
      if (!mounted) return;
      setState(() {
        _issues = [
          ..._issues,
          ...(page['issues'] as List).cast<Map<String, dynamic>>()
        ];
        _hasMore = page['hasMore'] == true;
        _cursor = page['nextCursor'] as String?;
        _loadingMore = false;
      });
      writeCache();
    } catch (_) {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  void _apply({
    String? type,
    String? status,
    String? search,
    bool reloadType = false,
    bool reloadStatus = false,
    String? environment,
    bool setEnvironment = false,
    bool clearEnvironment = false,
    String? appVersion,
    bool setAppVersion = false,
    bool clearAppVersion = false,
    String? deviceName,
    bool setDeviceName = false,
    bool clearDeviceName = false,
    bool? hideNoise,
    String? firstRelease,
  }) {
    setState(() {
      if (hideNoise != null) _hideNoise = hideNoise;
      if (firstRelease != null)
        _firstRelease =
            firstRelease.trim().isEmpty ? null : firstRelease.trim();
      if (reloadType) _typeFilter = type;
      if (reloadStatus) _statusFilter = status;
      if (search != null) this.search = search;
      if (setEnvironment) this.environment = environment;
      if (clearEnvironment) this.environment = null;
      if (setAppVersion) this.appVersion = appVersion;
      if (clearAppVersion) this.appVersion = null;
      if (setDeviceName) this.deviceName = deviceName;
      if (clearDeviceName) this.deviceName = null;
    });
    if (setEnvironment || clearEnvironment) {
      _ignoreGlobalEnv = true;
      EnvironmentState.instance.bindProject(widget.projectId);
      EnvironmentState.instance
          .setEnvironment(clearEnvironment ? null : environment);
      _ignoreGlobalEnv = false;
    }
    _syncUrl();
    if (_restore()) {
      setState(() {});
    } else {
      _load();
    }
  }

  void _setSort(_IssueSort next) {
    if (next == _sort) return;
    final refetch = next == _IssueSort.priority || _sort == _IssueSort.priority;
    setState(() => _sort = next);
    _syncUrl();
    if (!refetch) return;
    if (_restore()) {
      setState(() {});
    } else {
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final pad = pagePad(context);
    final insets = pageInsets(context);
    final totalEvents =
        _issues.fold<int>(0, (s, i) => s + (i['eventCount'] as int? ?? 0));

    return Stack(
      children: [
        RefreshIndicator(
          onRefresh: _load,
          child: CustomScrollView(
            key: PageStorageKey('issues-${widget.projectId}'),
            controller: _scroll,
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: insets.copyWith(top: pad),
                sliver: SliverToBoxAdapter(
                  child: PageHeader(
                    title: 'Issues',
                    subtitle: loading
                        ? '${period.displayLabel()} · Loading…'
                        : '${period.displayLabel()} · ${_issues.length} issues · $totalEvents events',
                    period: period,
                    actions: [
                      IconButton(
                          onPressed: _load, icon: const Icon(Icons.refresh))
                    ],
                  ),
                ),
              ),
              SliverPadding(
                padding: insets.copyWith(top: 12),
                sliver: SliverToBoxAdapter(
                  child: FilterBar(
                    searchHint: 'Title, user id, device id, email…',
                    searchValue: search,
                    onSearch: (q) => _apply(search: q),
                    collapseAdvanced: true,
                    advancedActiveCount: [
                      if (_typeFilter != null) 1,
                      if (appVersion != null) 1,
                      if (deviceName != null) 1,
                      if (search.trim().isNotEmpty) 1,
                      if (_firstRelease != null && _firstRelease!.isNotEmpty) 1,
                      if (_statusFilter != 'open') 1,
                    ].fold<int>(0, (a, b) => a + b),
                    typeOptions: const [null, 'error', 'crash', 'network'],
                    typeSelected: _typeFilter,
                    onTypeSelected: (t) => _apply(type: t, reloadType: true),
                    appVersionOptions: appVersions,
                    appVersionSelected: appVersion,
                    onAppVersionSelected: (v) => _apply(
                        appVersion: v,
                        setAppVersion: true,
                        clearAppVersion: v == null),
                    deviceNameOptions: deviceNames,
                    deviceNameSelected: deviceName,
                    onDeviceNameSelected: (v) => _apply(
                        deviceName: v,
                        setDeviceName: true,
                        clearDeviceName: v == null),
                    advancedFilters: [
                      SizedBox(
                        width: 220,
                        child: TextFormField(
                          key: ValueKey(_firstRelease),
                          initialValue: _firstRelease,
                          decoration: const InputDecoration(
                            isDense: true,
                            hintText: 'New in release…',
                            prefixIcon:
                                Icon(Icons.new_releases_outlined, size: 16),
                          ),
                          onFieldSubmitted: (v) => _apply(firstRelease: v),
                        ),
                      ),
                    ],
                    extra: [
                      Wrap(
                        spacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          SizedBox(
                            width: 140,
                            child: DropdownButtonFormField<String>(
                              value: _statusFilter,
                              isExpanded: true,
                              decoration: const InputDecoration(
                                labelText: 'Status',
                                isDense: true,
                                contentPadding: EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 8),
                              ),
                              items: const [
                                DropdownMenuItem(
                                    value: 'open',
                                    child: Text('Open',
                                        style: TextStyle(fontSize: 13))),
                                DropdownMenuItem(
                                    value: 'resolved',
                                    child: Text('Resolved',
                                        style: TextStyle(fontSize: 13))),
                                DropdownMenuItem(
                                    value: 'ignored',
                                    child: Text('Muted',
                                        style: TextStyle(fontSize: 13))),
                              ],
                              onChanged: (next) {
                                if (next != null)
                                  _apply(status: next, reloadStatus: true);
                              },
                            ),
                          ),
                          SizedBox(
                            width: 168,
                            child: DropdownButtonFormField<_IssueSort>(
                              value: _sort,
                              isExpanded: true,
                              decoration: const InputDecoration(
                                labelText: 'Sort',
                                isDense: true,
                                contentPadding: EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 8),
                              ),
                              items: [
                                for (final option in _IssueSort.values)
                                  DropdownMenuItem(
                                    value: option,
                                    child: Text(option.label,
                                        style: const TextStyle(fontSize: 13)),
                                  ),
                              ],
                              onChanged: (next) {
                                if (next case final selected?)
                                  _setSort(selected);
                              },
                            ),
                          ),
                          FilterChip(
                            avatar: const Icon(Icons.graphic_eq, size: 16),
                            label: Text(Labels.hideNoise.label),
                            selected: _hideNoise,
                            onSelected: (v) => _apply(hideNoise: v),
                            tooltip: Labels.hideNoise.tooltip,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              if (loading)
                const SliverFillRemaining(
                    hasScrollBody: false,
                    child: LoadingView(layout: PlaceholderLayout.issues))
              else if (error != null && !hasData)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: ErrorPanel(
                      message: formatLoadError(error!), onRetry: _load),
                )
              else if (_issues.isEmpty)
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: EmptyState(
                    icon: Icons.check_circle_outline,
                    title: 'No issues match filters',
                    subtitle:
                        'When your app sends errors, they appear here grouped by issue group.',
                  ),
                )
              else
                SliverPadding(
                  padding: insets.copyWith(top: 12, bottom: pad),
                  sliver: SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (context, i) {
                        final issues = _displayIssues;
                        return RouteLink(
                          path:
                              '/p/${widget.projectId}/issues/${issues[i]['id']}',
                          builder: (open) =>
                              IssueCard(issue: issues[i], onTap: open ?? () {}),
                        );
                      },
                      childCount: _issues.length,
                    ),
                  ),
                ),
              if (_hasMore)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: insets.copyWith(bottom: pad),
                    child: Center(
                      child: TextButton(
                        onPressed: _loadingMore ? null : _loadMore,
                        child: Text(_loadingMore ? 'Loading…' : 'Load more'),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (refreshing)
          Positioned.fill(
            child: ColoredBox(
              color: AppTheme.bg.withValues(alpha: 0.92),
              child:
                  const ScoutRefreshShimmer(layout: PlaceholderLayout.issues),
            ),
          ),
      ],
    );
  }
}
