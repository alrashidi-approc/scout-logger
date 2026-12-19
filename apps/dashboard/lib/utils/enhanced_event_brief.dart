import 'event_view.dart';
import 'smart_issue_summary.dart';

/// Plain-language brief for the Enhanced Details page — scannable verdict,
/// evidence that matters, and next checks. Does not invent root causes.
class EnhancedEventBrief {
  const EnhancedEventBrief({
    required this.verdict,
    required this.whatFailed,
    required this.evidence,
    required this.timeline,
    required this.nextChecks,
    required this.meta,
    this.caveat,
  });

  /// One-sentence problem statement.
  final String verdict;

  /// What we can say is not proven yet.
  final String? caveat;

  /// Stack / operation / area facts.
  final List<EnhancedFact> whatFailed;

  /// High-signal payload flags and environment.
  final List<EnhancedFact> evidence;

  /// Condensed session story.
  final List<EnhancedTimelineBeat> timeline;

  final List<String> nextChecks;
  final List<String> meta;

  static EnhancedEventBrief fromEvent(EventView v) {
    final smart = SmartIssueSummary.fromEvent(v);
    final ctx = v.context;
    final custom = v.custom;
    final merged = <String, String>{};
    void put(Map<String, dynamic> src) {
      for (final e in src.entries) {
        final key = e.key.toString();
        final val = _display(e.value);
        if (val == null) continue;
        merged.putIfAbsent(key, () => val);
      }
    }

    put(ctx);
    put(custom);

    final area = merged['area'] ?? merged['fingerprint'];
    final operation = merged['operation'] ?? v.diagnosisOperation;
    final hangSec = merged['hang_timeout_sec'];
    final isHang = _isHang(v, area);
    final stuckMs = _intOf(v.screen['currentScreenMs']);

    final verdict = _verdict(
      v,
      smart: smart,
      isHang: isHang,
      operation: operation,
      hangSec: hangSec,
      stuckMs: stuckMs,
    );

    final caveat = _caveat(v, merged, isHang: isHang);

    final whatFailed = <EnhancedFact>[
      if (operation != null) EnhancedFact('Operation', operation),
      if (area != null) EnhancedFact('Area', area),
      if (hangSec != null) EnhancedFact('Hang timeout', '${hangSec}s'),
      if (v.route != '—') EnhancedFact('Screen', v.route),
      if (stuckMs != null && stuckMs > 0)
        EnhancedFact('Time on screen', _fmtDuration(stuckMs)),
      if (v.category.isNotEmpty) EnhancedFact('Category', v.category),
      ..._stackFacts(v.stack),
    ];

    final evidence = <EnhancedFact>[
      ..._identityFacts(merged),
      ..._attestationFacts(merged),
      ..._securityFacts(merged),
      if (v.appVersionLabel != '—') EnhancedFact('App', v.appVersionLabel),
      if (v.platform != '—') EnhancedFact('Platform', v.platform),
      if (v.deviceName != '—') EnhancedFact('Device', v.deviceName),
      if (v.environment != '—') EnhancedFact('Environment', v.environment),
      if (v.userId != '—') EnhancedFact('User', v.userIdMasked),
      if (v.country != '—') EnhancedFact('Location', v.locationLabel),
      if (v.issue != null) ...[
        EnhancedFact(
          'Issue events',
          '${v.issue!['eventCount'] ?? '—'}',
        ),
        if (str(v.issue!['status']) != null)
          EnhancedFact('Issue status', str(v.issue!['status'])!),
      ],
      ..._networkEvidence(v),
    ];

    final timeline = _timeline(v);
    final next = _nextChecks(v, smart, merged, isHang: isHang);

    final meta = <String>[
      if (v.type.isNotEmpty) v.type,
      if (v.level.isNotEmpty) v.level,
      ...smart.meta.take(4),
    ];

    return EnhancedEventBrief(
      verdict: verdict,
      caveat: caveat,
      whatFailed: whatFailed,
      evidence: _dedupeFacts(evidence),
      timeline: timeline,
      nextChecks: next,
      meta: meta,
    );
  }

  static String _verdict(
    EventView v, {
    required SmartSummary smart,
    required bool isHang,
    required String? operation,
    required String? hangSec,
    required int? stuckMs,
  }) {
    if (v.hasDiagnosis && v.diagnosisSummary.isNotEmpty) {
      return v.diagnosisSummary;
    }
    if (isHang) {
      final where = operation ?? (v.route != '—' ? v.route : 'a long-running task');
      final timeout = hangSec ?? '60';
      final stuck = stuckMs != null && stuckMs > 60000
          ? ' User stayed on ${v.route} for ${_fmtDuration(stuckMs)}.'
          : '';
      return 'App hang: `$where` never finished within ${timeout}s.$stuck';
    }
    if (smart.why.isNotEmpty && smart.why != 'unknown') {
      return smart.why;
    }
    return v.message;
  }

