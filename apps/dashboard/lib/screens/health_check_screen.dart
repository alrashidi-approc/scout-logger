import 'package:flutter/material.dart';
import 'package:scout_models/scout_models.dart';

import '../services/api_client.dart';
import '../services/dashboard_log_service.dart';
import '../utils/labels.dart';
import '../theme/app_theme.dart';
import '../utils/clipboard.dart';
import '../utils/health_check_prompts.dart';
import '../utils/ui_visibility.dart';
import '../widgets/health_check_report_card.dart';
import '../widgets/page_header.dart';
import '../widgets/shared_uptime_history_view.dart';

const _defaultScript = '''import 'dart:convert';
import 'dart:io';

// --- Config (edit here — saved with the script in Scout) ---
const exampleHealthUrl = 'https://example.com/health';
const includeWrite = false;

const globalDeadline = Duration(seconds: 280);
const checkTimeout = Duration(seconds: 10);

bool pastDeadline(Stopwatch sw) => sw.elapsed >= globalDeadline;

void emitReport({
  required List<Map<String, dynamic>> checks,
  required List<String> allIds,
  String? current,
  List<String> pending = const [],
}) {
  final ok = checks.where((c) => c['status'] == 'ok').length;
  final fail = checks.where((c) => c['status'] == 'fail').length;
  final timeout = checks.where((c) => c['status'] == 'timeout').length;
  final skipped = checks.where((c) => c['status'] == 'skipped').length;
  final completed = checks.length;
  final total = allIds.length;
  final pendingN = pending.isNotEmpty ? pending.length : total - completed - (current == null ? 0 : 1);
  final verdict = fail + timeout == 0 && pendingN == 0 ? 'healthy' : ok > 0 ? 'degraded' : 'unhealthy';
  final summary = current == null
      ? '\$ok/\$total ok\${fail > 0 ? ', \$fail fail' : ''}\${timeout > 0 ? ', \$timeout timeout' : ''}'
      : '\$completed/\$total done — running \$current';
  stdout.writeln('SCOUT_REPORT:\${jsonEncode({
    'verdict': verdict,
    'summary': summary,
    'checks': checks,
    'stats': {'total': total, 'completed': completed, 'ok': ok, 'fail': fail, 'timeout': timeout, 'skipped': skipped, 'pending': pendingN},
    if (current != null) 'current': current,
    if (pending.isNotEmpty) 'pending': pending,
  })}');
  stdout.flush();
}

Map<String, dynamic> checkResult({required String name, required String status, required String url, required int latencyMs, required String detail}) =>
    {'name': name, 'status': status, 'url': url, 'latencyMs': latencyMs, 'detail': detail};

Future<void> main() async {
  final sw = Stopwatch()..start();
  const allIds = ['example.health'];
  final checks = <Map<String, dynamic>>[];

  for (var i = 0; i < allIds.length; i++) {
    if (pastDeadline(sw)) break;
    final id = allIds[i];
    final url = exampleHealthUrl;
    final pending = allIds.sublist(i + 1);
    emitReport(checks: checks, allIds: allIds, current: id, pending: pending);
    stderr.writeln('→ \$id');
    final rowSw = Stopwatch()..start();
    try {
      final client = HttpClient();
      final req = await client.getUrl(Uri.parse(url)).timeout(checkTimeout);
      final res = await req.close().timeout(checkTimeout);
      rowSw.stop();
      final code = res.statusCode;
      await res.drain();
      client.close(force: true);
      checks.add(checkResult(
        name: id,
        status: code >= 200 && code < 300 ? 'ok' : 'fail',
        url: url,
        latencyMs: rowSw.elapsedMilliseconds,
        detail: 'HTTP \$code',
      ));
    } on TimeoutException {
      rowSw.stop();
      checks.add(checkResult(name: id, status: 'timeout', url: url, latencyMs: rowSw.elapsedMilliseconds, detail: 'TimeoutException after 10s'));
    } catch (e) {
      rowSw.stop();
      checks.add(checkResult(name: id, status: 'fail', url: url, latencyMs: rowSw.elapsedMilliseconds, detail: '\$e'));
    }
    emitReport(checks: checks, allIds: allIds);
  }
  emitReport(checks: checks, allIds: allIds);
}
''';

