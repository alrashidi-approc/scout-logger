import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:scout_models/scout_models.dart';

import '../services/dashboard_log_service.dart';
import '../services/api_client.dart';
import '../services/period_state.dart';
import '../services/screen_cache.dart';
import '../theme/app_theme.dart';
import '../theme/scout_tokens.dart';
import '../utils/date_range.dart';
import '../utils/labels.dart';
import '../utils/responsive.dart';
import '../utils/screen_load.dart';
import '../utils/ui_visibility.dart';
import '../widgets/analytics_charts.dart';
import '../widgets/event_card.dart';
import '../widgets/filter_bar.dart';
import '../widgets/page_header.dart';
import '../widgets/period_picker.dart';
import '../widgets/panel.dart';
import '../utils/kpi_context.dart';
import '../utils/what_changed.dart';
import '../widgets/kpi_card.dart';
import '../widgets/stat_card.dart';
import '../widgets/trend_chart.dart';
import '../widgets/ui/attention_item.dart';
import '../widgets/ui/severity_badge.dart';
import '../widgets/world_map.dart';
import '../widgets/sdk_health_card.dart';
import '../widgets/status_strip.dart';

class OverviewScreen extends StatefulWidget {
  const OverviewScreen({super.key, required this.projectId, this.initialPeriod = const PeriodFilter.days(1)});

  final String projectId;
  final PeriodFilter initialPeriod;

  @override
  State<OverviewScreen> createState() => _OverviewScreenState();
}

class _OverviewScreenState extends State<OverviewScreen> {
  final _api = ScoutApi();
  Map<String, dynamic>? _d;
  List<Map<String, dynamic>> _recentIssues = [];
  ({String label, String tone})? _uptimeBadge;
  bool _loading = true;
  bool _refreshing = false;
  bool _hasData = false;
  Object? _error;
  late PeriodFilter _period = widget.initialPeriod;
  bool _hideNoise = true;
  bool _applyingGlobalPeriod = false;
  bool _revealHiddenPanels = false;

  String get _cacheKey => screenCacheKey('overview', projectId: widget.projectId, period: _period);

  @override
  void initState() {
    super.initState();
    PeriodState.instance.addListener(_onGlobalPeriod);
    if (!_restore()) _load();
  }

  @override
  void dispose() {
    PeriodState.instance.removeListener(_onGlobalPeriod);
    super.dispose();
  }

  void _onGlobalPeriod() {
    if (!mounted || _applyingGlobalPeriod) return;
    final next = PeriodState.instance.period;
    if (next == _period) return;
    _applyPeriod(next, persistGlobal: false);
  }

  bool _restore() {
    final cached = ScreenCache.instance.read<Map<String, Object>>(_cacheKey);
    if (cached == null) return false;
    final d = cached['d'];
    final issues = cached['recentIssues'];
    final uptime = cached['uptimeBadge'];
    if (d is! Map || issues is! List) return false;
    _d = Map<String, dynamic>.from(d);
    _recentIssues = issues.cast<Map<String, dynamic>>();
    if (uptime is Map && uptime['label'] != null) {
      _uptimeBadge = (label: '${uptime['label']}', tone: '${uptime['tone'] ?? 'ok'}');
    }
    _hasData = true;
    _loading = false;
    _refreshing = false;
    _error = null;
    return true;
  }

