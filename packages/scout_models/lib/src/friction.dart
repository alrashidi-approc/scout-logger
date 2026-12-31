import 'expected_network.dart';
import 'network_failure.dart';
import 'network_fault.dart';
import 'network_readable.dart';
import 'route.dart';
import 'screen_key.dart';

const kFrictionDetectorVersion = 4;
const kLongDwellMs = 15000;
const kSilentFailureWindow = Duration(seconds: 30);

/// Legacy session-wide threshold. Rate anomalies now use same-endpoint bursts.
const kRateAnomalyNetworkCount = 20;
const kSlowFloorMs = 5000;
const kSlowFallbackMs = 8000;
const kSlowExtremeMs = 15000;
const kSlowBaselineFactor = 3;
const kSlowBaselineMinSamples = 30;
const kRetryWindow = Duration(seconds: 20);
const kLeaveWindow = Duration(seconds: 30);
const kNavLoopWindow = Duration(seconds: 30);
const kRateAnomalyBurstCount = 5;
const kRateAnomalyBurstWindow = Duration(seconds: 15);
const kStuckMs = 10000;

/// Phone sleep / backgrounded sockets report multi-minute durations.
const kBackgroundDurationMs = 180000;

/// Unknown failures shorter than this after Back or retry are cancelled in-flight calls.
const kUnknownCancelMs = 5000;

/// Slow 2xx with no user reaction is kept only when far beyond the endpoint baseline.
const kSlowNoReactionFactor = 5;
const kSlowNoReactionMs = 30000;

const _imageExts = ['.png', '.jpg', '.jpeg', '.gif', '.webp', '.svg', '.ico'];
const _assetTokens = {
  'image',
  'photo',
  'avatar',
  'picture',
  'thumbnail',
  'logo'
};
const _timeoutKinds = {'receive_timeout', 'connect_timeout', 'send_timeout'};
const _specificFailures = {
  'connection_refused',
  'connect_timeout',
  'receive_timeout',
  'send_timeout',
  'connection_reset',
  'handshake',
  'dns',
};

class EndpointLatencyBaseline {
  const EndpointLatencyBaseline({
    required this.typicalMs,
    required this.sampleCount,
    this.slowShare = 0,
  });

  final int typicalMs;
  final int sampleCount;
  final double slowShare;
}

class FrictionSignal {
  const FrictionSignal({
    required this.kind,
    required this.sessionId,
    this.route,
    this.at,
    this.traceId,
    this.target,
    this.count,
    this.durationMs,
    this.statusCode,
    this.method,
    this.baselineMs,
    this.reaction,
    this.failureKind,
    this.windowMs,
  });

  final String kind;
  final String sessionId;
  final String? route;
  final String? at;
  final String? traceId;
  final String? target;
  final int? count;
  final int? durationMs;
  final int? statusCode;
  final String? method;
  final int? baselineMs;
  final String? reaction;
  final String? failureKind;
  final int? windowMs;

  Map<String, dynamic> toJson() => {
        'kind': kind,
        'sessionId': sessionId,
        if (route != null && route!.isNotEmpty) 'route': route,
        if (at != null && at!.isNotEmpty) 'at': at,
        if (traceId != null && traceId!.isNotEmpty) 'traceId': traceId,
        if (target != null && target!.isNotEmpty) 'target': target,
        if (count != null) 'count': count,
        if (durationMs != null) 'durationMs': durationMs,
        if (statusCode != null) 'statusCode': statusCode,
        if (method != null && method!.isNotEmpty) 'method': method,
        if (baselineMs != null) 'baselineMs': baselineMs,
        if (reaction != null && reaction!.isNotEmpty) 'reaction': reaction,
        if (failureKind != null && failureKind!.isNotEmpty)
          'failureKind': failureKind,
        if (windowMs != null) 'windowMs': windowMs,
      };
}

final _genericTypeRoute = RegExp(r'^_?[A-Za-z0-9_$]+<.+>$');

/// True for Flutter unnamed / system / obfuscated routes that are not screens.
bool isUnnamedScreenRoute(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return true;
  final lower = s.toLowerCase();
  if (lower.contains("instance of '") ||
      lower.contains('instance of "') ||
      lower.startsWith('instance of')) {
    return true;
  }
  if (lower.contains('route<') || lower.endsWith('route')) return true;
  const markers = [
    'materialpageroute',
    'cupertinopageroute',
    'dialogroute',
    'modalbottomsheetroute',
    'popuproute',
    'dropdownroute',
  ];
  if (markers.any(lower.contains)) return true;
  if (!s.startsWith('/')) {
    if (_genericTypeRoute.hasMatch(s)) return true;
    final head = s.split('<').first;
    if (head.length <= 4) return true;
  }
  return false;
}

String latencyBaselineKey(String method, String route) =>
    '${method.toUpperCase()} $route';