class HealthCheckScreen extends StatefulWidget {
  const HealthCheckScreen({super.key, required this.projectId});

  final String projectId;

  @override
  State<HealthCheckScreen> createState() => _HealthCheckScreenState();
}

class _HealthCheckScreenState extends State<HealthCheckScreen> {
  final _api = ScoutApi();
  final _scriptCtrl = TextEditingController();
  final _uptimeUrlCtrl = TextEditingController();
  bool _loading = true;
  bool _saving = false;
  bool _savingUptime = false;
  bool _checkingUptime = false;
  bool _running = false;
  Object? _error;
  Map<String, dynamic>? _latestRun;
  List<Map<String, dynamic>> _runs = [];
  String? _scriptUpdatedAt;
  Map<String, dynamic>? _share;
  bool _uptimeEnabled = false;
  Map<String, dynamic>? _uptime;
  int _uptimeIntervalMinutes = kUptimeMonitorIntervalMinutes;
  Map<String, dynamic>? _uptimeHistory;
  bool _sharingUptime = false;

  @override
  void dispose() {
    _scriptCtrl.dispose();
    _uptimeUrlCtrl.dispose();
    super.dispose();
  }

  String _urlsTextFromUptime(Map<String, dynamic>? uptime) =>
      UptimeMonitorConfig.fromJson(uptime).urlsText;

