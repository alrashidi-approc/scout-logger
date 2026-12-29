class HealthCheckStats {
  const HealthCheckStats({
    required this.total,
    required this.completed,
    required this.ok,
    required this.fail,
    this.skipped = 0,
    this.pending = 0,
    this.timeout = 0,
  });

  final int total;
  final int completed;
  final int ok;
  final int fail;
  final int skipped;
  final int pending;
  final int timeout;

  Map<String, dynamic> toJson() => {
        'total': total,
        'completed': completed,
        'ok': ok,
        'fail': fail,
        if (skipped > 0) 'skipped': skipped,
        if (pending > 0) 'pending': pending,
        if (timeout > 0) 'timeout': timeout,
      };

  factory HealthCheckStats.fromJson(Map<String, dynamic> j) => HealthCheckStats(
        total: (j['total'] as num?)?.toInt() ?? 0,
        completed: (j['completed'] as num?)?.toInt() ?? 0,
        ok: (j['ok'] as num?)?.toInt() ?? 0,
        fail: (j['fail'] as num?)?.toInt() ?? 0,
        skipped: (j['skipped'] as num?)?.toInt() ?? 0,
        pending: (j['pending'] as num?)?.toInt() ?? 0,
        timeout: (j['timeout'] as num?)?.toInt() ?? 0,
      );
}

class HealthCheckItem {
  const HealthCheckItem({
    required this.name,
    required this.status,
    this.url,
    this.latencyMs,
    this.detail,
  });

  final String name;
  final String status;
  final String? url;
  final int? latencyMs;
  final String? detail;

  bool get ok => status == 'ok';
  bool get skipped => status == 'skipped';
  bool get timedOut => status == 'timeout';

  Map<String, dynamic> toJson() => {
        'name': name,
        'status': status,
        if (url != null) 'url': url,
        if (latencyMs != null) 'latencyMs': latencyMs,
        if (detail != null) 'detail': detail,
      };

  factory HealthCheckItem.fromJson(Map<String, dynamic> j) => HealthCheckItem(
        name: j['name'] as String? ?? '',
        status: j['status'] as String? ?? 'fail',
        url: j['url'] as String?,
        latencyMs: (j['latencyMs'] as num?)?.toInt(),
        detail: j['detail'] as String?,
      );
}

class HealthCheckReport {
  const HealthCheckReport({
    required this.verdict,
    required this.summary,
    required this.checks,
    this.stats,
    this.current,
    this.timedOutAt,
    this.pending = const [],
    this.wafLearning,
    this.networkProbe,
  });

  final String verdict;
  final String summary;
  final List<HealthCheckItem> checks;
  final HealthCheckStats? stats;
  final String? current;
  final String? timedOutAt;
  final List<String> pending;
  final Map<String, dynamic>? wafLearning;
  final Map<String, dynamic>? networkProbe;

  int get okCount => checks.where((c) => c.ok).length;
  int get failCount => checks.where((c) => c.status == 'fail').length;
  int get timeoutCount => checks.where((c) => c.timedOut).length;

  Map<String, dynamic> toJson() => {
        'verdict': verdict,
        'summary': summary,
        'checks': checks.map((c) => c.toJson()).toList(),
        if (stats != null) 'stats': stats!.toJson(),
        if (current != null) 'current': current,
        if (timedOutAt != null) 'timedOutAt': timedOutAt,
        if (pending.isNotEmpty) 'pending': pending,
        if (wafLearning != null) 'wafLearning': wafLearning,
        if (networkProbe != null) 'networkProbe': networkProbe,
      };

  factory HealthCheckReport.fromJson(Map<String, dynamic> j) => HealthCheckReport(
        verdict: j['verdict'] as String? ?? 'unhealthy',
        summary: j['summary'] as String? ?? '',
        checks: ((j['checks'] as List?) ?? const [])
            .map((e) => HealthCheckItem.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList(),
        stats: j['stats'] is Map ? HealthCheckStats.fromJson(Map<String, dynamic>.from(j['stats'] as Map)) : null,
        current: j['current'] as String?,
        timedOutAt: j['timedOutAt'] as String?,
        pending: ((j['pending'] as List?) ?? const []).map((e) => '$e').toList(),
        wafLearning: j['wafLearning'] is Map
            ? Map<String, dynamic>.from(j['wafLearning'] as Map)
            : null,
        networkProbe: j['networkProbe'] is Map
            ? Map<String, dynamic>.from(j['networkProbe'] as Map)
            : null,
      );
}

class HealthCheckRun {
  const HealthCheckRun({
    required this.id,
    required this.projectId,
    required this.status,
    required this.startedAt,
    this.finishedAt,
    this.exitCode,
    this.stdout,
    this.stderr,
    this.report,
    this.triggeredBy,
    this.durationMs,
  });

