import 'dart:math';

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../services/api_client.dart';
import '../services/dashboard_log_service.dart';
import '../services/period_state.dart';
import '../utils/labels.dart';
import '../theme/app_theme.dart';
import '../utils/api_hits_report.dart';
import '../utils/clipboard.dart';
import '../utils/date_range.dart';
import '../utils/download_file.dart';
import '../utils/kpi_context.dart';
import '../utils/responsive.dart';
import '../utils/screen_load.dart';
import '../utils/time_zone.dart';
import '../widgets/analytics_charts.dart';
import '../widgets/filter_bar.dart';
import '../widgets/page_header.dart';
import '../widgets/panel.dart';
import '../widgets/stat_card.dart';
import '../widgets/trend_chart.dart';

/// How many times the app hit each API (query stripped, ids collapsed) over a calendar range,
/// days running midnight to midnight in the browser's time zone.
class ApiHitsScreen extends StatefulWidget {
  const ApiHitsScreen({super.key, required this.projectId, this.initialPeriod, this.initialEndpoint});

  final String projectId;

  /// Calendar range; anything else (or null) falls back to today.
  final PeriodFilter? initialPeriod;
  final String? initialEndpoint;

  @override
  State<ApiHitsScreen> createState() => _ApiHitsScreenState();
}

class _ApiHitsScreenState extends State<ApiHitsScreen> {
  final _api = ScoutApi();
  final _timeZone = localTimeZone();
  Map<String, dynamic> _data = {};
  bool _loading = true;
  bool _refreshing = false;
  bool _hasData = false;
  Object? _error;
  late PeriodFilter _period;
  late String _endpoint;
  bool _ignoreGlobalPeriod = false;

  /// `/api-hits` only accepts calendar `from`/`to` (midnight–midnight). Presets map onto local calendar days.
  PeriodFilter get _calendarPeriod {
    final p = _period;
    if (p.isCustom) return p;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    if (p.isHours) {
      final startAt = now.subtract(Duration(hours: p.hours!));
      final start = DateTime(startAt.year, startAt.month, startAt.day);
      return PeriodFilter.range(start, today);
    }
    final span = (p.days ?? 1).clamp(1, PeriodFilter.maxCustomDays);
    return PeriodFilter.range(today.subtract(Duration(days: span - 1)), today);
  }

  String get _rangeSubtitle {
    final cal = _calendarPeriod;
    final window = cal == _period
        ? _period.displayLabel()
        : '${_period.displayLabel()} · calendar ${cal.label()} (midnight–midnight, local)';
    return '$window · calls per endpoint · query parameters ignored · ids grouped as :id';
  }

  @override
  void initState() {
    super.initState();
    _period = widget.initialPeriod ?? PeriodState.instance.period;
    _endpoint = widget.initialEndpoint?.trim() ?? '';
    PeriodState.instance.addListener(_onGlobalPeriod);
    if (_period != PeriodState.instance.period) {
      _ignoreGlobalPeriod = true;
      PeriodState.instance.setPeriod(_period);
      _ignoreGlobalPeriod = false;
    }
    _load();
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
    setState(() => _period = next);
    context.go(Uri(
      path: '/p/${widget.projectId}/api-hits',
      queryParameters: _period.mergeQuery({if (_endpoint.isNotEmpty) 'endpoint': _endpoint}),
    ).toString());
    _load();
  }

