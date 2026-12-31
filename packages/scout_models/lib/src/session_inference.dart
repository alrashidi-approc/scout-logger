import 'dart:convert';

import 'expected_network.dart';
import 'friction.dart' show isUnnamedScreenRoute;
import 'network_failure.dart';
import 'network_fault.dart';
import 'screen_key.dart';

class InferenceThresholds {
  const InferenceThresholds({
    this.inactivityGap = const Duration(minutes: 30),
    this.bounceWindow = const Duration(seconds: 20),
    this.repeatRequestWindow = const Duration(seconds: 20),
    this.repeatActionWindow = const Duration(seconds: 10),
    this.stuckMs = 10000,
    this.leaveSec = 30,
    this.emptyBytes = 20,
    this.stuckMarkers = const ['ui_stuck_loading'],
    this.slowThresholdMs,
  });

  final Duration inactivityGap;
  final Duration bounceWindow;
  final Duration repeatRequestWindow;
  final Duration repeatActionWindow;
  final int stuckMs;
  final int leaveSec;
  final int emptyBytes;
  final List<String> stuckMarkers;
  final int? slowThresholdMs;
}

class LearnedFlow {
  const LearnedFlow({
    required this.flowId,
    required this.path,
    required this.completionScreens,
    this.support = 0,
    this.sessions = 0,
  });

  final String flowId;
  final List<String> path;
  final List<String> completionScreens;
  final double support;
  final int sessions;
}

class InferredStep {
  const InferredStep({
    required this.type,
    required this.at,
    this.screen,
    this.method,
    this.route,
    this.inferred = true,
    this.confidence = 'high',
    this.offline = false,
    this.payloadKind,
    this.finalEnd = false,
    this.navigationType,
    this.status,
  });

  final String type;
  final DateTime at;
  final String? screen;
  final String? method;
  final String? route;
  final bool inferred;
  final String confidence;
  final bool offline;
  final String? payloadKind;
  final bool finalEnd;
  final String? navigationType;
  final int? status;
}