  final String id;
  final String projectId;
  final String status;
  final DateTime startedAt;
  final DateTime? finishedAt;
  final int? exitCode;
  final String? stdout;
  final String? stderr;
  final HealthCheckReport? report;
  final String? triggeredBy;
  final int? durationMs;

  Map<String, dynamic> toJson() => {
        'id': id,
        'projectId': projectId,
        'status': status,
        'startedAt': startedAt.toUtc().toIso8601String(),
        if (finishedAt != null) 'finishedAt': finishedAt!.toUtc().toIso8601String(),
        if (exitCode != null) 'exitCode': exitCode,
        if (stdout != null) 'stdout': stdout,
        if (stderr != null) 'stderr': stderr,
        if (report != null) 'report': report!.toJson(),
        if (triggeredBy != null) 'triggeredBy': triggeredBy,
        if (durationMs != null) 'durationMs': durationMs,
      };

  factory HealthCheckRun.fromJson(Map<String, dynamic> j) => HealthCheckRun(
        id: j['id'] as String? ?? '',
        projectId: j['projectId'] as String? ?? '',
        status: j['status'] as String? ?? 'failed',
        startedAt: DateTime.tryParse(j['startedAt'] as String? ?? '')?.toUtc() ?? DateTime.now().toUtc(),
        finishedAt: DateTime.tryParse(j['finishedAt'] as String? ?? '')?.toUtc(),
        exitCode: (j['exitCode'] as num?)?.toInt(),
        stdout: j['stdout'] as String?,
        stderr: j['stderr'] as String?,
        report: j['report'] is Map ? HealthCheckReport.fromJson(Map<String, dynamic>.from(j['report'] as Map)) : null,
        triggeredBy: j['triggeredBy'] as String?,
        durationMs: (j['durationMs'] as num?)?.toInt(),
      );
}

/// Light automatic reachability check (not the full health script).
const kUptimeMonitorIntervalMinutes = 10;
const kDefaultUptimeMonitorEnabled = false;

/// After a first failed probe, wait this long and probe again before treating as down.
const kUptimeConfirmRetry1Minutes = 2;

/// After the first confirm retry still fails, wait this long and probe once more.
const kUptimeConfirmRetry2Minutes = 4;

/// How long probe samples are retained for history / share reports.
const kUptimeProbeRetentionDays = 30;

/// Default window for uptime history UI and share links.
const kUptimeHistoryDefaultDays = 7;

/// Employee-traffic window used when a host is Expected (region).
const kUptimeDeviceWindowMinutes = 10;

/// Minimum 5XX / no-response calls before a geo-restricted host can go DOWN.
const kUptimeDeviceMinServerFails = 10;

/// Minimum distinct installs on those failures (avoids one bad phone).
const kUptimeDeviceMinFailDevices = 2;

bool _isHttpUrl(String raw) {
  final u = raw.trim();
  if (u.isEmpty) return false;
  final uri = Uri.tryParse(u);
  return uri != null && (uri.scheme == 'http' || uri.scheme == 'https') && uri.host.isNotEmpty;
}

const kUptimeReachabilityPublic = 'public';
const kUptimeReachabilityGeoRestricted = 'geo_restricted';
const kUptimeReachabilityDisabled = 'disabled';
const kUptimeStatusProbeUnreachable = 'probe_unreachable';
const kUptimeProbeUnreachableLabel = 'Expected (region)';
const kUptimeHomeBadgeAllUp = 'All up';
const kUptimeHomeBadgeDown = 'Down';
const kUptimeHomeBadgeExpected = 'Expected';

String parseUptimeReachability(Object? raw) {
  final v = raw?.toString().trim().toLowerCase() ?? '';
  if (v == kUptimeReachabilityGeoRestricted || v == kUptimeReachabilityDisabled) return v;
  return kUptimeReachabilityPublic;
}

bool probeUnreachableFromHere(String? status, String? detail) {
  if (status == 'timeout') return true;
  final d = (detail ?? '').toLowerCase();
  return d.contains('connection refused') ||
      d.contains('connection timed out') ||
      d.contains('timed out') ||
      d.contains('timeoutexception') ||
      d.contains('network is unreachable');
}

/// Keep DOWN when the probe cannot reach a host that devices also cannot reach.
String uptimeRegionAwareStatus({
  required String? probeStatus,
  required String? probeDetail,
  required String expectedReachability,
  required int deviceSuccessesLastHour,
  required String fallbackStatus,
}) {
  if (expectedReachability == kUptimeReachabilityDisabled) return 'disabled';
  if (expectedReachability == kUptimeReachabilityGeoRestricted) {
    return kUptimeStatusProbeUnreachable;
  }
  if (!probeUnreachableFromHere(probeStatus, probeDetail)) return fallbackStatus;
  if (deviceSuccessesLastHour > 0) return kUptimeStatusProbeUnreachable;
  return fallbackStatus;
}

String uptimeStatusLabel(String status) => switch (status) {
      'ok' => 'OK',
      'down' => 'DOWN',
      'confirming' => 'CONFIRMING',
      'disabled' => 'DISABLED',
      kUptimeStatusProbeUnreachable => kUptimeProbeUnreachableLabel,
      _ => status.toUpperCase(),
    };

bool uptimeStatusIsExpected(String? status, {String? expectedReachability}) {
  if (status == kUptimeStatusProbeUnreachable) return true;
  return parseUptimeReachability(expectedReachability) == kUptimeReachabilityGeoRestricted &&
      status != 'down' &&
      status != 'confirming';
}

/// Snapshot of employee calls to one host in [kUptimeDeviceWindowMinutes].
class UptimeDeviceSnapshot {
  const UptimeDeviceSnapshot({
    this.successes = 0,
    this.serverFails = 0,
    this.failDevices = 0,
  });