  void _writeCache() {
    final d = _d;
    if (d == null) return;
    ScreenCache.instance.write(_cacheKey, {
      'd': d,
      'recentIssues': _recentIssues,
      if (_uptimeBadge != null) 'uptimeBadge': {'label': _uptimeBadge!.label, 'tone': _uptimeBadge!.tone},
    });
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
      Map<String, dynamic> data;
      List<Map<String, dynamic>> recent = const [];
      try {
        data = await _api.fetchDashboard(widget.projectId, period: _period, hideNoise: _hideNoise);
        recent = jsonListMaps(data['recentIssues']).take(5).toList();
      } catch (_) {
        // Legacy servers without /dashboard or recentIssues.
        final results = await Future.wait<Object>([
          _api.fetchOverview(widget.projectId, period: _period, hideNoise: _hideNoise),
          _api.fetchStats(widget.projectId, period: _period, hideNoise: _hideNoise),
          _api.fetchIssues(widget.projectId, period: _period, hideNoise: _hideNoise),
        ]);
        data = {...results[0] as Map<String, dynamic>, ...results[1] as Map<String, dynamic>};
        recent = (results[2] as List).cast<Map<String, dynamic>>().take(5).toList();
      }
      try {
        final friction = await _api.fetchFriction(widget.projectId, period: _period);
        data = {...data, 'frictionSessions': friction['frictionSessions'] ?? 0};
      } catch (_) {
        data = {...data, 'frictionSessions': data['frictionSessions'] ?? 0};
      }
      ({String label, String tone})? uptimeBadge;
      try {
        final health = await _api.fetchHealthCheck(widget.projectId);
        uptimeBadge = uptimeHomeBadge(UptimeMonitorConfig.fromJson(
          health['uptime'] is Map ? Map<String, dynamic>.from(health['uptime'] as Map) : null,
        ));
      } catch (_) {
        uptimeBadge = _uptimeBadge;
      }
      if (mounted) {
        setState(() {
          _d = data;
          _recentIssues = recent;
          _uptimeBadge = uptimeBadge;
          _hasData = true;
          _loading = false;
          _refreshing = false;
        });
        _writeCache();
      }
    } catch (e) {
      DashboardLogService.record(projectId: widget.projectId, message: formatLoadError(e));
      if (mounted) setState(() {
        _error = e;
        _loading = false;
        _refreshing = false;
      });
    }
  }

  void _setPeriod(PeriodFilter p) => _applyPeriod(p, persistGlobal: true);

  void _applyPeriod(PeriodFilter p, {required bool persistGlobal}) {
    if (p == _period) return;
    _applyingGlobalPeriod = true;
    _period = p;
    if (persistGlobal) PeriodState.instance.setPeriod(p);
    context.go(Uri(path: '/p/${widget.projectId}', queryParameters: p.toQuery()).toString());
    if (_restore()) {
      setState(() {});
    } else {
      _load();
    }
    _applyingGlobalPeriod = false;
  }

  double? _deltaOrNull(String key) {
    final deltas = _d?['deltas'];
    if (deltas is! Map || !deltas.containsKey(key)) return null;
    return jsonNum(deltas[key]);
  }

  double _delta(String key) => _deltaOrNull(key) ?? 0;

  void _openPeriodPicker() => showPeriodPicker(context, current: _period, onSelected: _setPeriod);

  @override
  Widget build(BuildContext context) {
    final pid = widget.projectId;
    final title = _d != null ? jsonMap(_d!['project'])['name']?.toString() ?? pid : pid;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: pageInsets(context, top: pagePad(context)),
          child: PageHeader(
            title: title,
            subtitle: 'Project dashboard · ${_period.comparisonLabel()}',
            period: _period,
            onPeriodTap: _openPeriodPicker,
            actions: [IconButton(onPressed: _load, icon: const Icon(Icons.refresh))],
          ),
        ),
        Padding(
          padding: pageInsets(context, top: 12),
          child: FilterBar(
            period: _period,
            onPeriodChanged: _setPeriod,
            extra: [
              FilterChip(
                avatar: const Icon(Icons.graphic_eq, size: 16),
                label: Text(Labels.hideNoise.label),
                selected: _hideNoise,
                onSelected: (v) {
                  setState(() => _hideNoise = v);
                  _load();
                },
                tooltip: Labels.hideNoise.tooltip,
              ),
            ],
          ),
        ),
        Expanded(
          child: AsyncScreenBody(
            loading: _loading && _d == null,
            refreshing: _refreshing,
            error: _error,
            onRetry: _load,
            placeholderLayout: PlaceholderLayout.dashboard,
            builder: (context) {
              final d = _d;
              if (d == null) return const SizedBox.shrink();
              return _buildBody(context, d, pid);
            },
          ),
        ),
      ],
    );
  }

  Widget _buildBody(BuildContext context, Map<String, dynamic> d, String pid) {
    final trend = jsonListMaps(d['dailyTrend']);
    final hourlyTrend = d['trendGranularity'] == 'hour' || _period.usesHourlyTrend;
    final hourly = jsonListMaps(d['hourlyActivity']);
    final byPlatform = jsonListMaps(d['byPlatform']);
    final byType = jsonListMaps(d['byType']);
    final countries = jsonListMaps(d['topCountries']);
    final endpoints = jsonListMaps(d['topFailingEndpoints']);
    final screens = jsonListMaps(d['topCrashScreens']);
    final errorDevices = jsonListMaps(d['topErrorDevices']);
    final byEnv = jsonListMaps(d['byEnvironment']);
    final byRelease = jsonListMaps(d['eventsByRelease']);
    final byDeploy = jsonListMaps(d['byDeployment']);
    final sdkHealth = jsonMap(d['sdkHealth']);

    final status = HomeStatus.fromOverview(
      d,
      errorsDeltaPct: _delta('errors'),
      eventsDeltaPct: _delta('events'),
    );
    final latestRelease = d['latestRelease'] as String?;
    final newSince = d['newIssuesSinceLatestRelease'] ?? 0;
    final hideEndpoints = shouldAutoHidePanel(endpoints.length, hideSingleValue: false);
    final hideScreens = shouldAutoHidePanel(screens.length, hideSingleValue: false);
    final hideDevices = shouldAutoHidePanel(errorDevices.length, hideSingleValue: false);
    final hidePlatform = shouldAutoHidePanel(byPlatform.length);
    final hideType = shouldAutoHidePanel(byType.length);
    final hideRelease = shouldAutoHidePanel(byRelease.length, hideSingleValue: false);
    final hideEnv = shouldAutoHidePanel(byEnv.length);
    final hideDeploy = shouldAutoHidePanel(byDeploy.length);
    final hideCountries = shouldAutoHidePanel(countries.length, hideSingleValue: false);
    final autoHidden = [
      hideEndpoints,
      hideScreens,
      hideDevices,
      hidePlatform,
      hideType,
      hideRelease,
      hideEnv,
      hideDeploy,
      hideCountries,
    ].where((h) => h).length;
    final reveal = _revealHiddenPanels;

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: pageInsets(context, top: ScoutSpace.s16, bottom: pagePad(context)),
        children: [
          StatusStrip(
            status: status,
            onPrimary: () => context.go(
              status.empty
                  ? '/p/$pid/settings'
                  : Uri(path: '/p/$pid/issues', queryParameters: _period.mergeQuery({'noise': _hideNoise ? 'hide' : 'all'})).toString(),
            ),
          ),
          if (_uptimeBadge != null) ...[
            const SizedBox(height: ScoutSpace.s16),
            _UptimeHomeBadge(
              badge: _uptimeBadge!,
              onTap: () => context.go('/p/$pid/health'),
            ),
          ],
          const SizedBox(height: ScoutSpace.s16),
          KpiWrap(
            children: [
              KpiCard(
                id: 'crashFree',
                label: Labels.crashFreeSessions.label,
                value: '${jsonPct(d['crashFreeRatePct'], fallback: '100')}%',
                numericValue: jsonNum(d['crashFreeRatePct']) ?? 100,
                icon: Icons.verified_user_outlined,
                delta: _deltaOrNull('crashFreeRatePct'),
                deltaUnit: KpiDeltaUnit.points,
                hint: '${d['completedSessions'] ?? 0} sessions',
                tooltip: Labels.crashFreeSessions.tooltip,
                onTap: () => context.go(Uri(path: '/p/$pid/events', queryParameters: _period.mergeQuery({'type': 'crash'})).toString()),
              ),
              KpiCard(
                id: 'errorRate',
                label: Labels.errorRate.label,
                value: '${jsonPct(d['errorRatePct'])}%',
                numericValue: jsonNum(d['errorRatePct']) ?? 0,
                icon: Icons.speed,
                delta: _deltaOrNull('errorRatePct'),
                deltaUnit: KpiDeltaUnit.points,
                deltaGoodWhenDown: true,
                hint: '${d['errors'] ?? 0} / ${d['events'] ?? 0} ev',
                tooltip: Labels.errorRate.tooltip,
                onTap: () => context.go(Uri(path: '/p/$pid/events', queryParameters: _period.mergeQuery({'level': 'error', 'type': 'errors'})).toString()),
              ),
              KpiCard(
                id: 'needsAttention',
                label: Labels.needsAttention.label,
                value: '${d['openIssues']}',
                numericValue: jsonInt(d['openIssues']) ?? 0,
                icon: Icons.bug_report_outlined,
                delta: _deltaOrNull('newIssues'),
                deltaGoodWhenDown: true,
                hint: 'open in period',
                tooltip: 'Open issues seen in this period',
                onTap: () => context.go(Uri(path: '/p/$pid/issues', queryParameters: _period.mergeQuery({'noise': _hideNoise ? 'hide' : 'all'})).toString()),
              ),
              KpiCard(
                id: 'newSinceRelease',
                label: Labels.newSinceRelease.label,
                value: '$newSince',
                numericValue: newSince is num ? newSince : int.tryParse('$newSince') ?? 0,
                icon: Icons.new_releases_outlined,
                delta: null,
                hint: latestRelease == null ? null : 'since $latestRelease',
                tooltip: Labels.newSinceRelease.tooltip,
                onTap: latestRelease == null
                    ? null
                    : () => context.go(Uri(path: '/p/$pid/issues', queryParameters: {'firstRelease': latestRelease}).toString()),
              ),
              KpiCard(
                id: 'usersAffected',
                label: Labels.usersAffected.label,
                value: '${d['usersAffectedByErrors'] ?? 0}',
                numericValue: jsonInt(d['usersAffectedByErrors']) ?? 0,
                icon: Icons.person_off_outlined,
                delta: _deltaOrNull('usersAffectedByErrors'),
                deltaGoodWhenDown: true,
                hint: 'Identified accounts only',
                tooltip: Labels.usersAffected.tooltip,
                onTap: () => context.go(Uri(path: '/p/$pid/activity', queryParameters: {..._period.toQuery(), 'tab': 'users'}).toString()),
              ),
              KpiCard(
                id: 'sessions',
                label: Labels.sessions.label,
                value: '${d['completedSessions'] ?? 0}',
                numericValue: jsonInt(d['completedSessions']) ?? 0,
                icon: Icons.play_circle_outline,
                delta: _deltaOrNull('completedSessions') ?? _deltaOrNull('sessions'),
                hint: '${d['activeSessions'] ?? 0} live now',
                tooltip: Labels.sessions.tooltip,
                onTap: () => context.go(Uri(path: '/p/$pid/sessions', queryParameters: _period.toQuery()).toString()),
              ),
            ],
          ),
          const SizedBox(height: ScoutSpace.s16),
          DashboardPanel(
            title: 'Needs attention',
            trailing: TextButton(
              onPressed: () => context.go(Uri(path: '/p/$pid/issues', queryParameters: _period.mergeQuery({'noise': _hideNoise ? 'hide' : 'all'})).toString()),
              child: const Text('View all'),
            ),
            child: _recentIssues.isEmpty
                ? const EmptyState(
                    icon: Icons.check_circle_outline_rounded,
                    title: 'Nothing needs you',
                    subtitle: 'Set up alerts when you want a nudge.',
                  )
                : Column(
                    children: [
                      for (final issue in _recentIssues.take(4))
                        AttentionItem(
                          title: issue['title']?.toString() ?? issue['fingerprint']?.toString() ?? 'Issue',
                          severity: parseScoutSeverity(issue['severity']?.toString() ?? issue['level']?.toString()) ?? ScoutSeverity.medium,
                          typeLabel: issue['type']?.toString(),
                          meta: issue['lastSeenAt']?.toString(),
                          onTap: () {
                            final id = issue['id']?.toString();
                            if (id != null) context.go('/p/$pid/issues/$id');
                          },
                        ),
                    ],
                  ),
          ),
          const SizedBox(height: ScoutSpace.s16),
          _WhatChangedSection(
            insights: buildWhatChanged(overview: d, recentIssues: _recentIssues),
            projectId: pid,
            period: _period,
          ),
          const SizedBox(height: ScoutSpace.s16),
          ExpansionTile(
            initiallyExpanded: false,
            tilePadding: EdgeInsets.zero,
            childrenPadding: const EdgeInsets.only(bottom: 8),
            title: const Text('More numbers', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
            children: [
              KpiWrap(
                children: [
                  StatCard(
                    label: Labels.eventsReceived.label,
                    value: '${d['events'] ?? d['eventsToday']}',
                    icon: Icons.show_chart,
                    delta: _delta('events'),
                    hint: 'daily totals',
                    tooltip: Labels.eventsReceived.tooltip,
                    onTap: () => context.go(Uri(path: '/p/$pid/events', queryParameters: _period.toQuery()).toString()),
                  ),
                  StatCard(
                    label: Labels.errors.label,
                    value: '${d['errors'] ?? d['errorsToday']}',
                    icon: Icons.error_outline,
                    color: AppTheme.error,
                    delta: _delta('errors'),
                    deltaGoodWhenDown: true,
                    tooltip: Labels.errors.tooltip,
                    onTap: () => context.go(Uri(path: '/p/$pid/events', queryParameters: _period.mergeQuery({'level': 'error', 'type': 'errors'})).toString()),
                  ),
                  StatCard(
                    label: Labels.crashes.label,
                    value: '${d['crashes'] ?? d['crashesToday']}',
                    icon: Icons.bolt,
                    color: AppTheme.error,
                    delta: _delta('crashes'),
                    deltaGoodWhenDown: true,
                    tooltip: Labels.crashes.tooltip,
                    onTap: () => context.go(Uri(path: '/p/$pid/events', queryParameters: _period.mergeQuery({'type': 'crash'})).toString()),
                  ),
                  StatCard(
                    label: Labels.frictionSessions.label,
                    value: '${d['frictionSessions'] ?? 0}',
                    icon: Icons.report_gmailerrorred_outlined,
                    color: AppTheme.warning,
                    tooltip: Labels.frictionSessions.tooltip,
                    onTap: () => context.go(Uri(path: '/p/$pid/friction', queryParameters: _period.toQuery()).toString()),
                  ),
                  if (!hidePeakHourCards(d, _period)) ...[
                    StatCard(
                      label: Labels.peakHour.label,
                      value: formatHour(jsonInt(d['peakHour'])),
                      icon: Icons.schedule,
                      color: AppTheme.info,
                      hint: '${d['peakHourEvents'] ?? 0} ev',
                      tooltip: Labels.peakHour.tooltip,
                    ),
                    StatCard(
                      label: Labels.peakErrorHour.label,
                      value: formatHour(jsonInt(d['peakErrorHour'])),
                      icon: Icons.warning_amber_outlined,
                      color: AppTheme.warning,
                      hint: '${d['peakErrorHourCount'] ?? 0} err',
                      tooltip: Labels.peakErrorHour.tooltip,
                    ),
                  ],
                  if ((d['highSeverityIssues'] as int? ?? 0) > 0)
                    StatCard(
                      label: Labels.highSeverity.label,
                      value: '${d['highSeverityIssues']}',
                      icon: Icons.priority_high,
                      color: AppTheme.error,
                      tooltip: Labels.highSeverity.tooltip,
                      onTap: () => context.go(Uri(path: '/p/$pid/issues', queryParameters: _period.mergeQuery({'status': 'open'})).toString()),
                    ),
                  StatCard(
                    label: Labels.loggedInUsers.label,
                    value: '${d['uniqueUsers'] ?? d['uniqueUsersToday']}',
                    icon: Icons.people_outline,
                    color: AppTheme.success,
                    delta: _delta('uniqueUsers'),
                    hint: 'Excludes guest UUIDs',
                    tooltip: Labels.loggedInUsers.tooltip,
                    onTap: () => context.go(Uri(path: '/p/$pid/users', queryParameters: _period.toQuery()).toString()),
                  ),
                  StatCard(
                    label: Labels.liveSessions.label,
                    value: '${d['activeSessions'] ?? 0}',
                    icon: Icons.sensors,
                    color: AppTheme.primary,
                    tooltip: Labels.liveSessions.tooltip,
                    onTap: () => context.go(Uri(path: '/p/$pid/sessions', queryParameters: _period.toQuery()).toString()),
                  ),
                ],
              ),
              if (hidePeakHourCards(d, _period))
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(peakHourUnavailableReason(d), style: const TextStyle(fontSize: 12, color: AppTheme.muted)),
                ),
            ],
          ),
          if (sdkHealth.isNotEmpty &&
              UiVisibilityStore.instance.isShown(UiVisibilityKeys.sdkQualityCard)) ...[
            const SizedBox(height: 4),
            SdkHealthChip(
              health: sdkHealth,
              onOpenSettings: () => context.go('/p/$pid/settings'),
            ),
          ],
          const SizedBox(height: 12),
          LayoutBuilder(builder: (context, c) {
            final compact = c.maxWidth < ScoutBreakpoints.compact;
            return DashboardPanel(
              title: 'Event volume & outcomes',
              subtitle: 'Total events vs error-level and success-level (subsets — not separate traffic)',
              trailing: chartLegend([
                _legend(AppTheme.primary, 'All events'),
                _legend(AppTheme.error, 'Errors'),
                _legend(AppTheme.success, 'Success'),
              ]),
              child: EventOutcomeChart(points: trend, hourly: hourlyTrend, height: compact ? 200 : 240),
            );
          }),
          const SizedBox(height: 12),
          LayoutBuilder(builder: (context, c) {
            return responsiveRow(
              maxWidth: c.maxWidth,
              children: [
                DashboardPanel(
                  title: 'Top failing endpoints',
                  hide: hideEndpoints && !reveal,
                  child: RankList(
                    items: endpoints,
                    labelOf: (i) => '${i['endpoint']}',
                    countOf: (i) => i['count'] as int? ?? 0,
                    onTap: (i) => context.go(Uri(
                      path: '/p/$pid/events',
                      queryParameters: _period.mergeQuery({'q': '${i['endpoint']}', 'type': 'errors'}),
                    ).toString()),
                  ),
                ),
                DashboardPanel(
                  title: 'Top crashing screens',
                  hide: hideScreens && !reveal,
                  child: RankList(items: screens, labelOf: (i) => '${i['screen']}', countOf: (i) => i['count'] as int? ?? 0),
                ),
              ],
            );
          }),
          const SizedBox(height: 12),
          DashboardPanel(
            title: Labels.needsAttention.label,
            subtitle: 'Top 5 open issues',
            hide: _recentIssues.isEmpty && !reveal,
            trailing: TextButton(
              onPressed: () => context.go(Uri(path: '/p/$pid/issues', queryParameters: _period.mergeQuery({'noise': _hideNoise ? 'hide' : 'all'})).toString()),
              child: const Text('View all'),
            ),
            child: _recentIssues.isEmpty
                ? const Text('No open issues in this period', style: TextStyle(color: AppTheme.muted))
                : Column(children: _recentIssues.map((i) => IssueCard(issue: i, onTap: () => context.push('/p/$pid/issues/${i['id']}'))).toList()),
          ),
          HiddenWidgetsHint(
            count: autoHidden + (_recentIssues.isEmpty ? 1 : 0),
            revealed: reveal,
            onToggle: () => setState(() => _revealHiddenPanels = !_revealHiddenPanels),
          ),
          const SizedBox(height: 8),
          ExpansionTile(
            initiallyExpanded: false,
            tilePadding: EdgeInsets.zero,
            childrenPadding: const EdgeInsets.only(bottom: 8),
            title: const Text('More charts', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
            children: [
              LayoutBuilder(builder: (context, c) {
                final compact = c.maxWidth < ScoutBreakpoints.compact;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    DashboardPanel(
                      title: 'Audience over time',
                      subtitle: 'Logged-in users vs guest devices (anonymous install ids)',
                      trailing: chartLegend([
                        _legend(AppTheme.primary, 'Logged-in'),
                        _legend(AppTheme.muted, 'Guest devices'),
                      ]),
                      child: UserAudienceChart(points: trend, hourly: hourlyTrend, height: compact ? 180 : 220),
                    ),
                    if (!hidePeakHourCards(d, _period)) ...[
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 12,
                        runSpacing: 12,
                        children: [
                          SizedBox(
                            width: compact ? c.maxWidth : (c.maxWidth - 12) / 2,
                            child: DashboardPanel(
                              title: 'Peak error times',
                              subtitle: 'Errors by hour (UTC)',
                              trailing: chartLegend([_legend(AppTheme.error, 'Errors')]),
                              child: HourlyChart(points: hourly, errorsOnly: true, height: compact ? 170 : 200),
                            ),
                          ),
                          SizedBox(
                            width: compact ? c.maxWidth : (c.maxWidth - 12) / 2,
                            child: DashboardPanel(
                              title: 'Activity by hour',
                              subtitle: 'Events · errors · success (UTC)',
                              trailing: chartLegend([
                                _legend(AppTheme.primary, 'Events'),
                                _legend(AppTheme.error, 'Errors'),
                                _legend(AppTheme.success, 'Success'),
                              ]),
                              child: HourlyChart(points: hourly, height: compact ? 170 : 200),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                );
              }),
              const SizedBox(height: 12),
              LayoutBuilder(builder: (context, c) {
                return responsiveRow(
                  maxWidth: c.maxWidth,
                  children: [
                    DashboardPanel(
                      title: 'Top error devices',
                      subtitle: 'Spot device-specific bugs (storage, OS, model)',
                      hide: hideDevices && !reveal,
                      child: RankList(
                        items: errorDevices,
                        labelOf: (i) {
                          final installs = i['installs'] as int? ?? 0;
                          return installs > 0 ? '${i['device']} · $installs devices' : '${i['device']}';
                        },
                        countOf: (i) => i['count'] as int? ?? 0,
                        onTap: (i) => context.go(Uri(path: '/p/$pid/events', queryParameters: _period.mergeQuery({'device': '${i['device']}', 'type': 'errors'})).toString()),
                      ),
                    ),
                    Column(children: [
                      DashboardPanel(
                        title: 'Events by platform',
                        hide: hidePlatform && !reveal,
                        child: byPlatform.isEmpty
                            ? const Text('No platform data', style: TextStyle(color: AppTheme.muted))
                            : _PlatformPie(byPlatform, compact: c.maxWidth < ScoutBreakpoints.compact),
                      ),
                      const SizedBox(height: 12),
                      DashboardPanel(
                        title: 'Events by type',
                        hide: hideType && !reveal,
                        child: RankList(items: byType, labelOf: (i) => '${i['type']}', countOf: (i) => i['count'] as int? ?? 0),
                      ),
                    ]),
                  ],
                );
              }),
              const SizedBox(height: 12),
              LayoutBuilder(builder: (context, c) {
                return responsiveRow(
                  maxWidth: c.maxWidth,
                  children: [
                    DashboardPanel(
                      title: 'Events by release',
                      hide: hideRelease && !reveal,
                      child: byRelease.isEmpty
                          ? const Text('No release data', style: TextStyle(color: AppTheme.muted))
                          : Column(
                              children: byRelease
                                  .map((r) => Padding(
                                        padding: const EdgeInsets.symmetric(vertical: 6),
                                        child: c.maxWidth < ScoutBreakpoints.compact
                                            ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                                Text('${r['release']}', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12, color: AppTheme.text)),
                                                const SizedBox(height: 4),
                                                Wrap(spacing: 8, children: [
                                                  Text('${r['count']} ev', style: const TextStyle(fontSize: 11, color: AppTheme.muted)),
                                                  Text('${r['errors']} err', style: const TextStyle(fontSize: 11, color: AppTheme.error)),
                                                  Text('${r['crashes']} crash', style: const TextStyle(fontSize: 11, color: AppTheme.error)),
                                                ]),
                                              ])
                                            : Row(children: [
                                                Expanded(child: Text('${r['release']}', style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12, color: AppTheme.text))),
                                                Text('${r['count']} ev', style: const TextStyle(fontSize: 11, color: AppTheme.muted)),
                                                const SizedBox(width: 8),
                                                Text('${r['errors']} err', style: const TextStyle(fontSize: 11, color: AppTheme.error)),
                                                const SizedBox(width: 8),
                                                Text('${r['crashes']} crash', style: const TextStyle(fontSize: 11, color: AppTheme.error)),
                                              ]),
                                      ))
                                  .toList(),
                            ),
                    ),
                    Column(children: [
                      DashboardPanel(
                        title: 'By environment',
                        hide: hideEnv && !reveal,
                        child: RankList(items: byEnv, labelOf: (i) => '${i['environment']}', countOf: (i) => i['count'] as int? ?? 0),
                      ),
                      const SizedBox(height: 12),
                      DashboardPanel(
                        title: 'By deployment tag',
                        hide: hideDeploy && !reveal,
                        child: byDeploy.isEmpty
                            ? const Text('Set custom.deployment in your app context', style: TextStyle(color: AppTheme.muted, fontSize: 12))
                            : RankList(items: byDeploy, labelOf: (i) => '${i['tag']}', countOf: (i) => i['count'] as int? ?? 0),
                      ),
                    ]),
                  ],
                );
              }),
              const SizedBox(height: 12),
              DashboardPanel(
                title: 'Logged-in users by country',
                hide: hideCountries && !reveal,
                trailing: TextButton(onPressed: () => context.go(Uri(path: '/p/$pid/geo', queryParameters: _period.toQuery()).toString()), child: const Text('Full map')),
                child: WorldMapCompact(points: countries),
              ),
              if (autoHidden > 0 &&
                  hideEndpoints &&
                  hideScreens &&
                  hideDevices &&
                  hidePlatform &&
                  hideType &&
                  hideRelease &&
                  hideEnv &&
                  hideDeploy &&
                  hideCountries &&
                  !reveal)
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text('No breakdown charts for this period yet.', style: TextStyle(color: AppTheme.muted, fontSize: 12)),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _legend(Color color, String label) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(width: 8, height: 8, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2))),
          const SizedBox(width: 4),
          Text(label, style: const TextStyle(fontSize: 11, color: AppTheme.muted)),
        ],
      );
}