/// Rollup rows store `host/path` via [apiEndpointPath]; friction signals use [normalizeRoute].
String frictionBaselineRoute(String rollupRoute) {
  var raw = rollupRoute.trim();
  if (raw.isEmpty) return '';
  if (!raw.startsWith('/') && !raw.contains('://')) {
    final slash = raw.indexOf('/');
    raw = slash >= 0 ? raw.substring(slash) : '/$raw';
  }
  return normalizeRoute(raw);
}

/// Session-level friction derived from screen trails, network events, and optional SDK payloads.
List<FrictionSignal> detectFrictionSignals({
  required String sessionId,
  required List<Map<String, dynamic>> trail,
  required List<Map<String, dynamic>> events,
  String? endedAt,
  int slowThresholdMs = 3000,
  List<ExpectedNetworkResponse> expectedNetworkRules = const [],
  Map<int, NetworkFaultClass>? networkFaultOverrides,
  Map<String, EndpointLatencyBaseline> latencyBaselines = const {},
  Set<String> hubScreens = const {},
  Set<String> ignoredEndpoints = const {},
  Set<int> ignoredStatusCodes = const {},
}) {
  final out = <FrictionSignal>[];
  final cappedTrail =
      trail.length > 80 ? trail.sublist(trail.length - 80) : trail;
  final cappedEvents =
      events.length > 500 ? events.sublist(events.length - 500) : events;
  final steps = [
    for (final step in cappedTrail) Map<String, dynamic>.from(step)
  ];
  final rows = [for (final e in cappedEvents) Map<String, dynamic>.from(e)]
    ..sort(_byTime);
  final hubs = {for (final h in hubScreens) normalizeScreenKey(h)};
  final ignored = {for (final p in ignoredEndpoints) normalizeRoute(p)}
    ..removeWhere((p) => p.isEmpty);
  final ctx = _FrictionCtx(
    expectedNetworkRules: expectedNetworkRules,
    networkFaultOverrides: networkFaultOverrides,
    slowThresholdMs: slowThresholdMs,
    latencyBaselines: latencyBaselines,
    hubScreens: hubs,
    ignoredEndpoints: ignored,
    ignoredStatusCodes: ignoredStatusCodes,
    lifecycle: _lifecycleCrumbs(rows),
  );

  _navLoop(sessionId, steps, rows, ctx, out);
  _networkSignals(sessionId, steps, rows, endedAt, ctx, out);
  _stuckLoading(sessionId, steps, rows, endedAt, ctx, out);
  _dropOff(sessionId, rows, endedAt, ctx, out);
  _sdkSignals(sessionId, rows, ctx, out);
  return out;
}

class _FrictionCtx {
  const _FrictionCtx({
    required this.expectedNetworkRules,
    required this.networkFaultOverrides,
    required this.slowThresholdMs,
    required this.latencyBaselines,
    required this.hubScreens,
    required this.ignoredEndpoints,
    this.ignoredStatusCodes = const {},
    required this.lifecycle,
  });

  final List<ExpectedNetworkResponse> expectedNetworkRules;
  final Map<int, NetworkFaultClass>? networkFaultOverrides;
  final int slowThresholdMs;
  final Map<String, EndpointLatencyBaseline> latencyBaselines;
  final Set<String> hubScreens;
  final Set<String> ignoredEndpoints;
  final Set<int> ignoredStatusCodes;
  final List<({DateTime at, String message})> lifecycle;
}

void _navLoop(
  String sessionId,
  List<Map<String, dynamic>> trail,
  List<Map<String, dynamic>> events,
  _FrictionCtx ctx,
  List<FrictionSignal> out,
) {
  final steps = _namedTrail(trail, events);
  if (steps.length < 3) return;
  if (steps.any((s) => s.at == null)) return;

  // Full bounce only: A→B→A is one visit + Back, not a loop.
  for (var i = 0; i + 3 < steps.length; i++) {
    final a = steps[i];
    final b = steps[i + 1];
    final c = steps[i + 2];
    final d = steps[i + 3];
    if (a.screen != c.screen || b.screen != d.screen || a.screen == b.screen)
      continue;
    if (ctx.hubScreens.contains(a.screen) || ctx.hubScreens.contains(b.screen))
      continue;
    final window = d.at!.difference(a.at!);
    if (window > kNavLoopWindow) continue;
    if (!_failureBetween(events, a.at!, d.at!)) continue;
    out.add(FrictionSignal(
      kind: 'nav_loop',
      sessionId: sessionId,
      route: a.screen,
      at: a.at!.toIso8601String(),
      count: 2,
      windowMs: window.inMilliseconds,
    ));
    return;
  }

  for (var i = 0; i < steps.length; i++) {
    final screen = steps[i].screen;
    if (ctx.hubScreens.contains(screen)) continue;
    final visits = <_NamedStep>[steps[i]];
    var pops = 0;
    for (var j = i + 1; j < steps.length; j++) {
      if (steps[j].at!.difference(steps[i].at!) > kNavLoopWindow) break;
      if (steps[j].screen != screen) continue;
      visits.add(steps[j]);
      if (steps[j].navigationType == 'pop') pops++;
    }
    // Single-route revisits need 3+ visits; never emit count < 3 here.
    if (visits.length < 3 || pops < 1) continue;
    final window = visits.last.at!.difference(visits.first.at!);
    if (_progressBetween(
        events, steps, visits.first.at!, visits.last.at!, {screen})) continue;
    if (_hasSuccessfulNetwork(events, visits.first.at!, visits.last.at!))
      continue;
    out.add(FrictionSignal(
      kind: 'nav_loop',
      sessionId: sessionId,
      route: screen,
      at: visits.first.at!.toIso8601String(),
      count: visits.length,
      windowMs: window.inMilliseconds,
    ));
    return;
  }
}