  List<Map<String, dynamic>> _targetsPayload() {
    final cfg = UptimeMonitorConfig.fromUrlsText(
      enabled: _uptimeEnabled,
      text: _uptimeUrlCtrl.text,
      previous: UptimeMonitorConfig.fromJson(_uptime).targets,
    );
    return [for (final t in cfg.targets) t.toJson()];
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await _api.fetchHealthCheck(widget.projectId);
      final runs = await _api.fetchHealthCheckRuns(widget.projectId);
      final scriptMeta = jsonMap(data['script']);
      final script = scriptMeta['script'] as String?;
      final uptime = data['uptime'] == null ? null : jsonMap(data['uptime']);
      Map<String, dynamic>? history;
      if (uptime?['enabled'] == true) {
        try {
          history = await _api.fetchUptimeHistory(widget.projectId);
        } catch (_) {}
      }
      if (!mounted) return;
      setState(() {
        _scriptCtrl.text =
            (script != null && script.isNotEmpty) ? script : _defaultScript;
        _scriptUpdatedAt = scriptMeta['updatedAt'] as String?;
        _latestRun =
            data['latestRun'] == null ? null : jsonMap(data['latestRun']);
        _share = data['share'] == null ? null : jsonMap(data['share']);
        _runs = runs;
        _uptime = uptime;
        _uptimeEnabled = uptime?['enabled'] == true;
        _uptimeUrlCtrl.text = _urlsTextFromUptime(uptime);
        _uptimeIntervalMinutes =
            (data['uptimeIntervalMinutes'] as num?)?.toInt() ??
                kUptimeMonitorIntervalMinutes;
        _uptimeHistory = history;
        _loading = false;
      });
    } catch (e, st) {
      DashboardLogService.record(
          projectId: widget.projectId,
          message: formatLoadError(e),
          context: {'stack': '$st'});
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  Future<void> _saveUptime() async {
    setState(() => _savingUptime = true);
    try {
      final saved = await _api.saveHealthCheckUptime(
        widget.projectId,
        enabled: _uptimeEnabled,
        urlsText: _uptimeUrlCtrl.text,
        targets: _targetsPayload(),
      );
      if (!mounted) return;
      setState(() {
        _uptime = saved;
        _uptimeEnabled = saved['enabled'] == true;
        _uptimeUrlCtrl.text = _urlsTextFromUptime(saved);
        _savingUptime = false;
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Uptime monitor saved')));
    } catch (e, st) {
      DashboardLogService.record(
          projectId: widget.projectId,
          message: formatLoadError(e),
          context: {'stack': '$st'});
      if (!mounted) return;
      setState(() => _savingUptime = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(formatLoadError(e))));
    }
  }

  Future<void> _checkUptimeNow() async {
    setState(() => _checkingUptime = true);
    try {
      await _api.saveHealthCheckUptime(
        widget.projectId,
        enabled: _uptimeEnabled,
        urlsText: _uptimeUrlCtrl.text,
        targets: _targetsPayload(),
      );
      final result = await _api.checkHealthCheckUptime(widget.projectId);
      if (!mounted) return;
      setState(() {
        _uptime = result;
        _checkingUptime = false;
      });
      final statuses = <String>[];
      final rawTargets = result['targets'];
      if (rawTargets is List) {
        for (final t in rawTargets) {
          if (t is Map && t['lastStatus'] != null) {
            statuses.add(t['lastStatus'].toString());
          }
        }
      } else if (result['lastStatus'] != null) {
        statuses.add(result['lastStatus'].toString());
      }
      final msg = statuses.contains('down')
          ? 'Server unreachable — emergency alert after confirm retries'
          : statuses.contains('probe_unreachable')
              ? 'Expected (region) — not an outage'
              : statuses.contains('confirming')
                  ? 'Unreachable — confirming with retries before alert'
                  : statuses.isNotEmpty && statuses.every((s) => s == 'ok' || s == 'disabled')
                      ? 'Server reachable'
                      : 'Uptime check finished';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
      try {
        final history = await _api.fetchUptimeHistory(widget.projectId);
        if (mounted) setState(() => _uptimeHistory = history);
      } catch (_) {}
    } catch (e, st) {
      DashboardLogService.record(
          projectId: widget.projectId,
          message: formatLoadError(e),
          context: {'stack': '$st'});
      if (!mounted) return;
      setState(() => _checkingUptime = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(formatLoadError(e))));
    }
  }

  Future<void> _shareUptimeHistory() async {
    setState(() => _sharingUptime = true);
    try {
      final share = await _api.shareUptimeHistory(widget.projectId);
      final url = share['url']?.toString() ?? '';
      if (!mounted) return;
      setState(() => _sharingUptime = false);
      if (url.isNotEmpty) {
        await copyWithFeedback(context, url, message: '7-day uptime report link copied');
      }
    } catch (e, st) {
      DashboardLogService.record(
          projectId: widget.projectId,
          message: formatLoadError(e),
          context: {'stack': '$st'});
      if (!mounted) return;
      setState(() => _sharingUptime = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(formatLoadError(e))));
    }
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      final saved =
          await _api.saveHealthCheckScript(widget.projectId, _scriptCtrl.text);
      if (!mounted) return;
      setState(() {
        _scriptUpdatedAt = saved['updatedAt'] as String?;
        _saving = false;
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Script saved')));
    } catch (e, st) {
      DashboardLogService.record(
          projectId: widget.projectId,
          message: formatLoadError(e),
          context: {'stack': '$st'});
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(formatLoadError(e))));
    }
  }

  Future<void> _run() async {
    setState(() => _running = true);
    try {
      final result = await _api.runHealthCheck(widget.projectId);
      if (!mounted) return;
      setState(() {
        _latestRun = result['run'] == null ? null : jsonMap(result['run']);
        _share = result['share'] == null ? null : jsonMap(result['share']);
        _running = false;
      });
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Health check finished')));
    } catch (e, st) {
      DashboardLogService.record(
          projectId: widget.projectId,
          message: formatLoadError(e),
          context: {'stack': '$st'});
      if (!mounted) return;
      setState(() => _running = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(formatLoadError(e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    return AsyncScreenBody(
      loading: _loading,
      error: _error,
      onRetry: _load,
      builder: (context) => ListView(
        padding: const EdgeInsets.all(20),
        children: [
          PageHeader(
            title: Labels.uptime.label,
            subtitle:
                'Light uptime ping every $_uptimeIntervalMinutes min, plus optional full script checks.',
            actions: [
              FilledButton.icon(
                onPressed: (_saving || _running) ? null : _save,
                icon: _saving
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.save_outlined, size: 18),
                label: const Text('Save script'),
              ),
              FilledButton.tonalIcon(
                onPressed: (_saving || _running) ? null : _run,
                icon: _running
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.play_arrow_outlined, size: 18),
                label: const Text('Run check'),
              ),
            ],
          ),
          const SizedBox(height: 20),
          _UptimeCard(
            enabled: _uptimeEnabled,
            urlCtrl: _uptimeUrlCtrl,
            uptime: _uptime,
            intervalMinutes: _uptimeIntervalMinutes,
            saving: _savingUptime,
            checking: _checkingUptime,
            onEnabled: (v) => setState(() => _uptimeEnabled = v),
            onSave: _saveUptime,
            onCheckNow: _checkUptimeNow,
            onReachability: (url, reachability) {
              final cfg = UptimeMonitorConfig.fromJson(_uptime);
              setState(() {
                _uptime = cfg
                    .copyWith(targets: [
                      for (final t in cfg.targets)
                        t.url.trim() == url.trim()
                            ? t.copyWith(expectedReachability: reachability)
                            : t,
                    ])
                    .toJson();
              });
            },
          ),
          if (_uptimeEnabled &&
              _uptimeHistory != null &&
              UiVisibilityStore.instance.isShown(UiVisibilityKeys.uptimeHistory)) ...[
            const SizedBox(height: 16),
            _UptimeHistoryCard(
              history: _uptimeHistory!,
              sharing: _sharingUptime,
              onShare: _shareUptimeHistory,
            ),
          ],
          if (_running) ...[
            const SizedBox(height: 20),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Row(
                  children: [
                    const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(strokeWidth: 2)),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('Running health check…',
                              style: TextStyle(fontWeight: FontWeight.w600)),
                          Text('This may take a few minutes for large scripts.',
                              style: TextStyle(
                                  color: AppTheme.muted, fontSize: 12)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
          if (_latestRun != null && !_running) ...[
            const SizedBox(height: 20),
            const Text('Latest report',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
            const SizedBox(height: 8),
            HealthCheckReportCard(run: _latestRun!),
          ],
          if (_share != null) ...[
            const SizedBox(height: 16),
            _ShareLinkCard(share: _share!),
          ],
          const SizedBox(height: 20),
          _PromptCard(
            step: 1,
            title: 'Generate API reference (in your app repo)',
            hint:
                'Replace {APP_NAME} and {SOURCE_HINTS}, run in Cursor/Claude/etc., save the MD file.',
            prompt: HealthCheckPrompts.prompt1GenerateApiReference,
          ),
          const SizedBox(height: 12),
          _PromptCard(
            step: 2,
            title: 'Convert MD → Dart script',
            hint:
                'Paste your API reference MD where indicated, then copy the generated script.',
            prompt: HealthCheckPrompts.prompt2ConvertToDartScript,
          ),
          const SizedBox(height: 20),
          const Text('3. Paste script here',
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
          const SizedBox(height: 8),
          if (_scriptUpdatedAt != null)
            Text('Last saved: $_scriptUpdatedAt',
                style: const TextStyle(color: AppTheme.muted, fontSize: 12)),
          if (_scriptUpdatedAt != null) const SizedBox(height: 8),
          TextField(
            controller: _scriptCtrl,
            maxLines: 18,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            decoration: const InputDecoration(
              labelText: 'health_check.dart',
              alignLabelWithHint: true,
              border: OutlineInputBorder(),
            ),
          ),
          if (_runs.length > 1) ...[
            const SizedBox(height: 24),
            const Text('History',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
            const SizedBox(height: 8),
            ..._runs.map((r) => _HistoryTile(
                run: r,
                selected: r['id'] == _latestRun?['id'],
                onTap: () => setState(() => _latestRun = r))),
          ],
        ],
      ),
    );
  }
}

class _UptimeHistoryCard extends StatelessWidget {
  const _UptimeHistoryCard({
    required this.history,
    required this.sharing,
    required this.onShare,
  });

  final Map<String, dynamic> history;
  final bool sharing;
  final VoidCallback onShare;

  @override
  Widget build(BuildContext context) {
    final days = (history['days'] as num?)?.toInt() ?? kUptimeHistoryDefaultDays;
    final stats = history['stats'] is Map
        ? Map<String, dynamic>.from(history['stats'] as Map)
        : <String, dynamic>{};
    final outages = uptimeOutagesFromJson(history['outages']);
    final uptimePct = (stats['uptimePercent'] as num?)?.toDouble() ?? 100;
    final outageCount = (stats['outageCount'] as num?)?.toInt() ?? outages.length;
    final downMs = (stats['downMs'] as num?)?.toInt() ?? 0;
    final downMins = (downMs / 60000).round();

    return Card(
      clipBehavior: Clip.antiAlias,
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          initiallyExpanded: false,
          tilePadding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          title: const Text('Uptime history',
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              '${uptimePct.toStringAsFixed(1)}% uptime · $outageCount outage${outageCount == 1 ? '' : 's'}'
              '${downMins > 0 ? ' · ~${downMins}m unavailable' : ''} · last $days days',
              style: const TextStyle(color: AppTheme.muted, fontSize: 12),
            ),
          ),
          trailing: TextButton.icon(
            onPressed: sharing ? null : onShare,
            icon: sharing
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.link_outlined, size: 16),
            label: const Text('Share'),
          ),
          children: [
            Text(
              'Scout records each light ping for $kUptimeProbeRetentionDays days. '
              'Share a report with the server team for investigation.',
              style: const TextStyle(color: AppTheme.muted, fontSize: 13),
            ),
            const SizedBox(height: 12),
            if (outages.isEmpty)
              const Text('No unavailable windows in this period.',
                  style: TextStyle(color: AppTheme.muted, fontSize: 13))
            else
              for (final o in outages.take(8)) ...[
                _CompactOutageRow(outage: o),
                const SizedBox(height: 6),
              ],
          ],
        ),
      ),
    );
  }
}

class _CompactOutageRow extends StatelessWidget {
  const _CompactOutageRow({required this.outage});
  final Map<String, dynamic> outage;

  @override
  Widget build(BuildContext context) {
    final url = outage['url']?.toString() ?? '';
    final started = outage['startedAt']?.toString() ?? '';
    final ongoing = outage['ongoing'] == true;
    final detail = outage['lastDetail']?.toString();
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppTheme.error.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${ongoing ? 'ONGOING' : 'OUTAGE'} · $url',
            style: const TextStyle(
                fontWeight: FontWeight.w600, fontSize: 12, color: AppTheme.error),
          ),
          Text(
            started + (detail != null && detail.isNotEmpty ? ' — $detail' : ''),
            style: const TextStyle(fontSize: 11, color: AppTheme.muted),
          ),
        ],
      ),
    );
  }
}