class _WhatChangedSection extends StatelessWidget {
  const _WhatChangedSection({
    required this.insights,
    required this.projectId,
    required this.period,
  });

  final List<WhatChangedInsight> insights;
  final String projectId;
  final PeriodFilter period;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: AppTheme.panel,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('What changed', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
          const SizedBox(height: 6),
          for (final insight in insights)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: insight.path == null
                  ? Text(insight.text, style: const TextStyle(fontSize: 12, color: AppTheme.muted, height: 1.35))
                  : InkWell(
                      onTap: () {
                        final q = period.mergeQuery(insight.query);
                        context.go(Uri(path: '/p/$projectId/${insight.path}', queryParameters: q.isEmpty ? null : q).toString());
                      },
                      child: Text(
                        insight.text,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppTheme.primary,
                          height: 1.35,
                          decoration: TextDecoration.underline,
                          decorationColor: AppTheme.primary,
                        ),
                      ),
                    ),
            ),
        ],
      ),
    );
  }
}

class _UptimeHomeBadge extends StatelessWidget {
  const _UptimeHomeBadge({required this.badge, required this.onTap});

  final ({String label, String tone}) badge;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = switch (badge.tone) {
      'bad' => AppTheme.error,
      'watch' => AppTheme.warning,
      _ => AppTheme.success,
    };
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withValues(alpha: 0.3)),
        ),
        child: Row(
          children: [
            Icon(Icons.monitor_heart_outlined, size: 18, color: color),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Uptime · ${badge.label}',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: color),
              ),
            ),
            Text('Open', style: TextStyle(fontSize: 12, color: color)),
            Icon(Icons.chevron_right, size: 18, color: color),
          ],
        ),
      ),
    );
  }
}