/// Derived session steps from stored events. Never written back as events.
List<InferredStep> inferSessionSteps({
  required List<Map<String, dynamic>> events,
  String? endedAt,
  InferenceThresholds thresholds = const InferenceThresholds(),
  List<String> criticalScreens = const [],
  List<LearnedFlow> flows = const [],
  DateTime? now,
  List<ExpectedNetworkResponse> expected = const [],
  Set<String> ignoredEndpoints = const {},
  Set<int> ignoredStatusCodes = const {},
  Map<int, NetworkFaultClass> faultOverrides = const {},
}) {
  final clock = (now ?? DateTime.now()).toUtc();
  final live = [
    for (final e in events)
      if (!_heartbeat(e)) e,
  ]..sort((a, b) => _at(a).compareTo(_at(b)));

  final views = <InferredStep>[];
  final crumbs = <Map<String, dynamic>>[];
  for (final e in live) {
    final p = _payload(e);
    final trail = p['screenTrail'];
    if (trail is List) {
      for (final raw in trail) {
        if (raw is! Map) continue;
        final step = Map<String, dynamic>.from(raw);
        final at = DateTime.tryParse('${step['at'] ?? ''}')?.toUtc() ?? _at(e);
        final rawScreen = _stepRoute(step);
        if (isUnnamedScreenRoute(rawScreen)) continue;
        final screen = normalizeScreenKey(rawScreen);
        if (screen.isEmpty || isUnnamedScreenRoute(screen)) continue;
        views.add(InferredStep(
          type: 'screen_view',
          at: at,
          screen: screen,
          inferred: false,
          navigationType: step['navigationType']?.toString(),
        ));
      }
    }
    final bc = p['breadcrumbs'];
    if (bc is List) {
      for (final raw in bc) {
        if (raw is Map) crumbs.add(Map<String, dynamic>.from(raw));
      }
    }
    final rawScreen = _screenOf(e);
    if (!isUnnamedScreenRoute(rawScreen)) {
      final screen = normalizeScreenKey(rawScreen);
      if (screen.isNotEmpty && !isUnnamedScreenRoute(screen) && _type(e) != 'session') {
        views.add(InferredStep(type: 'screen_view', at: _at(e), screen: screen, inferred: false));
      }
    }
  }

  final dedupedViews = <InferredStep>[];
  final seenNav = <String>{};
  for (final v in views..sort((a, b) => a.at.compareTo(b.at))) {
    final key = '${v.screen}|${v.at.toIso8601String()}|${v.navigationType ?? ''}';
    if (!seenNav.add(key)) continue;
    if (dedupedViews.isNotEmpty &&
        dedupedViews.last.screen == v.screen &&
        v.at.difference(dedupedViews.last.at).inMilliseconds.abs() < 50) {
      continue;
    }
    dedupedViews.add(v);
  }

  final out = <InferredStep>[...dedupedViews];
  var offline = false;
  for (final c in crumbs) {
    final msg = '${c['message'] ?? c['name'] ?? ''}'.toLowerCase();
    if (msg.contains('went offline')) offline = true;
    if (msg.contains('back online')) offline = false;
  }

  bool skipNet(Map<String, dynamic> e) {
    final n = _network(e);
    final status = int.tryParse('${n['statusCode'] ?? ''}');
    return isExpectedByProject(
      rules: expected,
      ignoredEndpoints: ignoredEndpoints,
      ignoredStatusCodes: ignoredStatusCodes,
      faultOverrides: faultOverrides,
      method: n['method']?.toString(),
      url: '${n['url'] ?? n['path'] ?? ''}',
      storedRoute: e['route']?.toString(),
      status: status,
      failureKind: inferNetworkFailureKind(n),
      errorType: n['errorType']?.toString(),
      error: n['error']?.toString(),
      hasResponse: n['hasResponse'] == true || status != null,
    );
  }

  String netRoute(Map<String, dynamic> e) {
    final n = _network(e);
    return canonicalNetworkRoute(url: '${n['url'] ?? n['path'] ?? ''}', storedRoute: e['route']?.toString());
  }

  String? namedScreen(Map<String, dynamic> e) {
    final raw = _screenOf(e);
    if (isUnnamedScreenRoute(raw)) return null;
    final key = normalizeScreenKey(raw);
    return key.isEmpty || isUnnamedScreenRoute(key) ? null : key;
  }

  // Repeat requests: skip a call when that call is expected by its own status.
  final nets = [
    for (final e in live)
      if (_type(e) == 'network') e,
  ];
  for (var i = 0; i < nets.length; i++) {
    final n0 = _network(nets[i]);
    final key = '${(n0['method'] ?? 'GET').toString().toUpperCase()} ${netRoute(nets[i])}';
    if (key.trim().endsWith(' ')) continue;
    final burst = <Map<String, dynamic>>[nets[i]];
    for (var j = i + 1; j < nets.length; j++) {
      if (_at(nets[j]).difference(_at(nets[i])) > thresholds.repeatRequestWindow) break;
      final n = _network(nets[j]);
      final k = '${(n['method'] ?? 'GET').toString().toUpperCase()} ${netRoute(nets[j])}';
      if (k == key) burst.add(nets[j]);
    }
    final remaining = [for (final e in burst) if (!skipNet(e)) e];
    if (remaining.length >= 3) {
      final first = remaining.first;
      final nFirst = _network(first);
      out.add(InferredStep(
        type: 'repeat_request',
        at: _at(first),
        method: (nFirst['method'] ?? 'GET').toString().toUpperCase(),
        route: netRoute(first),
        screen: namedScreen(first),
        status: int.tryParse('${nFirst['statusCode'] ?? ''}'),
        offline: offline,
      ));
      break;
    }
  }

  // Repeat actions
  final actions = <({DateTime at, String name})>[];
  for (final e in live) {
    final actionName = () {
      final a = _payload(e)['action'];
      if (a is Map) return a['name']?.toString();
      if (_type(e) == 'span') return a?.toString();
      return null;
    }();
    if (actionName != null && actionName.isNotEmpty) actions.add((at: _at(e), name: actionName));
    for (final c in crumbs) {
      if ('${c['type']}' == 'action') {
        final n = '${c['message'] ?? c['name'] ?? ''}';
        if (n.isNotEmpty) {
          actions.add((at: DateTime.tryParse('${c['timestamp'] ?? c['at'] ?? ''}')?.toUtc() ?? _at(e), name: n));
        }
      }
    }
  }
  for (var i = 0; i < actions.length; i++) {
    var count = 1;
    for (var j = i + 1; j < actions.length; j++) {
      if (actions[j].at.difference(actions[i].at) > thresholds.repeatActionWindow) break;
      if (actions[j].name == actions[i].name) count++;
    }
    if (count >= 3) {
      out.add(InferredStep(type: 'repeat_action', at: actions[i].at, route: actions[i].name));
      break;
    }
  }

  // Bounce: A→B→A or A→B→A→B within bounceWindow.
  final seq = [for (final v in dedupedViews) if (v.screen != null) v];
  for (var i = 0; i + 2 < seq.length; i++) {
    final a = seq[i].screen!;
    final b = seq[i + 1].screen!;
    if (a == b) continue;
    if (seq[i + 2].screen != a) continue;
    if (seq[i + 2].at.difference(seq[i].at) > thresholds.bounceWindow) continue;
    out.add(InferredStep(type: 'bounce', at: seq[i + 2].at, screen: a));
    break;
  }

  DateTime? lastActivity;
  if (live.isNotEmpty) lastActivity = _at(live.last);
  if (dedupedViews.isNotEmpty) {
    final t = dedupedViews.last.at;
    if (lastActivity == null || t.isAfter(lastActivity)) lastActivity = t;
  }

  Map<String, dynamic>? endEvent;
  for (final e in live) {
    if (_type(e) == 'session' && '${_payload(e)['action']}' == 'end') endEvent = e;
  }

  if (endEvent != null || endedAt != null) {
    final endAt = endEvent != null ? _at(endEvent) : DateTime.parse(endedAt!).toUtc();
    final reason = endEvent == null ? '' : '${_payload(endEvent)['reason'] ?? ''}';
    String kind;
    if (endEvent != null && reason != 'background_timeout') {
      kind = 'closed';
    } else if (reason == 'background_timeout' || _lastLifecycleBackground(crumbs)) {
      kind = 'background';
    } else if (endedAt != null && endEvent == null) {
      kind = 'idle';
    } else {
      kind = 'killed_or_unknown';
    }
    final later = live.any((e) => _at(e).isAfter(endAt));
    final gapOk = clock.difference(lastActivity ?? endAt) >= thresholds.inactivityGap;
    out.add(InferredStep(
      type: 'session_end',
      at: lastActivity ?? endAt,
      payloadKind: kind,
      finalEnd: !later && (kind == 'closed' || gapOk),
      screen: dedupedViews.isEmpty ? null : dedupedViews.last.screen,
    ));
  }

  final leave = Duration(seconds: thresholds.leaveSec);
  final stuckMs = thresholds.slowThresholdMs != null && thresholds.slowThresholdMs! > thresholds.stuckMs
      ? thresholds.slowThresholdMs!
      : thresholds.stuckMs;

  for (final e in live) {
    final type = _type(e);
    final p = _payload(e);
    final msg = '${p['message'] ?? ''}';
    if ((type == 'error' || type == 'crash') &&
        thresholds.stuckMarkers.any((m) => msg.toLowerCase().contains(m.toLowerCase()))) {
      out.add(InferredStep(
        type: 'stuck',
        at: _at(e),
        screen: namedScreen(e),
        confidence: 'high',
      ));
    }
    if (type != 'network') continue;
    if (skipNet(e)) continue;
    final n = _network(e);
    final status = int.tryParse('${n['statusCode'] ?? ''}');
    final hasResponse = n['hasResponse'] == true || status != null;
    final duration = n['durationMs'] is num ? (n['durationMs'] as num).toInt() : int.tryParse('${n['durationMs'] ?? ''}');
    final kind = inferNetworkFailureKind(n);
    final timeout = kind == 'receive_timeout' ||
        kind == 'connect_timeout' ||
        kind == 'send_timeout' ||
        '${n['errorType'] ?? ''}'.toLowerCase().contains('timeout');
    final noResp = !hasResponse;
    final slow = duration != null && duration >= stuckMs;
    if (noResp || timeout || slow) {
      if (_leftScreen(e, live, dedupedViews, endedAt, leave)) {
        out.add(InferredStep(
          type: 'stuck',
          at: _at(e),
          screen: namedScreen(e),
          method: (n['method'] ?? 'GET').toString().toUpperCase(),
          route: netRoute(e),
          status: status,
          confidence: (timeout || noResp) ? 'high' : 'low',
          offline: offline || kind == 'device_offline' || kind == 'no_route',
        ));
      }
    }

    if (status != null && status >= 200 && status < 300 && _emptyResponse(n, thresholds.emptyBytes)) {
      if (_leftScreen(e, live, dedupedViews, endedAt, leave) && !_laterSuccessOnScreen(e, live)) {
        out.add(InferredStep(
          type: 'empty',
          at: _at(e),
          screen: namedScreen(e),
          method: (n['method'] ?? 'GET').toString().toUpperCase(),
          route: netRoute(e),
          status: status,
        ));
      }
    }
  }

  // Flow abandoned
  final ended = out.where((s) => s.type == 'session_end').toList();
  if (ended.isNotEmpty) {
    final lastScreen = () {
      for (var i = dedupedViews.length - 1; i >= 0; i--) {
        final screen = dedupedViews[i].screen;
        if (screen != null && screen.isNotEmpty && !isUnnamedScreenRoute(screen)) return screen;
      }
      return null;
    }();
    if (lastScreen != null && flows.isNotEmpty) {
      final path = <String>[];
      for (final v in dedupedViews) {
        final screen = v.screen;
        if (screen == null || screen.isEmpty) continue;
        if (path.isEmpty || path.last != screen) path.add(screen);
      }
      final abandoned = flows.any((flow) {
        if (flow.path.isEmpty) return false;
        if (!_pathContains(path, flow.path)) return false;
        return !flow.completionScreens.contains(lastScreen);
      });
      if (abandoned) {
        out.add(InferredStep(type: 'flow_abandoned', at: ended.last.at, screen: lastScreen));
      }
    } else if (lastScreen != null) {
      final picked = [for (final s in criticalScreens) normalizeScreenKey(s)];
      final hitCritical = picked.isNotEmpty &&
          dedupedViews.any((v) => v.screen != null && picked.contains(v.screen));
      final nonTerminal = lastScreen != '/' && lastScreen != '/home';
      if (hitCritical || (picked.isEmpty && nonTerminal)) {
        out.add(InferredStep(type: 'flow_abandoned', at: ended.last.at, screen: lastScreen));
      }
    }
  }

  if (offline) {
    out.add(InferredStep(type: 'offline', at: lastActivity ?? clock, offline: true));
  }

  out.sort((a, b) => a.at.compareTo(b.at));
  return out;
}

