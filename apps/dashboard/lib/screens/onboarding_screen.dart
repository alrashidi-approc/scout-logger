import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../services/api_client.dart';
import '../services/dashboard_log_service.dart';
import '../theme/app_theme.dart';
import '../utils/responsive.dart';
import '../utils/screen_load.dart';
import '../widgets/page_header.dart';
import '../widgets/panel.dart';

class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({
    super.key,
    required this.projectId,
    this.report,
    this.onScan,
    this.api,
  });

  final String projectId;
  final Map<String, dynamic>? report;
  final VoidCallback? onScan;
  final ScoutApi? api;

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  late final _api = widget.api ?? ScoutApi();
  Map<String, dynamic>? _report;
  Map<String, dynamic>? _scan;
  bool _loading = true;
  bool _refreshing = false;
  bool _hasData = false;
  Object? _error;
  Timer? _poll;
  var _loadGen = 0;
  var _inFlight = false;

  bool get _seeded => widget.report != null;

  @override
  void initState() {
    super.initState();
    _report = widget.report;
    if (_seeded) {
      _loading = false;
      _hasData = true;
    } else {
      _load();
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    if (silent && _inFlight) return;
    final gen = ++_loadGen;
    _inFlight = true;
    _poll?.cancel();
    if (!silent) {
      setState(() => beginScreenLoad(
            hasData: _hasData,
            apply: ({required loading, required refreshing, error}) {
              _loading = loading;
              _refreshing = refreshing;
              _error = error;
            },
          ));
    }
    try {
      Map<String, dynamic>? scan;
      var report = _report;
      try {
        scan = await _api.fetchOnboardingScan(widget.projectId);
      } catch (_) {
        if (silent) scan = _scan;
      }
      final status = scan?['status'];
      final active = status == 'queued' || status == 'running';
      if (status == 'done' || (!silent && active && scan?['hasReport'] == true)) {
        try {
          report = await _api.fetchOnboardingReport(widget.projectId);
        } catch (_) {
          if (!silent) report = null;
        }
      }
      if (!mounted || gen != _loadGen) return;
      _inFlight = false;
      setState(() {
        _scan = scan;
        _report = report;
        if (silent) {
          _error = null;
        } else {
          _hasData = true;
          _loading = false;
          _refreshing = false;
        }
      });
      _armPoll(scan?['status']?.toString());
    } catch (e) {
      DashboardLogService.record(projectId: widget.projectId, message: formatLoadError(e));
      if (mounted && gen == _loadGen) {
        _inFlight = false;
        setState(() {
          _error = e;
          if (!silent) {
            _loading = false;
            _refreshing = false;
          }
        });
        if (silent) _armPoll(_scan?['status']?.toString());
      }
    }
  }

  void _armPoll(String? status) {
    _poll?.cancel();
    if (status == 'queued' || status == 'running') {
      _poll = Timer(const Duration(seconds: 3), () => _load(silent: true));
    }
  }

  Future<void> _scanNow() async {
    if (widget.onScan != null) {
      widget.onScan!();
      return;
    }
    await _api.startOnboardingScan(widget.projectId);
    await _load();
  }

  Future<void> _pause() async {
    await _api.pauseOnboardingScan(widget.projectId);
    await _load();
  }

  Future<void> _cancel() async {
    await _api.cancelOnboardingScan(widget.projectId);
    await _load();
  }

  Future<void> _resume() async {
    await _api.resumeOnboardingScan(widget.projectId);
    await _load();
  }

  List<Map<String, dynamic>> _maps(Object? raw) {
    if (raw is! List) return const [];
    return [for (final item in raw) if (item is Map) Map<String, dynamic>.from(item)];
  }

  Map<String, dynamic> _map(Object? raw) =>
      raw is Map ? Map<String, dynamic>.from(raw) : const <String, dynamic>{};

  String _expectedQuery(String token) {
    final http = RegExp(r'^http:(\S+) (\S+):(\d+)').firstMatch(token);
    if (http != null) {
      return 'tab=general&expectedMethod=${Uri.encodeQueryComponent(http.group(1)!)}'
          '&expectedPath=${Uri.encodeQueryComponent(http.group(2)!)}'
          '&expectedStatus=${http.group(3)}';
    }
    final fail = RegExp(r'^fail:(\S+) (\S+):').firstMatch(token);
    if (fail != null) {
      return 'tab=general&expectedMethod=${Uri.encodeQueryComponent(fail.group(1)!)}'
          '&expectedPath=${Uri.encodeQueryComponent(fail.group(2)!)}'
          '&expectedTimeout=1';
    }
    return 'tab=general';
  }

  @override
  Widget build(BuildContext context) {
    final report = _report ?? widget.report ?? const <String, dynamic>{};
    final screens = _map(report['screens']);
    final count = screens['count'] ?? 0;
    final health = _map(report['health']);
    final clusters = _map(report['clusters']);
    final status = _scan?['status']?.toString();
    final progress = _scanProgress(_scan?['progress']);
    final phase = _scan?['cursor'] is Map ? (_scan!['cursor'] as Map)['phase']?.toString() : null;
    final active = status == 'queued' || status == 'running';
    final showReport = (_report ?? widget.report) != null && (_seeded || status == 'done' || active);
    final statusLabel =
        'Status: $status · ${(progress * 100).round()}%${phase == null || phase.isEmpty ? '' : ' · $phase'}';

    final body = ListView(
      padding: pageInsets(context, top: 12, bottom: pagePad(context)),
      children: [
        DashboardPanel(
          title: 'Onboarding',
          subtitle: 'Scan the last 30 days. Suggestions stay owner-confirmed. No alerts are sent.',
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton(onPressed: _scanNow, child: const Text('Scan last 30 days')),
              if (status == 'running' || status == 'queued')
                OutlinedButton(onPressed: _seeded ? null : _pause, child: const Text('Pause')),
              if (status == 'running' || status == 'queued' || status == 'paused')
                OutlinedButton(onPressed: _seeded ? null : _cancel, child: const Text('Cancel')),
              if (status == 'paused')
                OutlinedButton(onPressed: _seeded ? null : _resume, child: const Text('Resume')),
            ],
          ),
        ),
        if (active) ...[
          const SizedBox(height: 12),
          DashboardPanel(
            title: 'Scan in progress',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(statusLabel),
                if (status == 'queued') ...[
                  const SizedBox(height: 4),
                  const Text('Waiting to start…', style: TextStyle(color: AppTheme.muted)),
                ],
                const SizedBox(height: 12),
                LinearProgressIndicator(value: progress),
              ],
            ),
          ),
        ] else if (status != null) ...[
          const SizedBox(height: 12),
          Text(statusLabel, style: const TextStyle(color: AppTheme.muted)),
          if (status == 'failed') ...[
            const SizedBox(height: 4),
            Text(
              _scan?['error']?.toString() ?? 'Scan failed',
              style: const TextStyle(color: AppTheme.error),
            ),
          ],
        ],
        if (showReport) ...[
          const SizedBox(height: 12),
          DashboardPanel(
            title: 'Screens',
            child: TextButton(
              onPressed: _seeded ? null : () => context.go('/p/${widget.projectId}/settings?tab=labs'),
              child: Text('$count screens found; choose which are critical'),
            ),
          ),
          const SizedBox(height: 12),
          DashboardPanel(
            title: 'Health',
            child: Text(
              'Sessions ${health['sessions'] ?? 0} · bad rate ${health['badRate'] ?? 0} · crash-free ${health['crashFree'] ?? 1}',
            ),
          ),
          const SizedBox(height: 12),
          DashboardPanel(
            title: 'Top problems',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final p in _maps(report['topProblems']))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text('${p['title'] ?? ''} — ${p['action'] ?? ''}'),
                  ),
                if (_maps(report['topProblems']).isEmpty) const Text('None yet'),
              ],
            ),
          ),
          const SizedBox(height: 12),
          DashboardPanel(
            title: 'Candidates',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final c in _maps(report['candidates']))
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('${c['title'] ?? c['id']}'),
                    subtitle: Text('lift ${c['lift'] ?? '-'} · support ${c['support'] ?? '-'}'),
                    trailing: TextButton(
                      onPressed: _seeded
                          ? null
                          : () async {
                              await _api.promotePattern(widget.projectId, '${c['id']}');
                              await _load();
                            },
                      child: const Text('Try in shadow'),
                    ),
                  ),
                if (_maps(report['candidates']).isEmpty) const Text('None yet'),
              ],
            ),
          ),
          const SizedBox(height: 12),
          DashboardPanel(
            title: 'Noise',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final n in _maps(report['noise']))
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('${n['token']}'),
                    subtitle: Text(n['noResponse'] == true ? 'No response from server' : 'Stable, low impact'),
                    trailing: TextButton(
                      onPressed: () {
                        final token = '${n['token'] ?? ''}';
                        context.go('/p/${widget.projectId}/settings?${_expectedQuery(token)}');
                      },
                      child: const Text('Add expected rule'),
                    ),
                  ),
                if (_maps(report['noise']).isEmpty) const Text('None yet'),
              ],
            ),
          ),
          const SizedBox(height: 12),
          DashboardPanel(
            title: 'Incidents',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final i in _maps(report['incidents']))
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('${i['metric']}'),
                    subtitle: Text('${i['startedAt']} → ${i['endedAt']}'),
                    trailing: i['id'] == null
                        ? null
                        : TextButton(
                            onPressed: _seeded
                                ? null
                                : () async {
                                    await _api.confirmIncident(widget.projectId, '${i['id']}');
                                    await _load();
                                  },
                            child: const Text('Confirm'),
                          ),
                  ),
                if (_maps(report['incidents']).isEmpty) const Text('None yet'),
              ],
            ),
          ),
          const SizedBox(height: 12),
          DashboardPanel(
            title: 'Signals',
            child: Text('${report['signals'] ?? {}}'),
          ),
          const SizedBox(height: 12),
          DashboardPanel(
            title: 'Flows',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final f in _maps(report['flows']))
                  Text('${(f['path'] is List ? (f['path'] as List).join(' → ') : f['flowId'])}'),
                if (_maps(report['flows']).isEmpty) const Text('None yet'),
              ],
            ),
          ),
          const SizedBox(height: 12),
          DashboardPanel(
            title: 'Clusters',
            child: Text(
              'Open issues ${clusters['openIssues'] ?? 0} · clusters ${clusters['clusterCount'] ?? 0}',
            ),
          ),
          const SizedBox(height: 12),
          DashboardPanel(
            title: 'Stuck markers',
            subtitle: 'Confirm in Settings. The scan does not write these.',
            child: Text((_maps(report['stuckMarkers']).isEmpty && (report['stuckMarkers'] is! List || (report['stuckMarkers'] as List).isEmpty))
                ? 'None proposed'
                : '${report['stuckMarkers']}'),
          ),
        ],
      ],
    );

    return Scaffold(
      backgroundColor: AppTheme.bg,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: pageInsets(context, top: pagePad(context)),
            child: const PageHeader(
              title: 'Onboarding',
              subtitle: 'First-day scan report. Shadow only.',
            ),
          ),
          Expanded(
            child: _seeded
                ? body
                : AsyncScreenBody(
                    loading: _loading,
                    refreshing: _refreshing,
                    error: _error,
                    onRetry: _load,
                    placeholderLayout: PlaceholderLayout.issues,
                    builder: (_) => body,
                  ),
          ),
        ],
      ),
    );
  }
}

double _scanProgress(Object? raw) {
  final n = raw is num ? raw.toDouble() : num.tryParse('$raw')?.toDouble() ?? 0;
  final fraction = n > 1 ? n / 100 : n;
  return fraction.clamp(0, 1);
}