class _UptimeCard extends StatelessWidget {
  const _UptimeCard({
    required this.enabled,
    required this.urlCtrl,
    required this.uptime,
    required this.intervalMinutes,
    required this.saving,
    required this.checking,
    required this.onEnabled,
    required this.onSave,
    required this.onCheckNow,
    required this.onReachability,
  });

  final bool enabled;
  final TextEditingController urlCtrl;
  final Map<String, dynamic>? uptime;
  final int intervalMinutes;
  final bool saving;
  final bool checking;
  final ValueChanged<bool> onEnabled;
  final VoidCallback onSave;
  final VoidCallback onCheckNow;
  final void Function(String url, String reachability) onReachability;

  @override
  Widget build(BuildContext context) {
    final targets = <Map<String, dynamic>>[];
    final rawTargets = uptime?['targets'];
    if (rawTargets is List) {
      for (final t in rawTargets) {
        if (t is Map) targets.add(Map<String, dynamic>.from(t));
      }
    } else if (uptime?['url'] != null) {
      targets.add(Map<String, dynamic>.from(uptime!));
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Server URL uptime',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
            const SizedBox(height: 4),
            Text(
              'Light ping every $intervalMinutes minutes from Scout (DNS + HTTP). '
              'Add one URL per line if the app uses multiple servers. '
              'A failure is confirmed with retries at ${kUptimeConfirmRetry1Minutes}m then '
              '${kUptimeConfirmRetry2Minutes}m before an emergency alert (avoids flaps / restarts).',
              style: const TextStyle(color: AppTheme.muted, fontSize: 13),
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Watch these URLs automatically'),
              value: enabled,
              onChanged: onEnabled,
            ),
            TextField(
              controller: urlCtrl,
              minLines: 2,
              maxLines: 6,
              decoration: const InputDecoration(
                labelText: 'Server URLs',
                hintText:
                    'https://api.example.com/health\nhttps://auth.example.com/health',
                alignLabelWithHint: true,
                border: OutlineInputBorder(),
              ),
              keyboardType: TextInputType.url,
              autocorrect: false,
            ),
            if (targets.isNotEmpty) ...[
              const SizedBox(height: 12),
              for (final t in targets) ...[
                _UptimeReachabilityRow(
                  target: t,
                  onChanged: (v) => onReachability(t['url']?.toString() ?? '', v),
                ),
                if (t['lastStatus'] != null) ...[
                  const SizedBox(height: 8),
                  _UptimeStatusRow(target: t),
                ],
                const SizedBox(height: 8),
              ],
            ] else
              const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: saving ? null : onSave,
                  icon: saving
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white))
                      : const Icon(Icons.save_outlined, size: 18),
                  label: const Text('Save uptime'),
                ),
                FilledButton.tonalIcon(
                  onPressed: (checking || !enabled) ? null : onCheckNow,
                  icon: checking
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.network_check, size: 18),
                  label: const Text('Check now'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _UptimeReachabilityRow extends StatelessWidget {
  const _UptimeReachabilityRow({required this.target, required this.onChanged});

  final Map<String, dynamic> target;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final url = target['url']?.toString() ?? '';
    final value = parseUptimeReachability(target['expectedReachability']);
    return Row(
      children: [
        Expanded(
          child: Text(url, style: const TextStyle(fontSize: 12, color: AppTheme.muted)),
        ),
        DropdownButton<String>(
          value: value,
          items: const [
            DropdownMenuItem(value: kUptimeReachabilityPublic, child: Text('Public')),
            DropdownMenuItem(value: kUptimeReachabilityGeoRestricted, child: Text('Expected (region)')),
            DropdownMenuItem(value: kUptimeReachabilityDisabled, child: Text('Disabled')),
          ],
          onChanged: (v) {
            if (v != null) onChanged(v);
          },
        ),
      ],
    );
  }
}