bool _leftScreen(
  Map<String, dynamic> e,
  List<Map<String, dynamic>> live,
  List<InferredStep> views,
  String? endedAt,
  Duration leave,
) {
  final screen = normalizeScreenKey(_screenOf(e));
  final t = _at(e);
  if (endedAt != null) {
    final end = DateTime.tryParse(endedAt)?.toUtc();
    if (end != null && !end.isBefore(t) && end.difference(t) <= leave) return true;
  }
  for (final v in views) {
    if (v.at.isBefore(t) || v.at.difference(t) > leave) continue;
    if (v.navigationType == 'pop') return true;
    if (v.screen != null && v.screen != screen) return true;
  }
  for (final later in live) {
    if (!_at(later).isAfter(t) || _at(later).difference(t) > leave) continue;
    if (_type(later) == 'session' && '${_payload(later)['action']}' == 'end') return true;
  }
  return endedAt != null;
}

bool _laterSuccessOnScreen(Map<String, dynamic> e, List<Map<String, dynamic>> live) {
  final screen = normalizeScreenKey(_screenOf(e));
  for (final later in live) {
    if (!_at(later).isAfter(_at(e))) continue;
    if (_type(later) != 'network') continue;
    if (normalizeScreenKey(_screenOf(later)) != screen) continue;
    final n = _network(later);
    final status = int.tryParse('${n['statusCode'] ?? ''}');
    if (status != null && status >= 200 && status < 300) return true;
  }
  return false;
}