  static String? _caveat(
    EventView v,
    Map<String, String> merged, {
    required bool isHang,
  }) {
    if (v.hasDiagnosis) return null;
    final attestOn = _truthy(merged['ds_attestation_enabled']);
    final hwEmpty = _empty(merged['ds_hw_attested']) && _empty(merged['ds_attest_level']);
    if (isHang && attestOn && hwEmpty) {
      return 'Attestation looks incomplete in the payload — that is a symptom, '
          'not proof the device requires a specific attestation type.';
    }
    if (isHang) {
      return 'Timeout means a Future never completed — not which await is stuck. '
          'Check the first frames and missing network steps.';
    }
    return null;
  }

  static bool _isHang(EventView v, String? area) {
    final msg = v.message.toLowerCase();
    return (area?.toLowerCase() == 'app_hang') ||
        msg.contains('timeoutexception') ||
        msg.contains('future not completed') ||
        (v.context['hang_timeout_sec'] != null);
  }

  static List<EnhancedFact> _stackFacts(String stack) {
    if (stack.trim().isEmpty) return const [];
    final frames = stack
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .where((l) => !l.contains('dart:async/'))
        .where((l) => !l.contains('<asynchronous suspension>'))
        .take(4)
        .toList();
    if (frames.isEmpty) return const [];
    return [
      for (var i = 0; i < frames.length; i++)
        EnhancedFact(i == 0 ? 'Stack' : 'Stack #$i', _shortFrame(frames[i])),
    ];
  }

  static String _shortFrame(String frame) {
    final pkg = RegExp(r'package:([^\s]+)').firstMatch(frame);
    if (pkg != null) return pkg.group(1)!;
    return frame.length > 96 ? '${frame.substring(0, 93)}…' : frame;
  }

  static List<EnhancedFact> _identityFacts(Map<String, String> m) {
    const keys = [
      'ds_device_ok',
      'ds_guest_ok',
      'ds_device_cred_set',
      'ds_guest_cred_set',
      'ds_device_uuid_set',
      'ds_identity_state',
      'ds_has_hw_key',
    ];
    final out = <EnhancedFact>[];
    for (final k in keys) {
      if (!m.containsKey(k)) continue;
      final v = m[k];
      out.add(EnhancedFact(_label(k), _empty(v) ? '(empty)' : v!));
    }
    return out;
  }

  static List<EnhancedFact> _attestationFacts(Map<String, String> m) {
    const keys = [
      'ds_attestation_enabled',
      'ds_hw_attested',
      'ds_attest_level',
    ];
    return [
      for (final k in keys)
        if (m.containsKey(k))
          EnhancedFact(_label(k), _empty(m[k]) ? '(empty)' : m[k]!),
    ];
  }

  static List<EnhancedFact> _securityFacts(Map<String, String> m) {
    const keys = [
      'sec_rooted',
      'sec_emulator',
      'sec_blocked',
      'sec_hooked',
      'sec_vpn',
      'sec_secure',
      'sec_source',
    ];
    final dirty = keys.where((k) {
      final v = m[k];
      if (v == null) return false;
      if (k == 'sec_secure' || k == 'sec_source') return false;
      return _truthy(v);
    }).toList();
    if (dirty.isEmpty) {
      final secure = m['sec_secure'];
      if (secure != null) {
        return [EnhancedFact('Security', _truthy(secure) ? 'clean' : 'not secure')];
      }
      return const [];
    }
    return [for (final k in dirty) EnhancedFact(_label(k), m[k]!)];
  }

  static List<EnhancedFact> _networkEvidence(EventView v) {
    final crumbs = v.breadcrumbs;
    final nets = crumbs
        .where((c) => (str(c['type']) ?? '').toLowerCase() == 'network')
        .toList();
    if (nets.isEmpty && v.network.isEmpty) {
      return [
        const EnhancedFact(
          'Network trail',
          'No network calls in breadcrumbs for this hang window',
        ),
      ];
    }
    final facts = <EnhancedFact>[];
    for (final n in nets.take(3)) {
      final label = str(n['label']) ?? str(n['message']) ?? 'network';
      final status = str(n['statusCode']);
      facts.add(EnhancedFact(
        'Network',
        status != null ? '$label ($status)' : label,
      ));
    }
    return facts;
  }