bool hidePeakHourCards(Map<String, dynamic> d, PeriodFilter period) {
  if (d['peakHourAvailable'] == false) return true;
  return !period.usesHourlyTrend && d['peakHour'] == null;
}

String peakHourUnavailableReason(Map<String, dynamic> d) =>
    d['peakHourReason']?.toString() ??
    'Peak hour needs hourly rollups. Daily totals stay available for this range.';

class _PlatformPie extends StatelessWidget {
  const _PlatformPie(this.items, {this.compact = false});
  final List<Map<String, dynamic>> items;
  final bool compact;

  static const _colors = [AppTheme.primary, AppTheme.info, AppTheme.warning, AppTheme.success, AppTheme.info, AppTheme.muted];

  @override
  Widget build(BuildContext context) {
    final total = items.fold<int>(0, (s, i) => s + (i['count'] as int? ?? 0));
    if (total == 0) return const Center(child: Text('No data'));

    final pie = SizedBox(
      height: compact ? 140 : 180,
      child: PieChart(
        PieChartData(
          sectionsSpace: 2,
          centerSpaceRadius: compact ? 28 : 32,
          sections: [
            for (var i = 0; i < items.length; i++)
              PieChartSectionData(value: (items[i]['count'] as int? ?? 0).toDouble(), color: _colors[i % _colors.length], radius: compact ? 36 : 44, title: ''),
          ],
        ),
      ),
    );

    final legend = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < items.length; i++)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(children: [
              Container(width: 8, height: 8, decoration: BoxDecoration(color: _colors[i % _colors.length], borderRadius: BorderRadius.circular(2))),
              const SizedBox(width: 6),
              Expanded(child: Text('${items[i]['platform']}', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600))),
              Text('${items[i]['count']}', style: const TextStyle(fontSize: 11, color: AppTheme.muted)),
            ]),
          ),
      ],
    );

    if (compact) return Column(children: [pie, const SizedBox(height: 8), legend]);
    return Row(children: [Expanded(child: pie), Expanded(child: legend)]);
  }
}