bool _emptyResponse(Map<String, dynamic> n, int emptyBytes) {
  final resp = n['response'] is Map ? Map<String, dynamic>.from(n['response'] as Map) : const <String, dynamic>{};
  final headers = resp['headers'] is Map ? Map<String, dynamic>.from(resp['headers'] as Map) : const <String, dynamic>{};
  for (final e in headers.entries) {
    if (e.key.toString().toLowerCase() == 'content-length') {
      final len = int.tryParse('${e.value}');
      if (len != null && len <= emptyBytes) return true;
    }
  }
  final body = resp['body'];
  if (body == null) return false;
  final text = body is String ? body : jsonEncode(body);
  final trimmed = text.trim();
  if (trimmed.isEmpty || trimmed == '[]' || trimmed == '{}' || trimmed == 'null' || trimmed == '""') return true;
  if (trimmed.length <= emptyBytes) return true;
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is List && decoded.isEmpty) return true;
    if (decoded is Map) {
      for (final key in ['data', 'items', 'results', 'list']) {
        final v = decoded[key];
        if (v is List && v.isEmpty) return true;
      }
    }
  } catch (_) {}
  return false;
}

bool _lastLifecycleBackground(List<Map<String, dynamic>> crumbs) {
  String? last;
  for (final c in crumbs) {
    if ('${c['type']}' != 'lifecycle') continue;
    last = '${c['message'] ?? ''}'.toLowerCase();
  }
  return last != null && last.contains('background') && !last.contains('foreground');
}