  static List<EnhancedTimelineBeat> _timeline(EventView v) {
    final raw = <EnhancedTimelineBeat>[];
    for (final c in v.breadcrumbs) {
      final at = str(c['timestamp']) ?? str(c['at']);
      final label = str(c['label']) ?? str(c['message']) ?? str(c['name']) ?? 'step';
      final type = (str(c['type']) ?? str(c['category']) ?? 'log').toLowerCase();
      final level = (str(c['level']) ?? '').toLowerCase();
      final isError = type == 'error' || level == 'error' || type == 'crashing';
      final keep = isError ||
          type == 'network' ||
          type == 'navigation' ||
          type == 'lifecycle' ||
          label.toLowerCase().contains('bootstrap') ||
          label.toLowerCase().contains('stuck');
      if (!keep) continue;
      raw.add(EnhancedTimelineBeat(
        at: at,
        label: label.length > 120 ? '${label.substring(0, 117)}…' : label,
        kind: isError
            ? EnhancedBeatKind.error
            : type == 'network'
                ? EnhancedBeatKind.network
                : type == 'navigation'
                    ? EnhancedBeatKind.nav
                    : EnhancedBeatKind.info,
      ));
    }

    // Collapse repeated identical timeout errors after the first two.
    final out = <EnhancedTimelineBeat>[];
    var timeoutDupes = 0;
    for (final b in raw) {
      final isTimeout = b.label.toLowerCase().contains('timeoutexception');
      if (isTimeout) {
        timeoutDupes++;
        if (timeoutDupes > 2) continue;
      }
      out.add(b);
      if (out.length >= 14) break;
    }
    return out;
  }

  static List<String> _nextChecks(
    EventView v,
    SmartSummary smart,
    Map<String, String> merged, {
    required bool isHang,
  }) {
    if (v.diagnosisNextSteps.isNotEmpty) {
      return v.diagnosisNextSteps.take(4).toList();
    }
    final next = <String>[];
    if (smart.next.isNotEmpty) {
      next.addAll(smart.next.take(2));
    }
    if (isHang) {
      final op = merged['operation'];
      next.add(
        op != null
            ? 'Find what `$op` awaits and add a per-step timeout + fail-open UI.'
            : 'Find the Future wrapped by the hang guard and add a per-step timeout.',
      );
      if (_truthy(merged['ds_attestation_enabled']) &&
          (_empty(merged['ds_hw_attested']) || _empty(merged['ds_attest_level']))) {
        next.add(
          'Log each attestation / identity step so the next event shows which await never completed.',
        );
      }
      if (v.route != '—' && v.route.contains('splash')) {
        next.add('Exit splash on hang — show retry / error instead of an infinite loader.');
      }
    }
    if (next.isEmpty) {
      next.add('Open Raw JSON and compare context + custom flags with a healthy session.');
    }
    // de-dupe while preserving order
    final seen = <String>{};
    return [
      for (final n in next)
        if (seen.add(n)) n,
    ].take(4).toList();
  }

  static List<EnhancedFact> _dedupeFacts(List<EnhancedFact> facts) {
    final seen = <String>{};
    return [
      for (final f in facts)
        if (seen.add('${f.label}|${f.value}')) f,
    ];
  }

  static String _label(String key) {
    const map = {
      'ds_device_ok': 'Device identity OK',
      'ds_guest_ok': 'Guest identity OK',
      'ds_device_cred_set': 'Device creds set',
      'ds_guest_cred_set': 'Guest creds set',
      'ds_device_uuid_set': 'Device UUID set',
      'ds_identity_state': 'Identity state',
      'ds_has_hw_key': 'Has HW key',
      'ds_attestation_enabled': 'Attestation enabled',
      'ds_hw_attested': 'HW attested',
      'ds_attest_level': 'Attest level',
      'sec_rooted': 'Rooted',
      'sec_emulator': 'Emulator',
      'sec_blocked': 'Blocked',
      'sec_hooked': 'Hooked',
      'sec_vpn': 'VPN',
      'sec_secure': 'Secure',
      'sec_source': 'Security source',
    };
    return map[key] ?? key;
  }

  static String? _display(dynamic v) {
    if (v == null) return null;
    final s = v.toString().trim();
    if (s.isEmpty || s == '[Redacted]') return s.isEmpty ? '' : s;
    return s;
  }

  static bool _empty(String? v) => v == null || v.trim().isEmpty || v == '(empty)';

  static bool _truthy(String? v) {
    if (v == null) return false;
    final s = v.trim().toLowerCase();
    return s == 'true' || s == '1' || s == 'yes';
  }

  static int? _intOf(dynamic v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    return int.tryParse(v?.toString() ?? '');
  }

  static String _fmtDuration(int ms) {
    if (ms < 1000) return '${ms}ms';
    final sec = ms ~/ 1000;
    if (sec < 60) return '${sec}s';
    final min = sec ~/ 60;
    final rem = sec % 60;
    return rem == 0 ? '${min}m' : '${min}m ${rem}s';
  }
}

class EnhancedFact {
  const EnhancedFact(this.label, this.value);

  final String label;
  final String value;
}

enum EnhancedBeatKind { error, network, nav, info }

class EnhancedTimelineBeat {
  const EnhancedTimelineBeat({
    required this.label,
    required this.kind,
    this.at,
  });

  final String? at;
  final String label;
  final EnhancedBeatKind kind;
}
