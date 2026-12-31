import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../services/api_client.dart';
import '../services/period_state.dart';
import '../services/screen_cache.dart';
import '../theme/app_theme.dart';
import '../utils/date_range.dart';
import '../utils/notification_deliveries.dart';
import '../utils/responsive.dart';
import '../utils/screen_load.dart';
import '../widgets/page_header.dart';

class AlertsScreen extends StatefulWidget {
  const AlertsScreen({super.key});

  @override
  State<AlertsScreen> createState() => _AlertsScreenState();
}

class _AlertsCache {
  const _AlertsCache({required this.deliveries, required this.summary});
  final List<Map<String, dynamic>> deliveries;
  final Map<String, dynamic> summary;
}

class _AlertsScreenState extends State<AlertsScreen> {
  final _api = ScoutApi();
  bool _loading = true;
  bool _refreshing = false;
  bool _hasData = false;
  Object? _error;
  List<Map<String, dynamic>> _raw = [];
  List<Map<String, dynamic>> _deliveries = [];
  Map<String, dynamic> _summary = {};
  late PeriodFilter _period = PeriodState.instance.period;
  bool _summaryFromServer = false;
  int _tab = 0;
  String? _detectorProjectId;
  String? _detectorDecision;
  List<Map<String, dynamic>> _detectorEvents = [];
  List<Map<String, dynamic>> _projects = [];

  String get _cacheKey => screenCacheKey('alerts', period: _period);

  /// Summary API is a rolling hour window (max 720). Presets within that map exactly; other ranges are counted from loaded rows.
  int? get _summaryHours {
    final p = _period;
    if (p.isHours) return p.hours!.clamp(1, 720);
    if (p.isPreset) {
      final hours = p.days! * 24;
      if (hours >= 1 && hours <= 720) return hours;
    }
    return null;
  }

  String get _countsLabel => _summaryFromServer ? _period.displayLabel() : '${_period.displayLabel()} · loaded deliveries';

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
    if (!mounted) return;
    final next = PeriodState.instance.period;
    if (next == _period) return;
    setState(() => _period = next);
    if (_restore()) {
      setState(() {});
    } else {
      _load();
    }
  }

  bool _inRange(Map<String, dynamic> d) {
    final at = DateTime.tryParse('${d['createdAt']}')?.toUtc();
    if (at == null) return false;
    final p = _period;
    final now = DateTime.now().toUtc();
    if (p.isHours) return !at.isBefore(now.subtract(Duration(hours: p.hours!)));
    if (p.isPreset) return !at.isBefore(now.subtract(Duration(days: p.days!)));
    final start = DateTime(p.from!.year, p.from!.month, p.from!.day);
    final endDay = p.to ?? p.from!;
    final until = DateTime(endDay.year, endDay.month, endDay.day).add(const Duration(days: 1));
    final local = at.toLocal();
    return !local.isBefore(start) && local.isBefore(until);
  }

  void _applyRange({required Map<String, dynamic> serverSummary}) {
    final visible = _raw.where(_inRange).toList();
    final hours = _summaryHours;
    _summaryFromServer = hours != null;
    _deliveries = visible;
    if (hours != null) {
      _summary = serverSummary;
    } else {
      final counts = <String, int>{};
      for (final d in visible) {
        final status = '${d['status']}';
        counts[status] = (counts[status] ?? 0) + 1;
      }
      _summary = counts;
    }
  }

  bool _restore() {
    final cached = ScreenCache.instance.read<_AlertsCache>(_cacheKey);
    if (cached == null) return false;
    _raw = cached.deliveries;
    _applyRange(serverSummary: cached.summary);
    _hasData = true;
    _loading = false;
    _refreshing = false;
    _error = null;
    return true;
  }

  Future<void> _load() async {
    setState(() {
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
      final hours = _summaryHours ?? 24;
      if (_tab == 1) {
        final projects = await _api.fetchProjects();
        final pid = _detectorProjectId ??
            (projects.isEmpty ? null : '${projects.first['id']}');
        final events = pid == null
            ? <Map<String, dynamic>>[]
            : await _api.fetchAlertHistory(pid, decision: _detectorDecision);
        if (!mounted) return;
        setState(() {
          _projects = projects;
          _detectorProjectId = pid;
          _detectorEvents = events;
          _hasData = true;
          _loading = false;
          _refreshing = false;
        });
        return;
      }
      final data = await _api.fetchAllNotificationDeliveries(hours: hours);
      final deliveries = (data['deliveries'] as List).cast<Map<String, dynamic>>();
      final summary = Map<String, dynamic>.from(data['summary'] as Map? ?? {});
      ScreenCache.instance.write(_cacheKey, _AlertsCache(deliveries: deliveries, summary: summary));
      if (!mounted) return;
      setState(() {
        _raw = deliveries;
        _applyRange(serverSummary: summary);
        _hasData = true;
        _loading = false;
        _refreshing = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e;
          _loading = false;
          _refreshing = false;
        });
      }
    }
  }

  int _stat(String k) => (_summary[k] as int?) ?? 0;

  @override
  Widget build(BuildContext context) {
    return AsyncScreenBody(
      loading: _loading,
      refreshing: _refreshing,
      error: _error,
      onRetry: _load,
      builder: (context) => ListView(
        padding: pageInsets(context, top: pagePad(context), bottom: pagePad(context)),
        children: [
          PageHeader(
            title: 'Alerts',
            subtitle: '$_countsLabel · deliveries across your projects — emergencies are crashes, health-check failures, and spikes',
            period: _period,
            actions: [
              IconButton(onPressed: _load, icon: const Icon(Icons.refresh), tooltip: 'Refresh'),
            ],
          ),
          const SizedBox(height: 16),
          Wrap(spacing: 8, children: [
            ChoiceChip(
                label: const Text('Deliveries'),
                selected: _tab == 0,
                onSelected: (_) {
                  setState(() => _tab = 0);
                  _load();
                }),
            ChoiceChip(
                label: const Text('Detector alerts'),
                selected: _tab == 1,
                onSelected: (_) {
                  setState(() => _tab = 1);
                  _load();
                }),
          ]),
          const SizedBox(height: 16),
          if (_tab == 1) ..._detectorTab() else Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Wrap(spacing: 8, runSpacing: 8, children: [
                _statChip('Sent', _stat('sent'), AppTheme.success),
                _statChip('Failed', _stat('failed'), AppTheme.error),
                _statChip('Deduped', _stat('skipped_dedup'), AppTheme.muted),
                _statChip('Grouped', _stat('batched'), AppTheme.primary),
                _statChip('Rate-limited', _stat('rate_limited'), AppTheme.warning),
              ]),
            ),
          ),
          const SizedBox(height: 16),
          if (_tab == 1)
            const SizedBox.shrink()
          else if (_deliveries.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 48),
              child: Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.notifications_none, size: 48, color: AppTheme.muted),
                  SizedBox(height: 12),
                  Text('No alerts yet', style: TextStyle(color: AppTheme.muted)),
                ]),
              ),
            )
          else
            Card(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(
                  children: [
                    for (final d in groupNotificationDeliveries(_deliveries))
                      _AlertTile(delivery: d),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  List<Widget> _detectorTab() => [
        Wrap(spacing: 8, runSpacing: 8, children: [
          DropdownButton<String>(
            value: _detectorProjectId,
            hint: const Text('Project'),
            items: [
              for (final p in _projects)
                DropdownMenuItem(
                    value: '${p['id']}', child: Text('${p['name'] ?? p['id']}')),
            ],
            onChanged: (v) {
              setState(() => _detectorProjectId = v);
              _load();
            },
          ),
          FilterChip(
            label: const Text('Preview'),
            selected: _detectorDecision == 'preview',
            onSelected: (v) {
              setState(() => _detectorDecision = v ? 'preview' : null);
              _load();
            },
          ),
          FilterChip(
            label: const Text('Sent'),
            selected: _detectorDecision == 'sent',
            onSelected: (v) {
              setState(() => _detectorDecision = v ? 'sent' : null);
              _load();
            },
          ),
        ]),
        const SizedBox(height: 12),
        if (_detectorEvents.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 48),
            child: Center(
                child: Text('No detector alerts yet',
                    style: TextStyle(color: AppTheme.muted))),
          )
        else
          Card(
            child: Column(
              children: [
                for (final e in _detectorEvents)
                  ListTile(
                    title: Text(
                        '${e['title'] ?? e['patternId'] ?? 'Detector'} · ${e['severity'] ?? ''}'),
                    subtitle: Text(
                      [
                        '${e['createdAt'] ?? ''}',
                        '${e['decision']}',
                        if (e['suppressReason'] != null) '${e['suppressReason']}',
                        if (e['deliveries'] is List)
                          for (final d in e['deliveries'] as List)
                            if (d is Map) '${d['channel']} ${d['status']}',
                      ].join(' · '),
                    ),
                  ),
              ],
            ),
          ),
      ];

  Widget _statChip(String label, int n, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(20)),
        child: Text('$label $n', style: TextStyle(color: color, fontWeight: FontWeight.w600, fontSize: 12)),
      );
}