class _UptimeStatusRow extends StatelessWidget {
  const _UptimeStatusRow({required this.target});

  final Map<String, dynamic> target;

  @override
  Widget build(BuildContext context) {
    final status = target['lastStatus']?.toString() ?? '';
    final reachability = parseUptimeReachability(target['expectedReachability']);
    final expected = uptimeStatusIsExpected(status, expectedReachability: reachability);
    final ok = status == 'ok';
    final down = status == 'down';
    final confirming = status == 'confirming';
    final color = ok || expected
        ? AppTheme.success
        : down
            ? AppTheme.error
            : confirming
                ? AppTheme.warning
                : AppTheme.muted;
    final url = target['url']?.toString() ?? '';
    final detail = target['lastDetail']?.toString();
    final checkedAt = target['lastCheckedAt']?.toString();
    final latency = target['lastLatencyMs'];
    final label = expected ? kUptimeProbeUnreachableLabel : uptimeStatusLabel(status);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$label · $url',
            style: TextStyle(
                fontWeight: FontWeight.w700, color: color, fontSize: 13),
          ),
          if (confirming)
            const Text(
              'Failed once — rechecking in 2m then 4m before alerting',
              style: TextStyle(fontSize: 12),
            ),
          if (expected)
            const Text(
              'Expected from this probe region — employee traffic is used to detect a real outage.',
              style: TextStyle(fontSize: 12),
            ),
          if (detail != null && !expected)
            Text(detail, style: const TextStyle(fontSize: 12)),
          if (checkedAt != null || latency != null)
            Text(
              [
                if (checkedAt != null) 'Last check: $checkedAt',
                if (latency != null) '${latency}ms',
              ].join(' · '),
              style: const TextStyle(fontSize: 12, color: AppTheme.muted),
            ),
        ],
      ),
    );
  }
}