class _NamedStep {
  const _NamedStep(
      {required this.screen, required this.at, this.navigationType});
  final String screen;
  final DateTime? at;
  final String? navigationType;
}

List<_NamedStep> _namedTrail(
    List<Map<String, dynamic>> trail, List<Map<String, dynamic>> events) {
  DateTime? cursor = events.isEmpty ? null : _time(events.first);
  final raw = <_NamedStep>[];
  for (final step in trail) {
    final route = _rawStepRoute(step);
    if (isUnnamedScreenRoute(route)) continue;
    final screen = normalizeScreenKey(route);
    if (screen.isEmpty) continue;
    var at = DateTime.tryParse('${step['at'] ?? ''}')?.toUtc();
    if (at == null && cursor != null) {
      at = cursor;
      final dur = _int(step['durationMs']) ?? 0;
      cursor = cursor.add(Duration(milliseconds: dur));
    }
    raw.add(_NamedStep(
        screen: screen,
        at: at,
        navigationType: step['navigationType']?.toString()));
  }
  final collapsed = <_NamedStep>[];
  for (final step in raw) {
    if (collapsed.isNotEmpty && collapsed.last.screen == step.screen) continue;
    collapsed.add(step);
  }
  return collapsed;
}

bool _progressBetween(
  List<Map<String, dynamic>> events,
  List<_NamedStep> steps,
  DateTime start,
  DateTime end,
  Set<String> loopScreens,
) {
  if (_hasSuccessfulNetwork(events, start, end)) return true;
  for (final step in steps) {
    final t = step.at;
    if (t == null || t.isBefore(start) || t.isAfter(end)) continue;
    if (loopScreens.contains(step.screen)) continue;
    if (step.navigationType == 'push' || step.navigationType == null)
      return true;
  }
  return false;
}

bool _hasSuccessfulNetwork(
    List<Map<String, dynamic>> events, DateTime start, DateTime end) {
  for (final e in events) {
    final t = _time(e);
    if (t == null || t.isBefore(start) || t.isAfter(end)) continue;
    if (_type(e) != 'network') continue;
    final status = int.tryParse('${_network(e)['statusCode'] ?? ''}');
    if (status != null && status >= 200 && status < 300) return true;
  }
  return false;
}

bool _failureBetween(
    List<Map<String, dynamic>> events, DateTime start, DateTime end) {
  final counts = <String, int>{};
  for (final e in events) {
    final t = _time(e);
    if (t == null || t.isBefore(start) || t.isAfter(end)) continue;
    final type = _type(e);
    if (type == 'error' || type == 'crash') return true;
    if (type != 'network') continue;
    final network = _network(e);
    final status = int.tryParse('${network['statusCode'] ?? ''}');
    final failureKind = inferNetworkFailureKind(network);
    if (!_hasResponse(network) ||
        _isTimeout(network, failureKind) ||
        (status != null && status >= 400)) {
      return true;
    }
    final route = _networkRoute(network, e);
    if (route == null) continue;
    final key =
        latencyBaselineKey((network['method'] ?? 'GET').toString(), route);
    counts[key] = (counts[key] ?? 0) + 1;
    if (counts[key]! >= 2) return true;
  }
  return false;
}

