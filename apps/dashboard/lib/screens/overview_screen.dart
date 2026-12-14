import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../services/dashboard_log_service.dart';
import '../services/api_client.dart';
import '../services/screen_cache.dart';
import '../theme/app_theme.dart';
import '../utils/date_range.dart';
import '../utils/responsive.dart';
import '../utils/screen_load.dart';
import '../widgets/analytics_charts.dart';
import '../widgets/event_card.dart';
import '../widgets/filter_bar.dart';
import '../widgets/page_header.dart';
import '../widgets/period_picker.dart';
import '../widgets/panel.dart';
import '../widgets/stat_card.dart';
import '../widgets/trend_chart.dart';
import '../widgets/world_map.dart';
import '../widgets/sdk_health_card.dart';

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
  bool _loading = true;
  bool _refreshing = false;
  bool _hasData = false;
  Object? _error;
  late PeriodFilter _period = widget.initialPeriod;
  bool _hideNoise = true;

  String get _cacheKey => screenCacheKey('overview', projectId: widget.projectId, period: _period);

  @override
  void initState() {
    super.initState();
    if (!_restore()) _load();
  }

  bool _restore() {
    final cached = ScreenCache.instance.read<Map<String, Object>>(_cacheKey);
    if (cached == null) return false;
    final d = cached['d'];
    final issues = cached['recentIssues'];
    if (d is! Map || issues is! List) return false;
    _d = Map<String, dynamic>.from(d);
    _recentIssues = issues.cast<Map<String, dynamic>>();
    _hasData = true;
    _loading = false;
    _refreshing = false;
    _error = null;
    return true;
  }

  void _writeCache() {
    final d = _d;
    if (d == null) return;
    ScreenCache.instance.write(_cacheKey, {'d': d, 'recentIssues': _recentIssues});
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
      if (mounted) {
        setState(() {
          _d = data;
          _recentIssues = recent;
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

  void _setPeriod(PeriodFilter p) {
    _period = p;
    context.go(Uri(path: '/p/${widget.projectId}', queryParameters: p.toQuery()).toString());
    if (_restore()) {
      setState(() {});
    } else {
      _load();
    }
  }

  double _delta(String key) {
    final deltas = _d?['deltas'];
    if (deltas is! Map) return 0;
    return jsonNum(deltas[key]) ?? 0;
  }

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
                label: const Text('Signal'),
                selected: _hideNoise,
                onSelected: (v) {
                  setState(() => _hideNoise = v);
                  _load();
                },
                tooltip: 'Hide noise, expected, and device-loop issues. Off = All.',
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

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: pageInsets(context, top: 12, bottom: pagePad(context)),
        children: [
          KpiWrap(
            children: [
              StatCard(label: 'Crash-free', value: '${jsonPct(d['crashFreeRatePct'], fallback: '100')}%', icon: Icons.verified_user_outlined, color: AppTheme.success, hint: '${d['completedSessions'] ?? 0} sessions'),
              StatCard(label: 'Error rate', value: '${jsonPct(d['errorRatePct'])}%', icon: Icons.speed, color: AppTheme.warning, hint: '${d['errors'] ?? 0} / ${d['events'] ?? 0} ev · scope ${d['networkLogScope'] ?? 'all'}'),
              StatCard(label: 'Events received', value: '${d['events'] ?? d['eventsToday']}', icon: Icons.show_chart, delta: _delta('events'), hint: 'daily totals', onTap: () => context.go(Uri(path: '/p/$pid/events', queryParameters: _period.toQuery()).toString())),
              StatCard(
                label: 'Stored raw events',
                value: '${jsonMap(d['project'])['storedEventCount'] ?? 0}',
                icon: Icons.inventory_2_outlined,
                hint: 'kept ${jsonMap(d['project'])['retentionRoutineDays'] ?? 30}d / ${jsonMap(d['project'])['retentionErrorDays'] ?? 90}d',
              ),
              StatCard(label: 'Errors', value: '${d['errors'] ?? d['errorsToday']}', icon: Icons.error_outline, color: AppTheme.error, delta: _delta('errors'), deltaGoodWhenDown: true, onTap: () => context.go(Uri(path: '/p/$pid/events', queryParameters: _period.mergeQuery({'level': 'error', 'type': 'errors'})).toString())),
              StatCard(label: 'Logged-in w/ errors', value: '${d['usersAffectedByErrors'] ?? 0}', icon: Icons.person_off_outlined, color: AppTheme.accentPink, hint: 'Identified accounts only', onTap: () => context.go(Uri(path: '/p/$pid/users', queryParameters: _period.toQuery()).toString())),
              if (!hidePeakHourCards(d, _period)) ...[
                StatCard(label: 'Peak hour', value: formatHour(jsonInt(d['peakHour'])), icon: Icons.schedule, color: AppTheme.info, hint: '${d['peakHourEvents'] ?? 0} ev'),
                StatCard(label: 'Peak error hour', value: formatHour(jsonInt(d['peakErrorHour'])), icon: Icons.warning_amber_outlined, color: AppTheme.warning, hint: '${d['peakErrorHourCount'] ?? 0} err'),
              ],
              StatCard(label: 'Logged-in users', value: '${d['uniqueUsers'] ?? d['uniqueUsersToday']}', icon: Icons.people_outline, color: AppTheme.success, delta: _delta('uniqueUsers'), hint: 'Excludes guest UUIDs', onTap: () => context.go(Uri(path: '/p/$pid/users', queryParameters: _period.toQuery()).toString())),
              StatCard(label: 'Sessions', value: '${d['completedSessions'] ?? 0}', icon: Icons.play_circle_outline, color: AppTheme.accentPurple, onTap: () => context.go(Uri(path: '/p/$pid/sessions', queryParameters: _period.toQuery()).toString())),
              StatCard(label: 'Friction sessions', value: '${d['frictionSessions'] ?? 0}', icon: Icons.report_gmailerrorred_outlined, color: AppTheme.warning, onTap: () => context.go(Uri(path: '/p/$pid/friction', queryParameters: _period.toQuery()).toString())),
              StatCard(label: 'Crashes', value: '${d['crashes'] ?? d['crashesToday']}', icon: Icons.bolt, color: AppTheme.error, delta: _delta('crashes'), deltaGoodWhenDown: true, onTap: () => context.go(Uri(path: '/p/$pid/events', queryParameters: _period.mergeQuery({'type': 'crash'})).toString())),
              StatCard(label: 'Open issues', value: '${d['openIssues']}', icon: Icons.bug_report_outlined, color: AppTheme.accentPurple, hint: _hideNoise ? 'signal' : 'all', onTap: () => context.go(Uri(path: '/p/$pid/issues', queryParameters: _period.mergeQuery({'noise': _hideNoise ? 'hide' : 'all'})).toString())),
              StatCard(label: 'Known', value: '${d['knownIssues'] ?? 0}', icon: Icons.rule_folder_outlined, color: AppTheme.muted, hint: 'ignored, expected, noise', onTap: () => context.go(Uri(path: '/p/$pid/issues', queryParameters: _period.mergeQuery({'noise': 'all'})).toString())),
              if (d['latestRelease'] case final String rel)
                StatCard(label: 'New issues', value: '${d['newIssuesSinceLatestRelease'] ?? 0}', icon: Icons.new_releases_outlined, color: AppTheme.warning, hint: 'since $rel', onTap: () => context.go(Uri(path: '/p/$pid/issues', queryParameters: {'firstRelease': rel}).toString())),
              if ((d['highSeverityIssues'] as int? ?? 0) > 0)
                StatCard(label: 'High severity', value: '${d['highSeverityIssues']}', icon: Icons.priority_high, color: AppTheme.error, onTap: () => context.go(Uri(path: '/p/$pid/issues', queryParameters: _period.mergeQuery({'status': 'open'})).toString())),
              StatCard(label: 'Live sessions', value: '${d['activeSessions'] ?? 0}', icon: Icons.sensors, color: AppTheme.primary, onTap: () => context.go(Uri(path: '/p/$pid/sessions', queryParameters: _period.toQuery()).toString())),
            ],
          ),
          if (sdkHealth.isNotEmpty) ...[
            const SizedBox(height: 12),
            SdkHealthCard(
              health: sdkHealth,
              onOpenSettings: () => context.go('/p/$pid/settings'),
            ),
          ],
          if (hidePeakHourCards(d, _period)) ...[
            const SizedBox(height: 12),
            Text(peakHourUnavailableReason(d), style: const TextStyle(fontSize: 12, color: AppTheme.muted)),
          ],
          const SizedBox(height: 12),
          LayoutBuilder(builder: (context, c) {
            final compact = c.maxWidth < Breakpoints.mobile;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DashboardPanel(
                  title: 'Event volume & outcomes',
                  subtitle: 'Total events vs error-level and success-level (subsets — not separate traffic)',
                  trailing: chartLegend([
                    _legend(AppTheme.primary, 'All events'),
                    _legend(AppTheme.error, 'Errors'),
                    _legend(AppTheme.success, 'Success'),
                  ]),
                  child: EventOutcomeChart(points: trend, hourly: hourlyTrend, height: compact ? 200 : 240),
                ),
                const SizedBox(height: 12),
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
                Column(children: [
                  DashboardPanel(
                    title: 'Top failing endpoints',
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
                  const SizedBox(height: 12),
                  DashboardPanel(
                    title: 'Top crashing screens',
                    child: RankList(items: screens, labelOf: (i) => '${i['screen']}', countOf: (i) => i['count'] as int? ?? 0),
                  ),
                  const SizedBox(height: 12),
                  DashboardPanel(
                    title: 'Top error devices',
                    subtitle: 'Spot device-specific bugs (storage, OS, model)',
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
                ]),
                Column(children: [
                  DashboardPanel(
                    title: 'Events by platform',
                    child: byPlatform.isEmpty ? const Text('No platform data', style: TextStyle(color: AppTheme.muted)) : _PlatformPie(byPlatform, compact: c.maxWidth < Breakpoints.mobile),
                  ),
                  const SizedBox(height: 12),
                  DashboardPanel(
                    title: 'Events by type',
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
                  child: byRelease.isEmpty
                      ? const Text('No release data', style: TextStyle(color: AppTheme.muted))
                      : Column(
                          children: byRelease.map((r) => Padding(
                                padding: const EdgeInsets.symmetric(vertical: 6),
                                child: c.maxWidth < Breakpoints.mobile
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
                              )).toList(),
                        ),
                ),
                Column(children: [
                  DashboardPanel(
                    title: 'By environment',
                    child: RankList(items: byEnv, labelOf: (i) => '${i['environment']}', countOf: (i) => i['count'] as int? ?? 0),
                  ),
                  const SizedBox(height: 12),
                  DashboardPanel(
                    title: 'By deployment tag',
                    child: byDeploy.isEmpty
                        ? const Text('Set custom.deployment in your app context', style: TextStyle(color: AppTheme.muted, fontSize: 12))
                        : RankList(items: byDeploy, labelOf: (i) => '${i['tag']}', countOf: (i) => i['count'] as int? ?? 0),
                  ),
                ]),
              ],
            );
          }),
          const SizedBox(height: 12),
          LayoutBuilder(builder: (context, c) {
            return responsiveRow(
              maxWidth: c.maxWidth,
              flex: const [3, 2],
              children: [
                DashboardPanel(
                  title: 'Recent issues',
                  trailing: TextButton(onPressed: () => context.go(Uri(path: '/p/$pid/issues', queryParameters: _period.toQuery()).toString()), child: const Text('View all')),
                  child: _recentIssues.isEmpty
                      ? const Text('No issues yet', style: TextStyle(color: AppTheme.muted))
                      : Column(children: _recentIssues.map((i) => IssueCard(issue: i, onTap: () => context.push('/p/$pid/issues/${i['id']}'))).toList()),
                ),
                DashboardPanel(
                  title: 'Logged-in users by country',
                  trailing: TextButton(onPressed: () => context.go(Uri(path: '/p/$pid/geo', queryParameters: _period.toQuery()).toString()), child: const Text('Full map')),
                  child: WorldMapCompact(points: countries),
                ),
              ],
            );
          }),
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

  static const _colors = [AppTheme.primary, AppTheme.info, AppTheme.warning, AppTheme.success, AppTheme.accentPink, AppTheme.muted];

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