  final int successes;
  final int serverFails;
  final int failDevices;

  String get detail =>
      'Devices: $serverFails server failures · $successes successes · $failDevices devices';
}

/// True when employee traffic shows the host is failing for users in-region.
///
/// Successes keep the host up. 4XX is ignored by the caller. No traffic is
/// unknown, not down — overnight silence must not page.
bool uptimeDeviceOutage(UptimeDeviceSnapshot snap) {
  if (snap.successes > 0) return false;
  return snap.serverFails >= kUptimeDeviceMinServerFails &&
      snap.failDevices >= kUptimeDeviceMinFailDevices;
}

/// Overlay device health on a geo-restricted probe result.
///
/// Probe-only failure stays [kUptimeStatusProbeUnreachable]. Device outage
/// uses the same confirming / down path as a public host.
String uptimeGeoRestrictedDeviceStatus({
  required String? previousStatus,
  required UptimeDeviceSnapshot snap,
}) {
  if (!uptimeDeviceOutage(snap)) return kUptimeStatusProbeUnreachable;
  return uptimeStatusAfterProbe(previousStatus: previousStatus, reachable: false);
}

/// Persist geo-restricted when the probe cannot reach a host that devices still can.
UptimeTarget learnUptimeGeoRestricted(UptimeTarget target, {required String status}) {
  if (status != kUptimeStatusProbeUnreachable) return target;
  if (target.expectedReachability == kUptimeReachabilityGeoRestricted ||
      target.expectedReachability == kUptimeReachabilityDisabled) {
    return target;
  }
  return target.copyWith(
    expectedReachability: kUptimeReachabilityGeoRestricted,
    note: (target.note == null || target.note!.isEmpty)
        ? 'Learned: reachable from devices, not from Scout probe region'
        : target.note,
  );
}

/// Home badge from last probe statuses. Null when uptime monitor is off / empty.
({String label, String tone})? uptimeHomeBadge(UptimeMonitorConfig config) {
  if (!config.enabled) return null;
  final targets = config.validTargets.where((t) => !t.isDisabled).toList();
  if (targets.isEmpty) return null;
  if (targets.any((t) => t.lastStatus == 'down')) {
    return (label: kUptimeHomeBadgeDown, tone: 'bad');
  }
  if (targets.any((t) => t.lastStatus == 'confirming')) {
    return (label: kUptimeHomeBadgeDown, tone: 'watch');
  }
  if (targets.any((t) => uptimeStatusIsExpected(t.lastStatus, expectedReachability: t.expectedReachability))) {
    return (label: kUptimeHomeBadgeExpected, tone: 'ok');
  }
  if (targets.every((t) => t.lastStatus == null || t.lastStatus == 'ok' || t.lastStatus == 'disabled')) {
    return (label: kUptimeHomeBadgeAllUp, tone: 'ok');
  }
  return (label: kUptimeHomeBadgeAllUp, tone: 'ok');
}

/// One watched server URL + last probe result.
class UptimeTarget {
  const UptimeTarget({
    required this.url,
    this.lastStatus,
    this.lastCheckedAt,
    this.lastLatencyMs,
    this.lastDetail,
    this.expectedReachability = kUptimeReachabilityPublic,
    this.note,
  });