void _networkSignals(
  String sessionId,
  List<Map<String, dynamic>> trail,
  List<Map<String, dynamic>> events,
  String? endedAt,
  _FrictionCtx ctx,
  List<FrictionSignal> out,
) {
  for (var i = 0; i < events.length; i++) {
    final e = events[i];
    if (_type(e) != 'network') continue;
    final network = _network(e);
    if (_excludedNetwork(network, e, ctx)) continue;
    if (_backgroundedRequest(e, events, i, ctx)) continue;
    final duration = _int(network['durationMs']);
    final status = int.tryParse('${network['statusCode'] ?? ''}');
    final route = _networkRoute(network, e);
    final method = (network['method'] ?? 'GET').toString().toUpperCase();
    final at = _at(e);
    final traceId = network['traceId']?.toString();
    final failureKind = inferNetworkFailureKind(network);
    final screen = _screenOf(e);

    if (duration != null && _isSlow(duration, method, route, ctx)) {
      final reaction = _networkReaction(
        events: events,
        index: i,
        trail: trail,
        screen: screen,
        endedAt: endedAt,
        retryWindow: kRetryWindow,
        leaveWindow: kLeaveWindow,
      );
      final success = status != null && status >= 200 && status < 400;
      final baseline = _baselineFor(method, route, ctx);
      final keepNoReaction = !success ||
          (baseline != null &&
              baseline.typicalMs > 0 &&
              duration >= kSlowNoReactionFactor * baseline.typicalMs &&
              duration >= kSlowNoReactionMs);
      if (reaction != null || (duration >= kSlowExtremeMs && keepNoReaction)) {
        out.add(FrictionSignal(
          kind: 'slow_request',
          sessionId: sessionId,
          route: route,
          at: at,
          traceId: traceId,
          durationMs: duration,
          statusCode: status,
          method: method,
          baselineMs: baseline?.typicalMs,
          reaction: reaction ?? 'extreme',
        ));
      }
    }

    final noResponse = !_hasResponse(network);
    final timeout = _isTimeout(network, failureKind);
    if ((noResponse || timeout) && !_errorFollows(events, i, at)) {
      final reaction = _networkReaction(
        events: events,
        index: i,
        trail: trail,
        screen: screen,
        endedAt: endedAt,
        retryWindow: kLeaveWindow,
        leaveWindow: kLeaveWindow,
      );
      if (reaction != null &&
          !_unknownCancel(failureKind, duration, reaction)) {
        out.add(FrictionSignal(
          kind: 'silent_failure',
          sessionId: sessionId,
          route: route,
          at: at,
          traceId: traceId,
          durationMs: duration,
          statusCode: status,
          method: method,
          failureKind: failureKind ?? (timeout ? 'receive_timeout' : 'unknown'),
          reaction: reaction,
        ));
      }
    }
  }

  _rateAnomaly(sessionId, events, ctx, out);
}

void _rateAnomaly(
  String sessionId,
  List<Map<String, dynamic>> events,
  _FrictionCtx ctx,
  List<FrictionSignal> out,
) {
  final nets = <({DateTime at, String key, String? route, String method})>[];
  for (final e in events) {
    if (_type(e) != 'network') continue;
    final network = _network(e);
    if (_excludedNetwork(network, e, ctx)) continue;
    final t = _time(e);
    final route = _networkRoute(network, e);
    if (t == null || route == null) continue;
    final method = (network['method'] ?? 'GET').toString().toUpperCase();
    nets.add((
      at: t,
      key: latencyBaselineKey(method, route),
      route: route,
      method: method
    ));
  }
  for (var i = 0; i < nets.length; i++) {
    var count = 1;
    var last = nets[i].at;
    for (var j = i + 1; j < nets.length; j++) {
      if (nets[j].at.difference(nets[i].at) > kRateAnomalyBurstWindow) break;
      if (nets[j].key != nets[i].key) continue;
      count++;
      last = nets[j].at;
    }
    if (count < kRateAnomalyBurstCount) continue;
    out.add(FrictionSignal(
      kind: 'rate_anomaly',
      sessionId: sessionId,
      route: nets[i].route,
      at: nets[i].at.toIso8601String(),
      method: nets[i].method,
      count: count,
      windowMs: last.difference(nets[i].at).inMilliseconds,
    ));
    return;
  }
}

void _stuckLoading(
  String sessionId,
  List<Map<String, dynamic>> trail,
  List<Map<String, dynamic>> events,
  String? endedAt,
  _FrictionCtx ctx,
  List<FrictionSignal> out,
) {
  final stuckMs =
      ctx.slowThresholdMs > kStuckMs ? ctx.slowThresholdMs : kStuckMs;
  for (var i = 0; i < events.length; i++) {
    final e = events[i];
    if (_type(e) != 'network') continue;
    final network = _network(e);
    if (_excludedNetwork(network, e, ctx)) continue;
    if (_backgroundedRequest(e, events, i, ctx)) continue;
    final duration = _int(network['durationMs']);
    final status = int.tryParse('${network['statusCode'] ?? ''}');
    final failureKind = inferNetworkFailureKind(network);
    final timeout = _isTimeout(network, failureKind);
    final success = status != null && status >= 200 && status < 400;
    final failed =
        !_hasResponse(network) || timeout || (status != null && status >= 400);
    final stuck = failed || (duration != null && duration >= stuckMs);
    if (!stuck) continue;
    final rawScreen = _screenOf(e);
    final screen =
        isUnnamedScreenRoute(rawScreen) ? '' : normalizeScreenKey(rawScreen);
    final endpoint = _networkRoute(network, e);
    final start = _time(e);
    if (start == null) continue;
    final responseAt =
        duration != null ? start.add(Duration(milliseconds: duration)) : start;
    if (_laterSuccessOnScreen(e, events, screen)) continue;

    String? reaction;
    if (success && !failed) {
      if (_forwardAfter(trail, responseAt, screen)) continue;
      reaction = _gaveUpWhileWaiting(
          events, trail, e, screen, endedAt, start, responseAt);
    } else {
      reaction = _stuckReaction(events, trail, e, screen, endedAt);
      if (reaction != null && _unknownCancel(failureKind, duration, reaction)) {
        reaction = null;
      }
    }
    if (reaction == null) continue;
    out.add(FrictionSignal(
      kind: 'stuck_loading',
      sessionId: sessionId,
      route: screen.isNotEmpty ? screen : endpoint,
      at: _at(e),
      traceId: network['traceId']?.toString(),
      target: endpoint,
      durationMs: duration,
      statusCode: status,
      method: (network['method'] ?? 'GET').toString().toUpperCase(),
      failureKind: failureKind,
      reaction: reaction,
    ));
  }
}

