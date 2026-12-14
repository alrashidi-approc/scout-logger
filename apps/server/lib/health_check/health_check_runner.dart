import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:scout_models/scout_models.dart';

import '../config/server_config.dart';
import '../notifications/notification_service.dart';
import '../store/health_check_store.dart';
import '../store/scout_store.dart';
import 'network_probe.dart';

const healthCheckTimeout = Duration(seconds: 300);

/// Dart VM for health scripts. Production uses bundled /opt/dart; dev uses `dart run bin/server.dart`.
String resolveDartExecutable() {
  const bundled = '/opt/dart/bin/dart';
  if (File(bundled).existsSync()) return bundled;
  final fromEnv = Platform.environment['SCOUT_DART_BIN'];
  if (fromEnv != null && fromEnv.isNotEmpty && File(fromEnv).existsSync()) return fromEnv;
  final exe = Platform.resolvedExecutable;
  if (exe.endsWith('dart') || exe.contains('/dart-sdk/') || exe.contains('/dart/')) return exe;
  return 'dart';
}

HealthCheckReport? parseHealthCheckReportLine(String line) {
  var raw = line.trim();
  if (raw.isEmpty) return null;
  const prefix = 'SCOUT_REPORT:';
  if (raw.startsWith(prefix)) raw = raw.substring(prefix.length).trim();
  try {
    final decoded = Map<String, dynamic>.from(jsonDecode(raw) as Map);
    final verdict = decoded['verdict']?.toString();
    final summary = decoded['summary']?.toString();
    if (verdict == null || summary == null) return null;
    return HealthCheckReport.fromJson(decoded);
  } catch (_) {
    return null;
  }
}

/// Full decoded report map (preserves fields not in [HealthCheckReport]).
Map<String, dynamic>? parseHealthCheckReportRaw(String line) {
  var raw = line.trim();
  if (raw.isEmpty) return null;
  const prefix = 'SCOUT_REPORT:';
  if (raw.startsWith(prefix)) raw = raw.substring(prefix.length).trim();
  try {
    return Map<String, dynamic>.from(jsonDecode(raw) as Map);
  } catch (_) {
    return null;
  }
}

/// Picks the richest report from stdout (most checks, or last valid line).
HealthCheckReport? parseHealthCheckReport(String stdout) {
  HealthCheckReport? best;
  for (final line in stdout.split('\n')) {
    final report = parseHealthCheckReportLine(line);
    if (report == null) continue;
    if (best == null || report.checks.length >= best.checks.length) best = report;
  }
  return best;
}

HealthCheckReport _timeoutReport(HealthCheckReport? partial, {required int limitSec}) {
  if (partial == null) {
    return HealthCheckReport(
      verdict: 'unhealthy',
      summary: 'Script exceeded ${limitSec}s with no progress output',
      checks: const [],
      timedOutAt: 'script',
    );
  }
  final at = partial.current ?? partial.timedOutAt ?? 'unknown';
  return HealthCheckReport(
    verdict: partial.okCount > 0 ? 'degraded' : 'unhealthy',
    summary: 'Timed out at $at — ${partial.checks.length} check(s) completed before ${limitSec}s limit',
    checks: partial.checks,
    stats: partial.stats,
    current: partial.current,
    timedOutAt: at,
    pending: partial.pending,
    wafLearning: partial.wafLearning,
    networkProbe: partial.networkProbe,
  );
}

class HealthCheckRunner {
  HealthCheckRunner(this.store, this.scoutStore, this.config, {this.notifications});

  final HealthCheckStore store;
  final ScoutStore scoutStore;
  final ServerConfig config;
  final NotificationService? notifications;

  Future<void> _publishShareSnapshot(
    String projectId,
    Map<String, dynamic> run,
    String? triggeredBy,
  ) async {
    final report = run['report'];
    if (report == null) return;
    await scoutStore.upsertHealthCheckShareSnapshot(
      projectId: projectId,
      createdBy: triggeredBy,
      snapshot: {
        'runId': run['id'],
        'status': run['status'],
        if (run['startedAt'] != null) 'startedAt': run['startedAt'],
        if (run['finishedAt'] != null) 'finishedAt': run['finishedAt'],
        if (run['durationMs'] != null) 'durationMs': run['durationMs'],
        'report': report is Map ? Map<String, dynamic>.from(report) : report,
      },
    );
  }

  Future<void> _maybeNotify(String projectId, Map<String, dynamic> run) async {
    final svc = notifications;
    if (svc == null) return;
    try {
      final cfg = await svc.store.getConfig(projectId);
      final platform = await svc.platformStore.getNotificationPolicy();
      final report = run['report'];
      await svc.onHealthCheckFinished(
        projectId: projectId,
        runId: '${run['id']}',
        status: '${run['status']}',
        report: report is Map ? Map<String, dynamic>.from(report) : null,
        notifications: cfg,
        platform: platform,
      );
    } catch (e) {
      stderr.writeln('health-check notify error: $e');
    }
  }

  Future<Map<String, dynamic>> _probeWithRegion(String projectId, String script) async {
    final raw = await runNetworkProbe(script);
    final successes = <String, int>{};
    final reach = <String, String>{};
    final uptime = await store.getUptime(projectId);
    for (final t in uptime.targets) {
      final host = Uri.tryParse(t.url)?.host.toLowerCase();
      if (host == null || host.isEmpty) continue;
      reach[host] = t.expectedReachability;
    }
    for (final p in (raw['probes'] as List? ?? const [])) {
      if (p is! Map) continue;
      final host = p['host']?.toString().toLowerCase() ?? '';
      if (host.isEmpty) continue;
      successes[host] = await scoutStore.recentNetworkSuccesses(projectId, host);
    }
    return applyProbeRegionAwareness(
      raw,
      deviceSuccessesByHost: successes,
      expectedReachabilityByHost: reach,
    );
  }