class _PromptCard extends StatelessWidget {
  const _PromptCard(
      {required this.step,
      required this.title,
      required this.hint,
      required this.prompt});

  final int step;
  final String title;
  final String hint;
  final String prompt;

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          initiallyExpanded: step == 1,
          tilePadding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
          title: Text('$step. $title',
              style:
                  const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 8),
            child: Text(hint,
                style: const TextStyle(color: AppTheme.muted, fontSize: 12)),
          ),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () => copyWithFeedback(context, prompt,
                      message: 'Prompt copied'),
                  icon: const Icon(Icons.copy_outlined, size: 16),
                  label: const Text('Copy prompt'),
                ),
              ),
            ),
            Container(
              width: double.infinity,
              color: AppTheme.codeBg,
              padding: const EdgeInsets.all(12),
              child: SelectableText(
                prompt,
                style: const TextStyle(
                    fontFamily: 'monospace', fontSize: 11, height: 1.4),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ShareLinkCard extends StatelessWidget {
  const _ShareLinkCard({required this.share});

  final Map<String, dynamic> share;

  @override
  Widget build(BuildContext context) {
    final url = share['url'] as String? ?? '';
    final updatedAt = share['updatedAt'] as String?;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(Icons.link_outlined, size: 18, color: AppTheme.muted),
                SizedBox(width: 8),
                Text('Public snapshot link',
                    style: TextStyle(fontWeight: FontWeight.w600)),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Same results until the next health check run. Share with anyone — no login.',
              style: TextStyle(color: AppTheme.muted, fontSize: 12),
            ),
            if (updatedAt != null) ...[
              const SizedBox(height: 4),
              Text('Snapshot updated: $updatedAt',
                  style: TextStyle(color: AppTheme.muted, fontSize: 11)),
            ],
            const SizedBox(height: 12),
            SelectableText(url,
                style: const TextStyle(fontSize: 12, fontFamily: 'monospace')),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: url.isEmpty
                    ? null
                    : () => copyWithFeedback(context, url,
                        message: 'Share link copied'),
                icon: const Icon(Icons.copy_outlined, size: 16),
                label: const Text('Copy link'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HistoryTile extends StatelessWidget {
  const _HistoryTile(
      {required this.run, required this.selected, required this.onTap});

  final Map<String, dynamic> run;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final report = run['report'] is Map
        ? HealthCheckReport.fromJson(
            Map<String, dynamic>.from(run['report'] as Map))
        : null;
    final stats = report?.stats;
    final okLabel = stats != null
        ? '${stats.ok}/${stats.total} ok'
        : '${report?.okCount ?? 0}/${report?.checks.length ?? 0} ok';
    final issues = (report?.failCount ?? 0) + (report?.timeoutCount ?? 0);
    final duration = (run['durationMs'] as num?)?.toInt();
    final durLabel = duration == null
        ? '—'
        : duration >= 1000
            ? '${(duration / 1000).toStringAsFixed(1)}s'
            : '${duration}ms';
    return Card(
      margin: const EdgeInsets.only(bottom: 6),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(
            color: selected ? AppTheme.primary : AppTheme.border,
            width: selected ? 1.5 : 1),
      ),
      child: ListTile(
        selected: selected,
        onTap: onTap,
        leading: CircleAvatar(
          radius: 14,
          backgroundColor: (report != null
                  ? HealthCheckReportCard.verdictColor(report.verdict)
                  : AppTheme.muted)
              .withValues(alpha: 0.12),
          child: Icon(
            report != null ? Icons.monitor_heart_outlined : Icons.help_outline,
            size: 16,
            color: report != null
                ? HealthCheckReportCard.verdictColor(report.verdict)
                : AppTheme.muted,
          ),
        ),
        title: Text(
            report?.summary ?? '${run['status']} · ${run['startedAt'] ?? ''}',
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
        subtitle: report != null
            ? Text(
                '$okLabel · ${report.verdict}${issues > 0 ? ' · $issues issue${issues == 1 ? '' : 's'}' : ''}',
                style: const TextStyle(fontSize: 11))
            : null,
        trailing: Text(durLabel,
            style: const TextStyle(
                color: AppTheme.muted,
                fontSize: 12,
                fontWeight: FontWeight.w600)),
      ),
    );
  }
}