void _dropOff(
  String sessionId,
  List<Map<String, dynamic>> events,
  String? endedAt,
  _FrictionCtx ctx,
  List<FrictionSignal> out,
) {
  if (endedAt == null || endedAt.isEmpty) return;
  Map<String, dynamic>? last;
  var lastIndex = -1;
  for (var i = 0; i < events.length; i++) {
    if (_isSessionLifecycle(events[i])) continue;
    last = events[i];
    lastIndex = i;
  }
  if (last == null) return;
  final type = _type(last);
  if (type == 'error' || type == 'crash') {
    out.add(FrictionSignal(
      kind: 'drop_off',
      sessionId: sessionId,
      route: _namedOrEndpoint(last['route']?.toString() ?? _screenOf(last),
          _networkRoute(_network(last), last)),
      at: _at(last),
      traceId: _network(last)['traceId']?.toString(),
    ));
    return;
  }
  if (type != 'network') return;
  final network = _network(last);
  if (_excludedNetwork(network, last, ctx)) return;
  if (_backgroundedRequest(last, events, lastIndex, ctx)) return;
  final readable = networkReadableFrom(
    network,
    faultOverrides: ctx.networkFaultOverrides,
    expectedResponses: ctx.expectedNetworkRules,
  );
  if (readable['operationalError'] != true) return;
  out.add(FrictionSignal(
    kind: 'drop_off',
    sessionId: sessionId,
    route: _namedOrEndpoint(last['route']?.toString() ?? _screenOf(last),
        _networkRoute(network, last)),
    at: _at(last),
    traceId: network['traceId']?.toString(),
    durationMs: _int(network['durationMs']),
    statusCode: int.tryParse('${network['statusCode'] ?? ''}'),
    method: network['method']?.toString(),
  ));
}

void _sdkSignals(
  String sessionId,
  List<Map<String, dynamic>> events,
  _FrictionCtx ctx,
  List<FrictionSignal> out,
) {
  for (final e in events) {
    final payload = _payload(e);
    final friction = payload['friction'] ?? e['friction'];
    if (friction is! Map) continue;
    final kind = friction['kind']?.toString();
    if (kind == null || kind.isEmpty) continue;
    final rawRoute = friction['route']?.toString();
    if (rawRoute != null && _expectedNetworkRoute(rawRoute, ctx)) continue;
    final target = friction['target']?.toString();
    out.add(FrictionSignal(
      kind: kind,
      sessionId: sessionId,
      route: _namedOrEndpoint(
          rawRoute, target != null ? normalizeRoute(target) : null),
      at: _at(e),
      target: target,
      count: _int(friction['count']),
    ));
  }
}

String? _namedOrEndpoint(String? screen, String? endpoint) {
  if (screen != null &&
      screen.trim().isNotEmpty &&
      !isUnnamedScreenRoute(screen)) {
    final named = screen.startsWith('/') ? normalizeScreenKey(screen) : screen;
    if (named.isNotEmpty && !isUnnamedScreenRoute(named))
      return named.startsWith('/') ? named : screen;
  }
  if (endpoint != null &&
      endpoint.isNotEmpty &&
      !isUnnamedScreenRoute(endpoint)) return endpoint;
  return null;
}

bool _expectedNetworkRoute(String route, _FrictionCtx ctx) {
  final normalized = normalizeRoute(route);
  if (normalized.isEmpty) return false;
  for (final rule in ctx.expectedNetworkRules) {
    if (normalizeRoute(rule.path) == normalized) return true;
  }
  return false;
}