  Future<Map<String, dynamic>> run(String projectId, {String? triggeredBy}) async {
    if (await store.hasRunningRun(projectId)) {
      throw StateError('A health check is already running for this project');
    }

    final scriptMeta = await store.getScript(projectId);
    final script = scriptMeta?['script'] as String?;
    if (script == null || script.trim().isEmpty) {
      throw ArgumentError('No health check script saved for this project');
    }

    final runId = await store.createRun(projectId: projectId, triggeredBy: triggeredBy);
    final sw = Stopwatch()..start();
    final networkProbe = await _probeWithRegion(projectId, script);
    Directory? tempDir;
    Process? process;

    try {
      tempDir = await Directory.systemTemp.createTemp('scout-health-$projectId-');
      final scriptFile = File('${tempDir.path}/health_check.dart');
      await scriptFile.writeAsString(script);

      process = await Process.start(
        resolveDartExecutable(),
        ['run', scriptFile.path],
        workingDirectory: tempDir.path,
        includeParentEnvironment: false,
        environment: {
          if (Platform.environment['PATH'] case final path?) 'PATH': path,
          if (Platform.environment['HOME'] case final home?) 'HOME': home,
          'SCOUT_PROJECT_ID': projectId,
          'SCOUT_PUBLIC_URL': config.publicUrl,
        },
        runInShell: false,
      );

      final stdoutBuf = StringBuffer();
      final stderrBuf = StringBuffer();
      HealthCheckReport? latestReport;
      Map<String, dynamic>? latestReportRaw;

      final stdoutDone = process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
        stdoutBuf.writeln(line);
        final raw = parseHealthCheckReportRaw(line);
        if (raw != null) latestReportRaw = raw;
        final report = parseHealthCheckReportLine(line);
        if (report != null) latestReport = report;
      });

      final stderrDone = process.stderr
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) => stderrBuf.writeln(line));

      int exitCode;
      try {
        exitCode = await process.exitCode.timeout(healthCheckTimeout);
      } on TimeoutException {
        process.kill(ProcessSignal.sigterm);
        try {
          exitCode = await process.exitCode.timeout(const Duration(seconds: 3));
        } catch (_) {
          process.kill(ProcessSignal.sigkill);
          exitCode = -1;
        }
        sw.stop();
        await stdoutDone.cancel();
        await stderrDone.cancel();
        final stdoutStr = stdoutBuf.toString();
        final stderrStr = stderrBuf.toString();
        final partial = latestReport ?? parseHealthCheckReport(stdoutStr);
        final report = _timeoutReport(partial, limitSec: healthCheckTimeout.inSeconds);
        final reportJson = mergeReportWithProbe(latestReportRaw ?? report.toJson(), networkProbe);
        await store.finishRun(
          runId: runId,
          status: 'timeout',
          exitCode: exitCode,
          stdout: stdoutStr.isEmpty ? null : stdoutStr,
          stderr: stderrStr.isEmpty ? 'Script exceeded ${healthCheckTimeout.inSeconds}s timeout' : stderrStr.toString(),
          report: report,
          reportJson: reportJson,
          durationMs: sw.elapsedMilliseconds,
        );
        final timedRun = await store.getRun(projectId, runId);
        if (timedRun != null) {
          await _publishShareSnapshot(projectId, timedRun, triggeredBy);
          await _maybeNotify(projectId, timedRun);
        }
        return timedRun ?? {'id': runId, 'status': 'timeout', 'report': report.toJson()};
      }

      sw.stop();
      await stdoutDone.cancel();
      await stderrDone.cancel();

      final stdoutStr = stdoutBuf.toString();
      final stderrStr = stderrBuf.toString();
      final report = latestReport ?? parseHealthCheckReport(stdoutStr);
      final status = report != null ? 'success' : 'failed';
      final reportJson = mergeReportWithProbe(
        latestReportRaw ?? report?.toJson(),
        networkProbe,
      );

      await store.finishRun(
        runId: runId,
        status: status,
        exitCode: exitCode,
        stdout: stdoutStr.isEmpty ? null : stdoutStr,
        stderr: stderrStr.isEmpty ? null : stderrStr.toString(),
        report: report,
        reportJson: reportJson,
        durationMs: sw.elapsedMilliseconds,
      );

      final finishedRun = await store.getRun(projectId, runId);
      if (finishedRun != null) {
        if (report != null) await _publishShareSnapshot(projectId, finishedRun, triggeredBy);
        await _maybeNotify(projectId, finishedRun);
      }
      return finishedRun ?? {'id': runId, 'status': status};
    } catch (e) {
      sw.stop();
      process?.kill(ProcessSignal.sigterm);
      await store.finishRun(
        runId: runId,
        status: 'failed',
        stderr: '$e',
        durationMs: sw.elapsedMilliseconds,
      );
      final failedRun = await store.getRun(projectId, runId);
      if (failedRun != null) await _maybeNotify(projectId, failedRun);
      rethrow;
    } finally {
      try {
        await tempDir?.delete(recursive: true);
      } catch (_) {}
    }
  }
}