class _AlertTile extends StatelessWidget {
  const _AlertTile({required this.delivery});

  final Map<String, dynamic> delivery;

  Color _statusColor(String status) => switch (status) {
        'sent' => AppTheme.success,
        'failed' => AppTheme.error,
        'rate_limited' => AppTheme.warning,
        _ => AppTheme.muted,
      };

  IconData _channelIcon(String channel) => switch (channel) {
        'slack' => Icons.tag,
        'whatsapp' => Icons.chat,
        'email' => Icons.mail_outline,
        'telegram' => Icons.send_outlined,
        _ => Icons.notifications_outlined,
      };

  @override
  Widget build(BuildContext context) {
    final status = '${delivery['status']}';
    final channel = '${delivery['channel']}';
    final projectId = delivery['projectId']?.toString();
    final count = delivery['count'] as int? ?? 1;
    final color = _statusColor(status);
    final error = delivery['errorMessage'];
    final urgency = deliveryUrgencyLabel(delivery['urgency']);
    return ListTile(
      leading: CircleAvatar(
        backgroundColor: color.withValues(alpha: 0.12),
        child: Icon(_channelIcon(channel), size: 18, color: color),
      ),
      title: Text(
        '${delivery['projectName'] ?? projectId ?? 'Project'} · ${delivery['category']}${count > 1 ? ' ×$count' : ''}',
        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
      ),
      subtitle: Text(
        '$channel · ${deliveryStatusLabel(status, count: count)}${urgency.isNotEmpty ? ' · $urgency' : ''}${error != null ? ' — $error' : ''}\n${delivery['latestAt'] ?? delivery['createdAt'] ?? ''}',
        style: const TextStyle(fontSize: 12),
      ),
      isThreeLine: true,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (urgency.isNotEmpty)
            Container(
              margin: const EdgeInsets.only(right: 8),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: AppTheme.error.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Text('Emergency', style: TextStyle(color: AppTheme.error, fontWeight: FontWeight.w700, fontSize: 11)),
            ),
          if (projectId != null) const Icon(Icons.chevron_right, size: 18, color: AppTheme.muted),
        ],
      ),
      onTap: projectId == null ? null : () => context.go('/p/$projectId/notifications'),
    );
  }
}