bool _excludedNetwork(Map<String, dynamic> network, Map<String, dynamic> event,
    _FrictionCtx ctx) {
  if (_isImageFetch(network, event)) return true;
  final status = int.tryParse('${network['statusCode'] ?? ''}');
  final url = network['url']?.toString() ??
      network['path']?.toString() ??
      event['networkUrl']?.toString();
  if (isExpectedByProject(
        rules: ctx.expectedNetworkRules,
        ignoredEndpoints: ctx.ignoredEndpoints,
        ignoredStatusCodes: ctx.ignoredStatusCodes,
        faultOverrides: ctx.networkFaultOverrides,
        method: network['method']?.toString(),
        url: url,
        storedRoute: event['route']?.toString() ?? _networkRoute(network, event),
        status: status,
        hasResponse: _hasResponse(network),
        errorType: network['errorType']?.toString(),
        error: network['error']?.toString(),
        failureKind: inferNetworkFailureKind(network),
      )) {
    return true;
  }
  final readable = network['readable'] ?? _payload(event)['readable'];
  if (readable is Map && readable['faultKind'] == 'expected') return true;
  if (readable is Map &&
      readable['operationalError'] == false &&
      readable['faultClass'] != 'success') {
    return true;
  }
  final kind = inferNetworkFailureKind(network);
  if (isClientSideFailureKind(kind)) return true;
  if (network['deviceOnline'] == false ||
      _payload(event)['device'] is Map &&
          (_payload(event)['device'] as Map)['isOnline'] == false) {
    return true;
  }
  return false;
}

bool _isImageFetch(Map<String, dynamic> network, Map<String, dynamic> event) {
  final ct = (network['contentType'] ??
          network['content-type'] ??
          event['contentType'] ??
          event['content_type'] ??
          '')
      .toString()
      .toLowerCase();
  if (ct.startsWith('image/')) return true;
  final url = (network['url'] ?? network['path'] ?? event['networkUrl'] ?? '')
      .toString();
  final path = url.split('?').first;
  if (_imageExts.any(path.toLowerCase().endsWith)) return true;
  return _pathTokens(path).any(_assetTokens.contains);
}

List<String> _pathTokens(String path) {
  final out = <String>[];
  for (final seg in path.split('/')) {
    if (seg.isEmpty) continue;
    final spaced = seg
        .replaceAllMapped(
            RegExp(r'([a-z0-9])([A-Z])'), (m) => '${m[1]} ${m[2]}')
        .replaceAll(RegExp(r'[_\-.]+'), ' ');
    for (final tok in spaced.toLowerCase().split(RegExp(r'\s+'))) {
      if (tok.isNotEmpty) out.add(tok);
    }
  }
  return out;
}

bool _isSlow(int duration, String method, String? route, _FrictionCtx ctx) {
  final baseline = _baselineFor(method, route, ctx);
  if (baseline != null &&
      baseline.sampleCount >= kSlowBaselineMinSamples &&
      baseline.typicalMs > 0) {
    final floor = kSlowFloorMs > kSlowBaselineFactor * baseline.typicalMs
        ? kSlowFloorMs
        : kSlowBaselineFactor * baseline.typicalMs;
    return duration >= floor;
  }
  final fallback = ctx.slowThresholdMs > kSlowFallbackMs
      ? ctx.slowThresholdMs
      : kSlowFallbackMs;
  return duration >= fallback;
}

EndpointLatencyBaseline? _baselineFor(
    String method, String? route, _FrictionCtx ctx) {
  if (route == null || route.isEmpty) return null;
  return ctx.latencyBaselines[latencyBaselineKey(method, route)] ??
      ctx.latencyBaselines[latencyBaselineKey('GET', route)] ??
      ctx.latencyBaselines[latencyBaselineKey('REQUEST', route)] ??
      ctx.latencyBaselines[route];
}

String? _networkReaction({
  required List<Map<String, dynamic>> events,
  required int index,
  required List<Map<String, dynamic>> trail,
  required String screen,
  required String? endedAt,
  required Duration retryWindow,
  required Duration leaveWindow,
}) {
  final e = events[index];
  final t = _time(e);
  if (t == null) return null;
  final network = _network(e);
  final key = latencyBaselineKey(
    (network['method'] ?? 'GET').toString(),
    _networkRoute(network, e) ?? '',
  );
  for (var j = index + 1; j < events.length; j++) {
    final later = events[j];
    final lt = _time(later);
    if (lt == null) continue;
    if (lt.difference(t) > retryWindow) break;
    if (_type(later) != 'network') continue;
    final n = _network(later);
    final laterKey = latencyBaselineKey(
        (n['method'] ?? 'GET').toString(), _networkRoute(n, later) ?? '');
    if (laterKey == key) return 'retry';
  }
  final end = DateTime.tryParse(endedAt ?? '')?.toUtc();
  if (end != null && !end.isBefore(t) && end.difference(t) <= leaveWindow)
    return 'session_end';
  for (final later in events) {
    final lt = _time(later);
    if (lt == null || lt.isBefore(t) || lt.difference(t) > leaveWindow)
      continue;
    if (_type(later) == 'session' && '${_payload(later)['action']}' == 'end')
      return 'session_end';
  }
  if (_leftScreen(e, trail, screen, leaveWindow)) return 'left_screen';
  return null;
}