  Future<void> _load() async {
    setState(() => beginScreenLoad(
          hasData: _hasData,
          apply: ({required loading, required refreshing, error}) {
            _loading = loading;
            _refreshing = refreshing;
            _error = error;
          },
        ));
    try {
      final data = await _api.fetchApiHits(widget.projectId, period: _calendarPeriod, timeZone: _timeZone, endpoint: _endpoint);
      if (!mounted) return;
      setState(() {
        _data = data;
        _hasData = true;
        _loading = false;
        _refreshing = false;
      });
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

  Future<void> _exportMarkdown() async {
    String name = widget.projectId;
    try {
      final projects = await _api.fetchProjects();
      name = projects.firstWhere((p) => p['id'] == widget.projectId, orElse: () => const {})['name'] as String? ?? name;
    } catch (_) {}
    final md = buildApiHitsMarkdown(projectName: name, data: _data);
    final slug = name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-');
    final q = _calendarPeriod.toQuery();
    final file = 'api-calls-$slug-${q['from']}${q['to'] == q['from'] ? '' : '_${q['to']}'}.md';
    final saved = await downloadTextFile(file, md, mimeType: 'text/markdown');
    if (!mounted) return;
    if (saved) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Saved $file')));
    } else {
      await copyWithFeedback(context, md, message: 'Markdown report copied');
    }
  }

  void _apply({String? endpoint}) {
    setState(() {
      if (endpoint != null) _endpoint = endpoint.trim();
    });
    context.go(Uri(
      path: '/p/${widget.projectId}/api-hits',
      queryParameters: _period.mergeQuery({if (_endpoint.isNotEmpty) 'endpoint': _endpoint}),
    ).toString());
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final hourly = _data['bucket'] == 'hour';
    final series = jsonListMaps(_data['series']);
    final endpoints = jsonListMaps(_data['endpoints']);
    final totals = _data['totals'] is Map ? Map<String, dynamic>.from(_data['totals'] as Map) : const {};
    final hits = totals['hits'] as int? ?? 0;
    final errors = totals['errors'] as int? ?? 0;
    final expected = totals['expected'] as int? ?? 0;
    final peak = series.fold<Map<String, dynamic>?>(
      null,
      (best, p) => (p['events'] as int? ?? 0) > (best?['events'] as int? ?? 0) ? p : best,
    );
    final peakAt = DateTime.tryParse('${peak?['date']}');
    final selected = _data['endpoint'] as String?;
    final zone = (_data['range'] as Map?)?['tz'] as String? ?? _timeZone;
    final warnings = apiHitsCoverageWarnings(_data);
    final fmt = NumberFormat.decimalPattern();

    return AsyncScreenBody(
      loading: _loading,
      refreshing: _refreshing && !_hasData,
      error: _error,
      onRetry: _load,
      placeholderLayout: PlaceholderLayout.dashboard,
      builder: (context) => RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: pageInsets(context, top: pagePad(context), bottom: pagePad(context)),
          children: [
            PageHeader(
              title: Labels.apiTraffic.label,
              subtitle: _rangeSubtitle,
              period: _period,
              actions: [
                FilledButton.icon(
                  onPressed: _hasData ? _exportMarkdown : null,
                  icon: const Icon(Icons.description_outlined, size: 18),
                  label: const Text('Export Markdown'),
                ),
                TextButton.icon(
                  onPressed: () => context.go('/p/${widget.projectId}/settings'),
                  icon: const Icon(Icons.tune, size: 18),
                  label: const Text('Settings'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text('12 AM – 12 AM · $zone', style: const TextStyle(fontSize: 12, color: AppTheme.muted)),
            if (warnings.isNotEmpty) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppTheme.warning.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppTheme.warning.withValues(alpha: 0.4)),
                ),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('Counts may be incomplete', style: TextStyle(fontWeight: FontWeight.w700)),
                  for (final w in warnings)
                    Padding(padding: const EdgeInsets.only(top: 4), child: Text('• $w', style: const TextStyle(fontSize: 13))),
                ]),
              ),
            ],
            const SizedBox(height: 12),
            SearchField(
              key: ValueKey(_endpoint),
              hint: 'Paste an API URL or path, e.g. https://host/api/ssn-details?serial=…',
              initialValue: _endpoint,
              onSubmitted: (q) => _apply(endpoint: q),
            ),
            if (selected != null) ...[
              const SizedBox(height: 8),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: InputChip(
                  label: Text('Showing $selected'),
                  onDeleted: () => _apply(endpoint: ''),
                ),
              ),
            ],
            const SizedBox(height: 16),
            KpiWrap(
              children: [
                StatCard(label: 'Total hits', value: fmt.format(hits), icon: Icons.query_stats),
                StatCard(
                  label: hourly ? 'Avg per hour' : 'Avg per day',
                  value: fmt.format(series.isEmpty ? 0 : (hits / series.length).round()),
                  icon: Icons.av_timer,
                ),
                StatCard(
                  label: hourly ? 'Peak hour' : 'Peak day',
                  value: fmt.format(peak?['events'] ?? 0),
                  hint: peakAt == null ? null : DateFormat(hourly ? 'MMM d, HH:mm' : 'MMM d').format(peakAt),
                  icon: Icons.trending_up,
                  color: AppTheme.warning,
                ),
                StatCard(
                  label: Labels.apiTrafficErrorRate.label,
                  value: hits == 0 ? '0%' : '${(errors / hits * 100).toStringAsFixed(1)}%',
                  hint: '${fmt.format(errors)} failed',
                  icon: Icons.error_outline,
                  color: AppTheme.error,
                  tooltip: Labels.apiTrafficErrorRate.tooltip,
                ),
                StatCard(
                  label: Labels.expectedResponses.label,
                  value: fmt.format(expected),
                  hint: 'Business results excluded from errors',
                  icon: Icons.check_circle_outline,
                  tooltip: Labels.expectedResponses.tooltip,
                ),
              ],
            ),
            const SizedBox(height: 20),
            DashboardPanel(
              title: 'Hits over time',
              subtitle: '${hourly ? 'Hourly' : 'Daily'} · $zone',
              child: EventOutcomeChart(points: series, hourly: hourly, utc: false),
            ),
            if (selected == null && endpoints.isNotEmpty) ...[
              const SizedBox(height: 16),
              DashboardPanel(
                title: 'Top endpoints',
                subtitle: 'Success vs errors; numbers match the ranking below',
                child: _TopEndpointsChart(endpoints: endpoints.take(10).toList()),
              ),
            ],
            if (endpoints.any((e) => (e['expected'] as int? ?? 0) > 0)) ...[
              const SizedBox(height: 16),
              DashboardPanel(
                title: Labels.expectedResponses.label,
                subtitle: 'Per route · not counted as errors',
                child: RankList(
                  items: [
                    for (final e in endpoints)
                      if ((e['expected'] as int? ?? 0) > 0) e,
                  ],
                  labelOf: (e) => '${e['key']}',
                  countOf: (e) => e['expected'] as int? ?? 0,
                  onTap: (e) => _apply(endpoint: '${e['key']}'),
                ),
              ),
            ],
            const SizedBox(height: 16),
            DashboardPanel(
              title: 'Endpoints',
              subtitle: '${endpoints.length} endpoints · sorted by errors · tap → issues · usual error rate ≤ 2%',
              child: hits == 0
                  ? const Padding(
                      padding: EdgeInsets.symmetric(vertical: 32),
                      child: Center(
                        child: Text('No API calls in this range.', style: TextStyle(color: AppTheme.muted)),
                      ),
                    )
                  : _EndpointsTable(
                      endpoints: endpoints,
                      onOpenIssues: (e) {
                        final path = '${e['path'] ?? e['key']}'.trim();
                        context.go(Uri(
                          path: '/p/${widget.projectId}/issues',
                          queryParameters: _period.mergeQuery({if (path.isNotEmpty) 'q': path}),
                        ).toString());
                      },
                      onFilterHits: (e) => _apply(endpoint: '${e['key']}'),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EndpointsTable extends StatelessWidget {
  const _EndpointsTable({
    required this.endpoints,
    required this.onOpenIssues,
    required this.onFilterHits,
  });

  final List<Map<String, dynamic>> endpoints;
  final void Function(Map<String, dynamic>) onOpenIssues;
  final void Function(Map<String, dynamic>) onFilterHits;

  @override
  Widget build(BuildContext context) {
    final fmt = NumberFormat.decimalPattern();
    final mobile = isMobile(context);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(
            children: [
              const Expanded(flex: 4, child: Text('Endpoint', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AppTheme.muted))),
              SizedBox(width: mobile ? 48 : 64, child: const Text('Errors', textAlign: TextAlign.right, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AppTheme.muted))),
              SizedBox(width: mobile ? 72 : 96, child: const Text('Error rate', textAlign: TextAlign.right, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AppTheme.muted))),
              if (!mobile) const SizedBox(width: 56, child: Text('p95', textAlign: TextAlign.right, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AppTheme.muted))),
              const SizedBox(width: 36),
            ],
          ),
        ),
        const Divider(height: 1),
        for (var i = 0; i < endpoints.length; i++) ...[
          if (i > 0) const Divider(height: 1),
          _row(context, endpoints[i], fmt, mobile),
        ],
      ],
    );
  }

  Widget _row(BuildContext context, Map<String, dynamic> e, NumberFormat fmt, bool mobile) {
    final hits = e['hits'] as int? ?? 0;
    final errors = e['errors'] as int? ?? 0;
    final rate = hits == 0 ? 0.0 : errors / hits * 100;
    final meaning = kpiMeaning(id: 'errorRate', value: rate);
    final p95 = e['p95Ms'] as int? ?? 0;
    final label = '${e['key']}';
    return InkWell(
      onTap: () => onOpenIssues(e),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            Expanded(
              flex: 4,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 2),
                  Text('${fmt.format(hits)} hits · ${meaning.usual}', style: const TextStyle(fontSize: 11, color: AppTheme.muted)),
                ],
              ),
            ),
            SizedBox(
              width: mobile ? 48 : 64,
              child: Text(fmt.format(errors), textAlign: TextAlign.right, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: meaning.color)),
            ),
            SizedBox(
              width: mobile ? 72 : 96,
              child: Text(
                '${rate.toStringAsFixed(rate < 10 ? 1 : 0)}%',
                textAlign: TextAlign.right,
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: meaning.color),
              ),
            ),
            if (!mobile)
              SizedBox(
                width: 56,
                child: Text(p95 <= 0 ? '—' : '${fmt.format(p95)}ms', textAlign: TextAlign.right, style: const TextStyle(fontSize: 12, color: AppTheme.muted)),
              ),
            IconButton(
              tooltip: 'Filter hits for this endpoint',
              visualDensity: VisualDensity.compact,
              onPressed: () => onFilterHits(e),
              icon: const Icon(Icons.filter_alt_outlined, size: 18, color: AppTheme.muted),
            ),
          ],
        ),
      ),
    );
  }
}