  final String url;
  final String? lastStatus;
  final DateTime? lastCheckedAt;
  final int? lastLatencyMs;
  final String? lastDetail;
  final String expectedReachability;
  final String? note;

  bool get isValid => _isHttpUrl(url);
  bool get isDisabled => expectedReachability == kUptimeReachabilityDisabled;

  factory UptimeTarget.fromJson(Map<String, dynamic> json) => UptimeTarget(
        url: json['url']?.toString().trim() ?? '',
        lastStatus: json['lastStatus']?.toString(),
        lastCheckedAt: DateTime.tryParse(json['lastCheckedAt']?.toString() ?? '')?.toUtc(),
        lastLatencyMs: (json['lastLatencyMs'] as num?)?.toInt(),
        lastDetail: json['lastDetail']?.toString(),
        expectedReachability: parseUptimeReachability(json['expectedReachability']),
        note: json['note']?.toString(),
      );

  Map<String, dynamic> toJson() => {
        'url': url,
        'expectedReachability': expectedReachability,
        if (note != null && note!.isNotEmpty) 'note': note,
        if (lastStatus != null) 'lastStatus': lastStatus,
        if (lastCheckedAt != null) 'lastCheckedAt': lastCheckedAt!.toUtc().toIso8601String(),
        if (lastLatencyMs != null) 'lastLatencyMs': lastLatencyMs,
        if (lastDetail != null) 'lastDetail': lastDetail,
      };

  UptimeTarget copyWith({
    String? url,
    String? lastStatus,
    DateTime? lastCheckedAt,
    int? lastLatencyMs,
    String? lastDetail,
    String? expectedReachability,
    String? note,
  }) =>
      UptimeTarget(
        url: url ?? this.url,
        lastStatus: lastStatus ?? this.lastStatus,
        lastCheckedAt: lastCheckedAt ?? this.lastCheckedAt,
        lastLatencyMs: lastLatencyMs ?? this.lastLatencyMs,
        lastDetail: lastDetail ?? this.lastDetail,
        expectedReachability: expectedReachability ?? this.expectedReachability,
        note: note ?? this.note,
      );
}

class UptimeMonitorConfig {
  const UptimeMonitorConfig({
    this.enabled = kDefaultUptimeMonitorEnabled,
    this.targets = const [],
  });

  final bool enabled;
  final List<UptimeTarget> targets;

  /// Valid http(s) targets only.
  List<UptimeTarget> get validTargets => targets.where((t) => t.isValid).toList();

  bool get hasUrl => validTargets.isNotEmpty;

  /// Convenience for single-URL UIs / legacy callers.
  String get url => validTargets.isEmpty ? '' : validTargets.first.url;

  /// Newline-separated URLs for a simple textarea.
  String get urlsText => targets.map((t) => t.url).where((u) => u.trim().isNotEmpty).join('\n');