String? _stuckReaction(
  List<Map<String, dynamic>> events,
  List<Map<String, dynamic>> trail,
  Map<String, dynamic> e,
  String screen,
  String? endedAt,
) {
  final t = _time(e);
  if (t == null) return null;
  final end = DateTime.tryParse(endedAt ?? '')?.toUtc();
  if (end != null && !end.isBefore(t) && end.difference(t) <= kLeaveWindow)
    return 'session_end';
  for (final later in events) {
    final lt = _time(later);
    if (lt == null || lt.isBefore(t) || lt.difference(t) > kLeaveWindow)
      continue;
    if (_type(later) == 'session' && '${_payload(later)['action']}' == 'end')
      return 'session_end';
  }
  if (_leftScreen(e, trail, screen, kLeaveWindow)) return 'left_screen';
  return null;
}

String? _gaveUpWhileWaiting(
  List<Map<String, dynamic>> events,
  List<Map<String, dynamic>> trail,
  Map<String, dynamic> e,
  String screen,
  String? endedAt,
  DateTime start,
  DateTime responseAt,
) {
  final end = DateTime.tryParse(endedAt ?? '')?.toUtc();
  if (end != null && !end.isBefore(start) && !end.isAfter(responseAt))
    return 'session_end';
  for (final later in events) {
    final lt = _time(later);
    if (lt == null || lt.isBefore(start) || lt.isAfter(responseAt)) continue;
    if (_type(later) == 'session' && '${_payload(later)['action']}' == 'end')
      return 'session_end';
  }
  if (_leftScreenBefore(trail, screen, start, responseAt)) return 'left_screen';
  return null;
}

bool _leftScreen(
  Map<String, dynamic> e,
  List<Map<String, dynamic>> trail,
  String screen,
  Duration leave,
) {
  final t = _time(e);
  if (t == null) return false;
  return _leftScreenBefore(trail, screen, t, t.add(leave));
}

bool _leftScreenBefore(
  List<Map<String, dynamic>> trail,
  String screen,
  DateTime start,
  DateTime end,
) {
  final current =
      isUnnamedScreenRoute(screen) ? '' : normalizeScreenKey(screen);
  String? previous;
  String? atRequest;
  String? atFinish;
  for (final step in trail) {
    final route = _rawStepRoute(step);
    if (isUnnamedScreenRoute(route)) continue;
    final named = normalizeScreenKey(route);
    if (named.isEmpty) continue;
    final at = DateTime.tryParse('${step['at'] ?? ''}')?.toUtc();
    if (at != null && !at.isAfter(start)) atRequest = named;
    if (at != null && !at.isAfter(end)) atFinish = named;
    final nav = step['navigationType']?.toString();
    if (at != null && !at.isBefore(start) && !at.isAfter(end) && nav == 'pop') {
      final left = previous;
      final targets = {
        if (current.isNotEmpty) current,
        if (atRequest != null) atRequest,
        if (atFinish != null) atFinish
      };
      if (left != null && targets.contains(left) && named != left) return true;
    }
    previous = named;
  }
  return false;
}

bool _forwardAfter(
    List<Map<String, dynamic>> trail, DateTime responseAt, String screen) {
  final current = screen;
  for (final step in trail) {
    final route = _rawStepRoute(step);
    if (isUnnamedScreenRoute(route)) continue;
    final at = DateTime.tryParse('${step['at'] ?? ''}')?.toUtc();
    if (at == null || at.isBefore(responseAt)) continue;
    final nav = (step['navigationType'] ?? '').toString().toLowerCase();
    if (nav == 'pop') continue;
    if (nav == 'push' || nav == 'replace' || nav == 'go') return true;
    final next = normalizeScreenKey(route);
    if (next.isNotEmpty && current.isNotEmpty && next != current) return true;
  }
  return false;
}

bool _laterSuccessOnScreen(
    Map<String, dynamic> e, List<Map<String, dynamic>> events, String screen) {
  final t = _time(e);
  if (t == null) return false;
  for (final later in events) {
    final lt = _time(later);
    if (lt == null || !lt.isAfter(t)) continue;
    if (_type(later) != 'network') continue;
    if (screen.isNotEmpty && normalizeScreenKey(_screenOf(later)) != screen)
      continue;
    final n = _network(later);
    final status = int.tryParse('${n['statusCode'] ?? ''}');
    if (status != null && status >= 200 && status < 300) return true;
  }
  return false;
}

bool _unknownCancel(String? failureKind, int? durationMs, String reaction) {
  if (reaction != 'left_screen' &&
      reaction != 'session_end' &&
      reaction != 'retry') {
    return false;
  }
  final unknown =
      failureKind == null || failureKind.isEmpty || failureKind == 'unknown';
  if (!unknown) return false;
  if (_specificFailures.contains(failureKind)) return false;
  if (durationMs == null) return true;
  return durationMs < kUnknownCancelMs;
}