bool _heartbeat(Map<String, dynamic> e) =>
    e['isHeartbeat'] == true || (_type(e) == 'session' && '${_payload(e)['action']}' == 'heartbeat');

String _type(Map<String, dynamic> e) => (e['type'] ?? _payload(e)['type'] ?? '').toString();

DateTime _at(Map<String, dynamic> e) =>
    DateTime.tryParse('${e['occurredAt'] ?? e['timestamp'] ?? _payload(e)['timestamp'] ?? ''}')?.toUtc() ??
    DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

Map<String, dynamic> _payload(Map<String, dynamic> e) =>
    e['payload'] is Map ? Map<String, dynamic>.from(e['payload'] as Map) : e;

Map<String, dynamic> _network(Map<String, dynamic> e) {
  final p = _payload(e);
  if (p['network'] is Map) return Map<String, dynamic>.from(p['network'] as Map);
  return const {};
}

String _screenOf(Map<String, dynamic> e) {
  final p = _payload(e);
  final screen = p['screen'];
  if (screen is Map) return '${screen['currentRoute'] ?? screen['screenName'] ?? ''}';
  return '${p['route'] ?? ''}';
}

String _stepRoute(Map<String, dynamic> step) =>
    '${step['route'] ?? step['currentRoute'] ?? ''}';

bool _pathContains(List<String> session, List<String> flow) {
  if (flow.isEmpty) return false;
  var i = 0;
  for (final screen in session) {
    if (screen == flow[i]) i++;
    if (i == flow.length) return true;
  }
  return false;
}
