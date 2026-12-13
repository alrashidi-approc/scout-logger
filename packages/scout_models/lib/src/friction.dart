import 'network_fault.dart';
import 'route.dart';

const kLongDwellMs = 15000;
const kSilentFailureWindow = Duration(seconds: 30);
const kRateAnomalyNetworkCount = 20;

class FrictionSignal {
  const FrictionSignal({
    required this.kind,
    required this.sessionId,
    this.route,
    this.at,
    this.traceId,
    this.target,
    this.count,
  });

  final String kind;
  final String sessionId;
  final String? route;
  final String? at;
  final String? traceId;
  final String? target;
  final int? count;

  Map<String, dynamic> toJson() => {
        'kind': kind,
        'sessionId': sessionId,
        if (route != null && route!.isNotEmpty) 'route': route,
        if (at != null && at!.isNotEmpty) 'at': at,
        if (traceId != null && traceId!.isNotEmpty) 'traceId': traceId,
        if (target != null && target!.isNotEmpty) 'target': target,
        if (count != null) 'count': count,
      };
}

/// Session-level friction derived from screen trails, network events, and optional SDK payloads.
List<FrictionSignal> detectFrictionSignals({
  required String sessionId,
  required List<Map<String, dynamic>> trail,
  required List<Map<String, dynamic>> events,
  String? endedAt,
  int slowThresholdMs = 3000,
}) {
  final out = <FrictionSignal>[];
  final steps = [for (final step in trail) Map<String, dynamic>.from(step)];
  final rows = [for (final e in events) Map<String, dynamic>.from(e)]..sort(_byTime);

  _navLoop(sessionId, steps, out);
  _longDwell(sessionId, steps, out);
  _networkSignals(sessionId, rows, slowThresholdMs, out);
  _dropOff(sessionId, rows, endedAt, out);
  _sdkSignals(sessionId, rows, out);
  return out;
}

void _navLoop(String sessionId, List<Map<String, dynamic>> trail, List<FrictionSignal> out) {
  final routes = [for (final step in trail) _stepRoute(step)].where((r) => r.isNotEmpty).toList();
  if (routes.length < 3) return;
  final counts = <String, int>{};
  for (final r in routes) {
    counts[r] = (counts[r] ?? 0) + 1;
  }
  String? repeated;
  for (final e in counts.entries) {
    if (e.value >= 3) {
      repeated = e.key;
      break;
    }
  }
  var pingPong = false;
  for (var i = 0; i + 3 < routes.length; i++) {
    if (routes[i] == routes[i + 2] && routes[i + 1] == routes[i + 3] && routes[i] != routes[i + 1]) {
      pingPong = true;
      repeated ??= routes[i];
      break;
    }
  }
  if (repeated == null && !pingPong) return;
  out.add(FrictionSignal(kind: 'nav_loop', sessionId: sessionId, route: repeated));
}

void _longDwell(String sessionId, List<Map<String, dynamic>> trail, List<FrictionSignal> out) {
  for (final step in trail) {
    final ms = _int(step['durationMs']);
    if (ms == null || ms < kLongDwellMs) continue;
    out.add(FrictionSignal(
      kind: 'long_dwell',
      sessionId: sessionId,
      route: _stepRoute(step),
      at: step['at']?.toString(),
    ));
  }
}

void _networkSignals(
  String sessionId,
  List<Map<String, dynamic>> events,
  int slowThresholdMs,
  List<FrictionSignal> out,
) {
  var networkCount = 0;
  for (var i = 0; i < events.length; i++) {
    final e = events[i];
    if (_type(e) != 'network') continue;
    networkCount++;
    final network = _network(e);
    final duration = _int(network['durationMs']);
    final status = int.tryParse('${network['statusCode'] ?? ''}');
    final hasResponse = network['hasResponse'] == true || status != null;
    final route = _networkRoute(network, e);
    final at = _at(e);
    final traceId = network['traceId']?.toString();
    final slow = duration != null && duration >= slowThresholdMs;
    if (slow) {
      out.add(FrictionSignal(
        kind: 'slow_request',
        sessionId: sessionId,
        route: route,
        at: at,
        traceId: traceId,
      ));
    }
    final noResponse = !hasResponse;
    final slowSuccess = slow && status != null && status >= 200 && status < 400;
    if ((noResponse || slowSuccess) && !_errorFollows(events, i, at)) {
      out.add(FrictionSignal(
        kind: 'silent_failure',
        sessionId: sessionId,
        route: route,
        at: at,
        traceId: traceId,
      ));
    }
  }
  if (networkCount >= kRateAnomalyNetworkCount) {
    out.add(FrictionSignal(kind: 'rate_anomaly', sessionId: sessionId, count: networkCount));
  }
}