bool _backgroundedRequest(
  Map<String, dynamic> e,
  List<Map<String, dynamic>> events,
  int index,
  _FrictionCtx ctx,
) {
  final network = _network(e);
  final duration = _int(network['durationMs']);
  if (duration != null && duration > kBackgroundDurationMs) return true;
  final start = _time(e);
  if (start == null) return false;
  DateTime end;
  if (duration != null) {
    end = start.add(Duration(milliseconds: duration));
  } else if (index + 1 < events.length) {
    end = _time(events[index + 1]) ?? start;
  } else {
    end = start;
  }
  for (final crumb in ctx.lifecycle) {
    if (crumb.at.isBefore(start) || crumb.at.isAfter(end)) continue;
    if (_isBackgroundMessage(crumb.message)) return true;
  }
  return false;
}

List<({DateTime at, String message})> _lifecycleCrumbs(
    List<Map<String, dynamic>> events) {
  final out = <({DateTime at, String message})>[];
  for (final e in events) {
    final crumbs = _payload(e)['breadcrumbs'] ?? e['breadcrumbs'];
    if (crumbs is! List) continue;
    for (final raw in crumbs) {
      if (raw is! Map) continue;
      if ('${raw['type']}' != 'lifecycle') continue;
      final at = DateTime.tryParse(
                  '${raw['at'] ?? raw['timestamp'] ?? raw['time'] ?? ''}')
              ?.toUtc() ??
          _time(e);
      if (at == null) continue;
      out.add((at: at, message: '${raw['message'] ?? raw['name'] ?? ''}'));
    }
  }
  return out;
}

bool _isBackgroundMessage(String message) {
  final m = message.toLowerCase();
  if (m.contains('foreground') || m.contains('resumed')) return false;
  return m.contains('background') ||
      m.contains('paused') ||
      m.contains('inactive') ||
      m.contains('hidden');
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

bool _hasResponse(Map<String, dynamic> network) {
  final status = int.tryParse('${network['statusCode'] ?? ''}');
  return network['hasResponse'] == true || status != null;
}

bool _isTimeout(Map<String, dynamic> network, String? failureKind) {
  if (failureKind != null && _timeoutKinds.contains(failureKind)) return true;
  return isNetworkTimeout(
    statusCode: int.tryParse('${network['statusCode'] ?? ''}'),
    errorType: network['errorType']?.toString(),
    error: network['error']?.toString(),
  );
}

int _byTime(Map<String, dynamic> a, Map<String, dynamic> b) =>
    (_at(a) ?? '').compareTo(_at(b) ?? '');

String _type(Map<String, dynamic> e) =>
    (e['type'] ?? _payload(e)['type'] ?? '').toString();

String? _at(Map<String, dynamic> e) =>
    e['occurredAt']?.toString() ??
    e['timestamp']?.toString() ??
    _payload(e)['timestamp']?.toString();

DateTime? _time(Map<String, dynamic> e) =>
    DateTime.tryParse(_at(e) ?? '')?.toUtc();

Map<String, dynamic> _payload(Map<String, dynamic> e) =>
    e['payload'] is Map ? Map<String, dynamic>.from(e['payload'] as Map) : e;

Map<String, dynamic> _network(Map<String, dynamic> e) {
  final payload = _payload(e);
  if (payload['network'] is Map)
    return Map<String, dynamic>.from(payload['network'] as Map);
  if (e['network'] is Map)
    return Map<String, dynamic>.from(e['network'] as Map);
  return {
    if (e['networkUrl'] != null) 'url': e['networkUrl'],
    if (e['statusCode'] != null) 'statusCode': e['statusCode'],
    if (e['durationMs'] != null) 'durationMs': e['durationMs'],
  };
}

String _rawStepRoute(Map<String, dynamic> step) {
  final raw = step['route'] ??
      step['currentRoute'] ??
      (step['screen'] is Map ? (step['screen'] as Map)['currentRoute'] : null);
  return raw == null ? '' : raw.toString();
}

String _screenOf(Map<String, dynamic> e) {
  final p = _payload(e);
  final screen = p['screen'];
  if (screen is Map)
    return '${screen['currentRoute'] ?? screen['screenName'] ?? ''}';
  return '${p['route'] ?? ''}';
}

String? _networkRoute(
    Map<String, dynamic> network, Map<String, dynamic> event) {
  final url = network['url']?.toString() ??
      network['path']?.toString() ??
      event['networkUrl']?.toString() ??
      event['route']?.toString();
  if (url == null || url.isEmpty) return null;
  final route = normalizeRoute(url);
  return route.isEmpty ? null : route;
}

bool _isHeartbeat(Map<String, dynamic> e) {
  if (e['isHeartbeat'] == true) return true;
  return _type(e) == 'session' &&
      _payload(e)['action']?.toString() == 'heartbeat';
}

bool _isSessionLifecycle(Map<String, dynamic> e) =>
    _isHeartbeat(e) || _type(e) == 'session';

int? _int(dynamic v) => v is num ? v.toInt() : int.tryParse('$v');