class _TopEndpointsChart extends StatelessWidget {
  const _TopEndpointsChart({required this.endpoints});

  final List<Map<String, dynamic>> endpoints;

  @override
  Widget build(BuildContext context) {
    final maxY = endpoints.map((e) => e['hits'] as int? ?? 0).fold(0, max);
    return SizedBox(
      height: 220,
      child: BarChart(
        BarChartData(
          maxY: maxY <= 0 ? 5 : maxY * 1.15,
          gridData: FlGridData(
            drawVerticalLine: false,
            getDrawingHorizontalLine: (_) => FlLine(color: AppTheme.border.withValues(alpha: 0.5)),
          ),
          borderData: FlBorderData(show: false),
          titlesData: FlTitlesData(
            topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
            rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
            leftTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                reservedSize: 36,
                getTitlesWidget: (v, _) =>
                    Text(v.toInt().toString(), style: const TextStyle(fontSize: 10, color: AppTheme.muted)),
              ),
            ),
            bottomTitles: AxisTitles(
              sideTitles: SideTitles(
                showTitles: true,
                getTitlesWidget: (v, _) => Text('${v.toInt() + 1}', style: const TextStyle(fontSize: 11, color: AppTheme.muted)),
              ),
            ),
          ),
          barGroups: [
            for (var i = 0; i < endpoints.length; i++) _bar(i, endpoints[i]),
          ],
          barTouchData: BarTouchData(
            touchTooltipData: BarTouchTooltipData(
              getTooltipColor: (_) => AppTheme.panelElevated,
              getTooltipItem: (group, _, __, ___) {
                final e = endpoints[group.x];
                return BarTooltipItem(
                  '${e['key']}\n${e['hits']} hits · ${e['success']} ok · ${e['errors']} errors',
                  const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppTheme.text),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  BarChartGroupData _bar(int x, Map<String, dynamic> e) {
    final hits = (e['hits'] as int? ?? 0).toDouble();
    final ok = (e['success'] as int? ?? 0).toDouble();
    final err = (e['errors'] as int? ?? 0).toDouble();
    return BarChartGroupData(x: x, barRods: [
      BarChartRodData(
        toY: hits,
        width: 18,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
        rodStackItems: [
          BarChartRodStackItem(0, ok, chartSuccessColor),
          BarChartRodStackItem(ok, ok + err, chartErrorColor),
          BarChartRodStackItem(ok + err, hits, AppTheme.muted.withValues(alpha: 0.5)),
        ],
      ),
    ]);
  }
}