  factory UptimeMonitorConfig.fromJson(Map<String, dynamic>? json) {
    if (json == null || json.isEmpty) return const UptimeMonitorConfig();
    final enabled = json['enabled'] == true;
    final rawTargets = json['targets'];
    if (rawTargets is List && rawTargets.isNotEmpty) {
      final targets = rawTargets
          .whereType<Map>()
          .map((e) => UptimeTarget.fromJson(Map<String, dynamic>.from(e)))
          .where((t) => t.url.isNotEmpty)
          .toList();
      return UptimeMonitorConfig(enabled: enabled, targets: targets);
    }
    // Legacy single-url shape.
    final legacyUrl = json['url']?.toString().trim() ?? '';
    if (legacyUrl.isEmpty) return UptimeMonitorConfig(enabled: enabled);
    return UptimeMonitorConfig(
      enabled: enabled,
      targets: [
        UptimeTarget(
          url: legacyUrl,
          lastStatus: json['lastStatus']?.toString(),
          lastCheckedAt: DateTime.tryParse(json['lastCheckedAt']?.toString() ?? '')?.toUtc(),
          lastLatencyMs: (json['lastLatencyMs'] as num?)?.toInt(),
          lastDetail: json['lastDetail']?.toString(),
          expectedReachability: parseUptimeReachability(json['expectedReachability']),
          note: json['note']?.toString(),
        ),
      ],
    );
  }

  /// Build from enable flag + newline / comma separated URL text (keeps prior results when URL matches).
  factory UptimeMonitorConfig.fromUrlsText({
    required bool enabled,
    required String text,
    List<UptimeTarget> previous = const [],
  }) {
    final prevByUrl = {for (final t in previous) t.url.trim(): t};
    final seen = <String>{};
    final targets = <UptimeTarget>[];
    for (final line in text.split(RegExp(r'[\n,]+'))) {
      final u = line.trim();
      if (u.isEmpty || !seen.add(u)) continue;
      final prev = prevByUrl[u];
      targets.add(prev?.copyWith(url: u) ?? UptimeTarget(url: u));
    }
    return UptimeMonitorConfig(enabled: enabled, targets: targets);
  }

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'targets': targets.map((t) => t.toJson()).toList(),
      };

  UptimeMonitorConfig copyWith({
    bool? enabled,
    List<UptimeTarget>? targets,
  }) =>
      UptimeMonitorConfig(
        enabled: enabled ?? this.enabled,
        targets: targets ?? this.targets,
      );
}

/// True when we should page: confirmed down (not the first flap / confirming).
///
/// Flow: ok|null → confirming (no alert) → down (alert once) → down (no repeat).
bool uptimeShouldAlert({required String? previousStatus, required String newStatus}) {
  if (newStatus != 'down') return false;
  return previousStatus != 'down';
}

/// Whether this probe result should start the 2m + 4m confirm sequence.
bool uptimeShouldStartConfirm({
  required String? previousStatus,
  required bool reachable,
  required bool confirmInFlight,
  bool allowFromExpected = false,
}) {
  if (reachable || confirmInFlight) return false;
  // Already in a confirmed outage — periodic checks stay quiet.
  if (previousStatus == 'down' || previousStatus == 'disabled') return false;
  if (previousStatus == kUptimeStatusProbeUnreachable && !allowFromExpected) {
    return false;
  }
  // First failure (ok/null), or stranded `confirming` after a process restart.
  return true;
}

/// Status to persist after a single probe (before / outside confirm completion).
String uptimeStatusAfterProbe({
  required String? previousStatus,
  required bool reachable,
}) {
  if (reachable) return 'ok';
  if (previousStatus == 'down') return 'down';
  return 'confirming';
}

/// One stored light-uptime sample (cron or confirm retry).
class UptimeProbeSample {
  const UptimeProbeSample({
    required this.url,
    required this.status,
    required this.checkedAt,
    this.latencyMs,
    this.detail,
    this.id,
  });

  final String? id;
  final String url;
  final String status;
  final DateTime checkedAt;
  final int? latencyMs;
  final String? detail;

  bool get isOk => status == 'ok';
  bool get isUnavailable => status == 'down' || status == 'confirming';

  factory UptimeProbeSample.fromJson(Map<String, dynamic> json) => UptimeProbeSample(
        id: json['id']?.toString(),
        url: json['url']?.toString() ?? '',
        status: json['status']?.toString() ?? '',
        checkedAt: DateTime.tryParse(json['checkedAt']?.toString() ?? '')?.toUtc() ??
            DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
        latencyMs: (json['latencyMs'] as num?)?.toInt(),
        detail: json['detail']?.toString(),
      );

  Map<String, dynamic> toJson() => {
        if (id != null) 'id': id,
        'url': url,
        'status': status,
        'checkedAt': checkedAt.toUtc().toIso8601String(),
        if (latencyMs != null) 'latencyMs': latencyMs,
        if (detail != null) 'detail': detail,
      };
}