void _dropOff(String sessionId, List<Map<String, dynamic>> events, String? endedAt, List<FrictionSignal> out) {
  if (endedAt == null || endedAt.isEmpty) return;
  Map<String, dynamic>? last;
  for (final e in events) {
    if (_isSessionLifecycle(e)) continue;
    last = e;
  }
  if (last == null) return;
  final type = _type(last);
  final failedNetwork = type == 'network' && classifyNetworkFault(_network(last)).operationalError;
  if (type != 'error' && type != 'crash' && !failedNetwork) return;
  out.add(FrictionSignal(
    kind: 'drop_off',
    sessionId: sessionId,
    route: last['route']?.toString() ?? _networkRoute(_network(last), last),
    at: _at(last),
    traceId: _network(last)['traceId']?.toString(),
  ));
}

void _sdkSignals(String sessionId, List<Map<String, dynamic>> events, List<FrictionSignal> out) {
  for (final e in events) {
    final payload = _payload(e);
    final friction = payload['friction'] ?? e['friction'];
    if (friction is! Map) continue;
    final kind = friction['kind']?.toString();
    if (kind == null || kind.isEmpty) continue;
    out.add(FrictionSignal(
      kind: kind,
      sessionId: sessionId,
      route: friction['route'] != null ? normalizeRoute(friction['route'].toString()) : _stepRoute(payload),
      at: _at(e),
      target: friction['target']?.toString(),
      count: _int(friction['count']),
    ));
  }
}

bool _errorFollows(List<Map<String, dynamic>> events, int index, String? at) {
  final start = DateTime.tryParse(at ?? '');
  if (start == null) return false;
  final until = start.add(kSilentFailureWindow);
  for (var i = index + 1; i < events.length; i++) {
    final t = DateTime.tryParse(_at(events[i]) ?? '');
    if (t == null) continue;
    if (t.isAfter(until)) break;
    final type = _type(events[i]);
    if (type == 'error' || type == 'crash') return true;
  }
  return false;
}

int _byTime(Map<String, dynamic> a, Map<String, dynamic> b) => (_at(a) ?? '').compareTo(_at(b) ?? '');

String _type(Map<String, dynamic> e) => (e['type'] ?? _payload(e)['type'] ?? '').toString();

String? _at(Map<String, dynamic> e) =>
    e['occurredAt']?.toString() ?? e['timestamp']?.toString() ?? _payload(e)['timestamp']?.toString();

Map<String, dynamic> _payload(Map<String, dynamic> e) =>
    e['payload'] is Map ? Map<String, dynamic>.from(e['payload'] as Map) : e;

Map<String, dynamic> _network(Map<String, dynamic> e) {
  final payload = _payload(e);
  if (payload['network'] is Map) return Map<String, dynamic>.from(payload['network'] as Map);
  if (e['network'] is Map) return Map<String, dynamic>.from(e['network'] as Map);
  return {
    if (e['networkUrl'] != null) 'url': e['networkUrl'],
    if (e['statusCode'] != null) 'statusCode': e['statusCode'],
    if (e['durationMs'] != null) 'durationMs': e['durationMs'],
  };
}

String _stepRoute(Map<String, dynamic> step) {
  final raw = step['route'] ?? step['currentRoute'] ?? (step['screen'] is Map ? (step['screen'] as Map)['currentRoute'] : null);
  return raw == null ? '' : normalizeRoute(raw.toString());
}

String? _networkRoute(Map<String, dynamic> network, Map<String, dynamic> event) {
  final url = network['url']?.toString() ?? network['path']?.toString() ?? event['networkUrl']?.toString() ?? event['route']?.toString();
  if (url == null || url.isEmpty) return null;
  final route = normalizeRoute(url);
  return route.isEmpty ? null : route;
}

bool _isHeartbeat(Map<String, dynamic> e) {
  if (e['isHeartbeat'] == true) return true;
  return _type(e) == 'session' && _payload(e)['action']?.toString() == 'heartbeat';
}

bool _isSessionLifecycle(Map<String, dynamic> e) => _isHeartbeat(e) || _type(e) == 'session';

int? _int(dynamic v) => v is num ? v.toInt() : int.tryParse('$v');