/// Continuous unavailable window derived from probe samples.
class UptimeOutage {
  const UptimeOutage({
    required this.url,
    required this.startedAt,
    this.endedAt,
    this.probeCount = 1,
    this.lastDetail,
    this.lastStatus,
  });

  final String url;
  final DateTime startedAt;
  final DateTime? endedAt;
  final int probeCount;
  final String? lastDetail;
  final String? lastStatus;

  bool get ongoing => endedAt == null;

  Duration duration({DateTime? now}) =>
      (endedAt ?? now ?? DateTime.now().toUtc()).difference(startedAt);

  factory UptimeOutage.fromJson(Map<String, dynamic> json) => UptimeOutage(
        url: json['url']?.toString() ?? '',
        startedAt: DateTime.tryParse(json['startedAt']?.toString() ?? '')?.toUtc() ??
            DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
        endedAt: DateTime.tryParse(json['endedAt']?.toString() ?? '')?.toUtc(),
        probeCount: (json['probeCount'] as num?)?.toInt() ?? 1,
        lastDetail: json['lastDetail']?.toString(),
        lastStatus: json['lastStatus']?.toString(),
      );

  Map<String, dynamic> toJson() => {
        'url': url,
        'startedAt': startedAt.toUtc().toIso8601String(),
        if (endedAt != null) 'endedAt': endedAt!.toUtc().toIso8601String(),
        'probeCount': probeCount,
        'ongoing': ongoing,
        'durationMs': duration().inMilliseconds,
        if (lastDetail != null) 'lastDetail': lastDetail,
        if (lastStatus != null) 'lastStatus': lastStatus,
      };
}

/// Collapse probe samples into per-URL outage windows (confirming + down = unavailable).
List<UptimeOutage> collapseUptimeOutages(List<UptimeProbeSample> samples) {
  final byUrl = <String, List<UptimeProbeSample>>{};
  for (final s in samples) {
    if (s.url.isEmpty) continue;
    (byUrl[s.url] ??= []).add(s);
  }

  final out = <UptimeOutage>[];
  for (final entry in byUrl.entries) {
    final list = List<UptimeProbeSample>.from(entry.value)
      ..sort((a, b) => a.checkedAt.compareTo(b.checkedAt));

    DateTime? start;
    var count = 0;
    String? detail;
    String? status;

    void close(DateTime end) {
      if (start == null) return;
      out.add(UptimeOutage(
        url: entry.key,
        startedAt: start!,
        endedAt: end,
        probeCount: count,
        lastDetail: detail,
        lastStatus: status,
      ));
      start = null;
      count = 0;
      detail = null;
      status = null;
    }

    for (final s in list) {
      if (s.isUnavailable) {
        start ??= s.checkedAt;
        count++;
        detail = s.detail ?? detail;
        status = s.status;
      } else if (start != null) {
        close(s.checkedAt);
      }
    }
    if (start != null) {
      out.add(UptimeOutage(
        url: entry.key,
        startedAt: start!,
        endedAt: null,
        probeCount: count,
        lastDetail: detail,
        lastStatus: status,
      ));
    }
  }

  out.sort((a, b) => b.startedAt.compareTo(a.startedAt));
  return out;
}

/// Summary stats for a history window.
Map<String, dynamic> uptimeHistoryStats({
  required List<UptimeProbeSample> samples,
  required List<UptimeOutage> outages,
  required int days,
  DateTime? now,
}) {
  final n = now ?? DateTime.now().toUtc();
  final windowStart = n.subtract(Duration(days: days));
  final windowMs = n.difference(windowStart).inMilliseconds;
  var downMs = 0;
  for (final o in outages) {
    final start = o.startedAt.isBefore(windowStart) ? windowStart : o.startedAt;
    final end = o.endedAt ?? n;
    if (end.isBefore(windowStart)) continue;
    final ms = end.difference(start).inMilliseconds;
    if (ms > 0) downMs += ms;
  }
  final uptimePct = windowMs <= 0
      ? 100.0
      : (((windowMs - downMs).clamp(0, windowMs) / windowMs) * 1000).round() / 10;
  return {
    'days': days,
    'sampleCount': samples.length,
    'outageCount': outages.length,
    'downMs': downMs,
    'uptimePercent': uptimePct,
  };
}
