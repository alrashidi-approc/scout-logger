import 'expected_network.dart';
import 'friction.dart' show isUnnamedScreenRoute;
import 'navigation.dart';
import 'network_failure.dart';
import 'network_fault.dart';
import 'route.dart';
import 'screen_key.dart';
import 'sdk_config.dart';

const kSessionIdleGap = Duration(seconds: 30);
const kSessionBurstWindow = Duration(seconds: 3);
const kSessionWriteReadWindow = Duration(milliseconds: 1500);
const kSessionMaxRequestDuration = Duration(minutes: 30);

enum SessionTimelineStatus { ok, slow, error }

enum ScreenVisitKind { screen, startup, activity }

enum ActionBurstKind { screenLoad, action, read }

/// Project settings that decide what counts as an error, slow, or background.
class SessionTimelineConfig {
  const SessionTimelineConfig({
    this.expectedNetworkResponses = const [],
    this.networkFaultOverrides = const {},
    this.networkIgnoreStatusCodes = const {},
    this.networkSlowThresholdMs = 3000,
    this.ignoredEndpoints = const {},
  });

  factory SessionTimelineConfig.fromJson(Map<String, dynamic> json) {
    final codes = json['networkIgnoreStatusCodes'];
    final sdk = ProjectSdkConfig.fromJson({
      'expectedNetworkResponses': json['expectedNetworkResponses'],
      'networkFaultByStatusCode': json['networkFaultByStatusCode'],
      'networkIgnoreStatusCodes': codes is List ? codes : const [],
      'networkSlowThresholdMs': json['networkSlowThresholdMs'],
    }).resolved();
    final ignored = json['ignoredEndpoints'];
    return SessionTimelineConfig(
      expectedNetworkResponses: sdk.expectedNetworkRules,
      networkFaultOverrides: sdk.networkFaultOverrides,
      networkIgnoreStatusCodes: {...?sdk.networkIgnoreStatusCodes},
      networkSlowThresholdMs: sdk.networkSlowThresholdMs ?? 3000,
      ignoredEndpoints: {
        if (ignored is List)
          for (final e in ignored)
            if (normalizeRoute('$e') case final r when r.isNotEmpty) r,
      },
    );
  }

  final List<ExpectedNetworkResponse> expectedNetworkResponses;
  final Map<int, NetworkFaultClass> networkFaultOverrides;
  final Set<int> networkIgnoreStatusCodes;
  final int networkSlowThresholdMs;
  final Set<String> ignoredEndpoints;
}

class SessionTimelineRollup {
  const SessionTimelineRollup({
    this.requestCount = 0,
    this.durationMs = 0,
    this.errorCount = 0,
    this.slowCount = 0,
  });

  factory SessionTimelineRollup._of(Iterable<SessionTimelineItem> items,
      {DateTime? from}) {
    var requests = 0, errors = 0, slow = 0;
    DateTime? start = from, end;
    for (final i in items) {
      if (i.isHttp) requests++;
      if (i.isError) errors++;
      if (i.isSlow) slow++;
      final s = i.startTime, e = i.endTime;
      if (s != null && (start == null || s.isBefore(start))) start = s;
      if (e != null && (end == null || e.isAfter(end))) end = e;
    }
    final ms =
        start == null || end == null ? 0 : end.difference(start).inMilliseconds;
    return SessionTimelineRollup(
      requestCount: requests,
      durationMs: ms < 0 ? 0 : ms,
      errorCount: errors,
      slowCount: slow,
    );
  }

  final int requestCount;
  final int durationMs;
  final int errorCount;
  final int slowCount;

  SessionTimelineStatus get status => errorCount > 0
      ? SessionTimelineStatus.error
      : slowCount > 0
          ? SessionTimelineStatus.slow
          : SessionTimelineStatus.ok;

  bool get hasProblems => status != SessionTimelineStatus.ok;
}

/// One entry in a visit's ordered list: a standalone item or a burst.
sealed class SessionTimelineEntry {
  const SessionTimelineEntry();

  List<SessionTimelineItem> get items;
  SessionTimelineItem get first => items.first;
}

class SessionTimelineItem extends SessionTimelineEntry {
  SessionTimelineItem._({
    required this.event,
    required this.index,
    required this.type,
    required this.isHttp,
    this.method,
    this.url,
    this.path,
    this.statusCode,
    this.traceId,
    this.actionName,
    this.screenRoute,
    this.startTime,
    this.endTime,
    this.durationMs,
    this.isError = false,
    this.isSlow = false,
    this.isExpected = false,
    this.expectedLabel,
    this.isSuppressed = false,
    String? backgroundReason,
    bool passive = false,
  })  : _backgroundReason = backgroundReason,
        _passive = passive;

  final Map<String, dynamic> event;
  final int index;
  final String type;
  final bool isHttp;
  final String? method;
  final String? url;
  final String? path;
  final int? statusCode;
  final String? traceId;
  final String? actionName;
  final String? screenRoute;

  /// Null when the event timestamp could not be parsed.
  final DateTime? startTime;
  final DateTime? endTime;

  /// Valid request duration; null when timing is unavailable.
  final int? durationMs;

  final bool isError;
  final bool isSlow;
  final bool isExpected;
  final String? expectedLabel;
  final bool isSuppressed;

  String? _backgroundReason;
  String? _finishedOnScreen;
  bool _passive;

  String? get backgroundReason => _backgroundReason;
  String? get finishedOnScreen => _finishedOnScreen;
  bool get isBackground => _backgroundReason != null;
  bool get finishedAfterLeave => _finishedOnScreen != null;
  bool get isProblem => isError || isSlow;
  bool get timingUnavailable => isHttp && durationMs == null;

  @override
  List<SessionTimelineItem> get items => [this];
}

class ActionBurst extends SessionTimelineEntry {
  const ActionBurst({
    required this.id,
    required this.kind,
    required this.label,
    required this.items,
    required this.rollup,
  });

  final String id;
  final ActionBurstKind kind;
  final String label;
  @override
  final List<SessionTimelineItem> items;
  final SessionTimelineRollup rollup;
}

class ScreenVisit {
  const ScreenVisit({
    required this.id,
    required this.kind,
    required this.label,
    required this.entries,
    required this.background,
    required this.rollup,
    this.route,
    this.startedAt,
    this.visitNumber,
    this.visitCount = 1,
    this.continued = false,
  });

  final String id;
  final ScreenVisitKind kind;
  final String label;
  final String? route;
  final DateTime? startedAt;
  final int? visitNumber;
  final int visitCount;
  final bool continued;
  final List<SessionTimelineEntry> entries;

  /// Quiet background/media requests shown in a collapsed pill.
  final List<SessionTimelineItem> background;
  final SessionTimelineRollup rollup;

  String? get visitLabel =>
      visitNumber != null && visitCount > 1 ? 'Visit #$visitNumber' : null;

  List<ActionBurst> get bursts => entries.whereType<ActionBurst>().toList();

  List<SessionTimelineItem> get items =>
      [for (final e in entries) ...e.items, ...background];
}

List<ScreenVisit> groupSessionTimeline({
  required List<Map<String, dynamic>> events,
  List<Map<String, dynamic>> screenTrail = const [],
  List<Map<String, dynamic>> screens = const [],
  SessionTimelineConfig config = const SessionTimelineConfig(),
  DateTime? sessionStartedAt,
  Duration idleGap = kSessionIdleGap,
  Duration burstWindow = kSessionBurstWindow,
}) {
  if (events.isEmpty) return const [];
  final sessionStart = sessionStartedAt?.toUtc();
  final ignored = {for (final e in config.ignoredEndpoints) normalizeRoute(e)}
    ..remove('');

  final items = [
    for (var i = 0; i < events.length; i++)
      _item(events[i], i, config, ignored, sessionStart),
  ]..sort(_byStart);
  _tagPolling(items);

  final timed = [
    for (final i in items)
      if (i.startTime != null) i
  ];
  final untimed = [
    for (final i in items)
      if (i.startTime == null) i
  ];

  final catalog = {
    for (final s in screens)
      normalizeScreenKey('${s['canonicalKey'] ?? ''}'): s,
  };
  String labelFor(String route) => _screenLabel(route, catalog);

  var navs = _navigations(screenTrail);
  if (navs.isEmpty) navs = _snapshotNavigations(timed);

  final segments = <_Segment>[];
  if (navs.isEmpty) {
    segments.add(_Segment(
        ScreenVisitKind.activity, '', null, timed.firstOrNull?.startTime));
    segments.first.items.addAll(timed);
  } else {
    if (sessionStart != null) {
      final carried = navs.lastIndexWhere((n) => n.at.isBefore(sessionStart));
      if (carried >= 0) {
        final c = navs[carried];
        navs = [
          (route: c.route, key: c.key, at: sessionStart),
          ...navs.skip(carried + 1)
        ];
      }
    }
    final carriedOver = sessionStart != null && navs.first.at == sessionStart;
    final counts = <String, int>{};
    for (final n in navs) {
      counts[n.key] = (counts[n.key] ?? 0) + 1;
    }
    final seen = <String, int>{};
    final visits = [
      for (final n in navs)
        _Segment(ScreenVisitKind.screen, labelFor(n.route), n.route, n.at)
          ..visitNumber = seen[n.key] = (seen[n.key] ?? 0) + 1
          ..visitCount = counts[n.key] ?? 1,
    ];
    final startup =
        _Segment(ScreenVisitKind.startup, 'App Startup', null, null);
    var v = -1;
    for (final item in timed) {
      final start = item.startTime ?? navs.first.at;
      while (v + 1 < navs.length && !navs[v + 1].at.isAfter(start)) {
        v++;
      }
      final target = v >= 0
          ? visits[v]
          : carriedOver
              ? visits.first
              : startup;
      target.items.add(item);
      final end = item.endTime;
      if (item.isHttp && end != null) {
        var f = v >= 0 ? v : (carriedOver ? 0 : -1);
        final origin = f;
        while (f + 1 < navs.length && !navs[f + 1].at.isAfter(end)) {
          f++;
        }
        if (f > origin) {
          final dest = visits[f];
          item._finishedOnScreen = dest.visitCount > 1 && dest.visitNumber != null
              ? '${dest.label} #${dest.visitNumber}'
              : dest.label;
        }
      }
    }
    if (startup.items.isNotEmpty) {
      startup.startedAt = startup.items.first.startTime;
      segments.add(startup);
    }
    segments.addAll(visits);
  }

  final split = <_Segment>[];
  for (final s in segments) {
    split.addAll(_splitIdle(s, idleGap));
  }
  split.last.items.addAll(untimed);

  var activity = 0;
  return [
    for (var i = 0; i < split.length; i++)
      _visit(
        split[i],
        _visitId(split[i], i),
        split[i].kind == ScreenVisitKind.activity
            ? 'Activity ${++activity}'
            : split[i].label,
        burstWindow,
      ),
  ];
}

String _visitId(_Segment s, int i) {
  final route = normalizeScreenKey(s.route ?? s.label);
  final t = s.startedAt?.toUtc().toIso8601String() ?? '$i';
  return '${s.kind.name}|$route|${s.visitNumber ?? 0}|$t|$i';
}

class _Segment {
  _Segment(this.kind, this.label, this.route, this.startedAt);

  final ScreenVisitKind kind;
  final String label;
  final String? route;
  DateTime? startedAt;
  int? visitNumber;
  int visitCount = 1;
  bool continued = false;
  final items = <SessionTimelineItem>[];
}

List<_Segment> _splitIdle(_Segment s, Duration idleGap) {
  final out = <_Segment>[];
  final cuts = <DateTime>[];
  DateTime? lastEnd;
  for (final i in s.items) {
    if (i._passive) continue;
    final start = i.startTime, end = i.endTime;
    if (start == null || end == null) continue;
    if (lastEnd != null && start.difference(lastEnd) > idleGap) {
      cuts.add(start);
      lastEnd = end;
      continue;
    }
    if (lastEnd == null || end.isAfter(lastEnd)) lastEnd = end;
  }
  if (cuts.isEmpty) return [s];
  final head = _Segment(s.kind, s.label, s.route, s.startedAt)
    ..visitNumber = s.visitNumber
    ..visitCount = s.visitCount;
  out.add(head);
  for (final c in cuts) {
    out.add(_Segment(s.kind, s.label, s.route, c)
      ..visitNumber = s.visitNumber
      ..visitCount = s.visitCount
      ..continued = s.kind != ScreenVisitKind.activity);
  }
  var k = 0;
  for (final i in s.items) {
    final start = i.startTime;
    while (start != null && k < cuts.length && !cuts[k].isAfter(start)) {
      k++;
    }
    out[k].items.add(i);
  }
  return out;
}

typedef _Nav = ({String route, String key, DateTime at});

String? _realScreenKey(String raw) {
  if (isUnnamedScreenRoute(raw)) return null;
  final key = normalizeScreenKey(raw);
  return key.isEmpty || isUnnamedScreenRoute(key) ? null : key;
}

List<_Nav> _navigations(List<Map<String, dynamic>> trail) {
  final steps = <({int i, String route, DateTime at, NavTransition nav})>[];
  for (var i = 0; i < trail.length; i++) {
    final s = trail[i];
    final at = _time(s['at']) ?? _time(s['timestamp']);
    final route = _str(s['route']) ?? _str(s['screenName']);
    if (at == null || route == null) continue;
    steps.add((i: i, route: route, at: at, nav: parseNavTransition(s)));
  }
  steps
      .sort((a, b) => a.at == b.at ? a.i.compareTo(b.i) : a.at.compareTo(b.at));

  final out = <_Nav>[];
  var overlay = false;
  for (final s in steps) {
    final key = _realScreenKey(s.route);
    if (key == null) {
      overlay = true;
      continue;
    }
    final last = out.lastOrNull;
    if (last != null && last.key == key) {
      final again = !overlay &&
          s.at.isAfter(last.at) &&
          (s.nav == NavTransition.push || s.nav == NavTransition.replace);
      if (!again) {
        overlay = false;
        continue;
      }
    }
    overlay = false;
    out.add((route: s.route, key: key, at: s.at));
  }
  return out;
}

List<_Nav> _snapshotNavigations(List<SessionTimelineItem> items) {
  List<_Nav> from(Iterable<SessionTimelineItem> source) {
    final out = <_Nav>[];
    for (final i in source) {
      final route = i.screenRoute, at = i.startTime;
      if (route == null || at == null) continue;
      final key = _realScreenKey(route);
      if (key == null || out.lastOrNull?.key == key) continue;
      out.add((route: route, key: key, at: at));
    }
    return out;
  }

  var navs = from(items.where((i) => !i.isHttp));
  if (navs.isEmpty) navs = from(items.where((i) => i.isHttp));
  final first = items.firstOrNull?.startTime;
  if (navs.isNotEmpty && first != null) {
    // A snapshot is not a navigation, so the first seen screen covers earlier activity.
    navs[0] = (route: navs[0].route, key: navs[0].key, at: first);
  }
  return navs;
}

SessionTimelineItem _item(
  Map<String, dynamic> e,
  int index,
  SessionTimelineConfig config,
  Set<String> ignored,
  DateTime? sessionStart,
) {
  final payload = e['payload'] is Map ? e['payload'] as Map : const {};
  final net = payload['network'] is Map ? payload['network'] as Map : const {};
  Object? f(String k) => e[k] ?? net[k];

  final type = _str(e['type']) ?? 'event';
  final netUrl = _str(e['networkUrl']) ?? _str(net['url']) ?? _str(net['path']);
  final methodRaw = _str(e['method']) ?? _str(net['method']);
  final errorLike = type == 'error' || type == 'crash' || type == 'log';
  final http = !errorLike &&
      (type == 'network' || (methodRaw != null && netUrl != null));
  final screen = payload['screen'] is Map ? payload['screen'] as Map : const {};
  final action = payload['action'];
  final url = http ? netUrl : null;
  final path = url == null ? null : _path(url);
  final method = http ? methodRaw?.toUpperCase() : null;
  final status = http ? int.tryParse('${f('statusCode') ?? ''}') : null;

  final end = _time(e['occurredAt']) ?? _time(e['timestamp']) ?? _time(e['at']);
  final duration = http ? _duration(f('durationMs')) : null;
  var start = end;
  if (duration != null && end != null) {
    start = end.subtract(Duration(milliseconds: duration));
    if (sessionStart != null &&
        start.isBefore(sessionStart) &&
        !end.isBefore(sessionStart)) {
      start = sessionStart;
    }
  }

  final ignoredByProject = e['ignoredByProject'] == true;
  var isError = false,
      isSlow = false,
      suppressed = ignoredByProject,
      passive = false;
  ExpectedNetworkResponse? expected;
  String? background;
  if (!http) {
    final level = (_str(e['level']) ?? _str(payload['level']))?.toLowerCase();
    isError = !ignoredByProject &&
        (type == 'error' ||
            type == 'crash' ||
            (type == 'log' && level == 'error'));
    final sessionAction =
        _str(e['sessionAction']) ?? (action is String ? action : null);
    passive = type == 'session' &&
        (sessionAction == 'heartbeat' || sessionAction == 'end');
  } else {
    final error = _str(f('error'));
    final errorType = _str(f('errorType'));
    final hasResponse = _bool(f('hasResponse'));
    final online = _bool(f('deviceOnline'));
    final storedKind = _str(e['failureKind']);
    final network = <String, dynamic>{
      if (status != null) 'statusCode': status,
      if (hasResponse != null) 'hasResponse': hasResponse,
      if (error != null) 'error': error,
      if (errorType != null) 'errorType': errorType,
      if (online != null) 'deviceOnline': online,
      if (net['failure'] is Map)
        'failure': net['failure']
      else if (storedKind != null)
        'failure': {'kind': storedKind},
    };
    // Older responses carry no failure details, so a missing status there is unknown.
    final known = network.keys.any((k) => k != 'deviceOnline');
    if (known) {
      expected = matchExpectedNetworkResponse(
        rules: config.expectedNetworkResponses,
        method: method,
        url: url,
        statusCode: status,
        hasResponse: hasResponse ?? status != null,
        errorType: errorType,
        error: error,
        failureKind: inferNetworkFailureKind(network),
      );
    }
    final route = normalizeRoute(url ?? '');
    final ignoredEndpoint = route.isNotEmpty && ignored.contains(route);
    suppressed = suppressed ||
        expected != null ||
        ignoredEndpoint ||
        (status != null && config.networkIgnoreStatusCodes.contains(status));
    if (!suppressed) {
      final override =
          status != null && config.networkFaultOverrides.containsKey(status);
      if (override) {
        isError = known &&
            classifyNetworkFault(network,
                    faultOverrides: config.networkFaultOverrides)
                .operationalError;
      } else if (known) {
        isError = (status != null && status >= 400) ||
            _transportFailure(hasResponse, status, error, errorType, network);
      }
      isSlow = duration != null && duration >= config.networkSlowThresholdMs;
    }
    background = ignoredEndpoint || expected != null
        ? 'configured'
        : _backgroundReason(
            method,
            path ?? '',
            _str(e['contentType']) ??
                _str(net['contentType']) ??
                _str(net['content-type']));
    passive = background != null;
  }
  final expectedLabel = expected?.displayLabel;

  return SessionTimelineItem._(
    event: e,
    index: index,
    type: type,
    isHttp: http,
    method: method,
    url: url,
    path: path,
    statusCode: status,
    traceId: _str(f('traceId')) ?? _str(payload['traceId']),
    actionName: http
        ? null
        : _str(e['actionName']) ??
            (action is Map ? _str(action['name']) : null),
    screenRoute: _str(e['screenRoute']) ??
        _str(screen['currentRoute']) ??
        _str(e['screenName']) ??
        _str(screen['screenName']) ??
        (!http && !e.containsKey('screenRoute') ? _str(e['route']) : null),
    startTime: start,
    endTime: end,
    durationMs: duration,
    isError: isError,
    isSlow: isSlow,
    isExpected: expected != null,
    expectedLabel:
        expectedLabel == null || expectedLabel.isEmpty ? null : expectedLabel,
    isSuppressed: suppressed,
    backgroundReason: background,
    passive: passive,
  );
}

const _mediaExts = [
  '.png',
  '.jpg',
  '.jpeg',
  '.gif',
  '.webp',
  '.svg',
  '.ico',
  '.avif',
  '.mp4',
  '.webm',
  '.mp3',
  '.woff',
  '.woff2',
  '.ttf',
  '.otf',
  '.css',
  '.js',
  '.mjs',
];
const _mediaPrefixes = ['image/', 'video/', 'audio/', 'font/'];
const _assetTokens = {
  'image',
  'photo',
  'avatar',
  'picture',
  'thumbnail',
  'logo'
};
const _keepAliveTokens = {'heartbeat', 'ping'};
const _writeMethods = {'POST', 'PUT', 'PATCH', 'DELETE'};

bool _isRead(SessionTimelineItem i) =>
    i.method == null || i.method == 'GET' || i.method == 'HEAD';

bool _transportFailure(
  bool? hasResponse,
  int? status,
  String? error,
  String? errorType,
  Map<String, dynamic> network,
) {
  if (hasResponse == false) return true;
  final kind = inferNetworkFailureKind(network);
  if (kind != null &&
      kind != 'http_error' &&
      (kNetworkFailureKinds.contains(kind) || kind == 'unknown')) {
    return status == null || hasResponse != true;
  }
  if (status == null &&
      ((error != null && error.isNotEmpty) ||
          (errorType != null && errorType.isNotEmpty))) {
    return true;
  }
  return false;
}

bool _writeItem(SessionTimelineItem i) => _writeMethods.contains(i.method);

bool _coupledRead(SessionTimelineItem read, SessionTimelineItem write) {
  final rt = read.traceId, wt = write.traceId;
  if (rt != null && wt != null && rt == wt) return true;
  final rs = read.startTime, ws = write.startTime;
  if (rs == null || ws == null || rs.isBefore(ws)) return false;
  if (rs.difference(ws) <= kSessionWriteReadWindow) return true;
  final we = write.endTime;
  if (we != null && !rs.isBefore(we) && rs.difference(we) <= kSessionWriteReadWindow) {
    return true;
  }
  return false;
}

String? _backgroundReason(String? method, String path, String? contentType) {
  final ct = (contentType ?? '').toLowerCase().trim();
  final lower = path.toLowerCase();
  if (_mediaPrefixes.any(ct.startsWith) ||
      ct.startsWith('text/css') ||
      ct.contains('javascript') ||
      ct.contains('ecmascript') ||
      _mediaExts.any(lower.endsWith)) {
    return 'media';
  }
  final tokens = _tokens(path);
  if ((method == 'GET' || method == 'HEAD') &&
      tokens.any(_assetTokens.contains)) return 'media';
  if (lower.contains('refresh-token') ||
      lower.contains('refresh_token') ||
      tokens.any(_keepAliveTokens.contains)) {
    return 'keepalive';
  }
  return null;
}

void _tagPolling(List<SessionTimelineItem> items) {
  final byRoute = <String, List<SessionTimelineItem>>{};
  for (final i in items) {
    if (!i.isHttp ||
        i.startTime == null ||
        !(i.method == 'GET' || i.method == 'HEAD')) continue;
    final r = normalizeRoute(i.url ?? '');
    if (r.isNotEmpty) (byRoute[r] ??= []).add(i);
  }
  for (final group in byRoute.values) {
    if (group.length < 3) continue;
    final gaps = [
      for (var k = 1; k < group.length; k++)
        (group[k].startTime ?? DateTime(0))
            .difference(group[k - 1].startTime ?? DateTime(0))
            .inMilliseconds,
    ];
    if (gaps.any((g) => g < 5000)) continue;
    final sorted = [...gaps]..sort();
    final mid = sorted.length ~/ 2;
    final median = sorted.length.isOdd
        ? sorted[mid].toDouble()
        : (sorted[mid - 1] + sorted[mid]) / 2;
    if (gaps.any((g) => (g - median).abs() > median * 0.5)) continue;
    for (final i in group) {
      i._backgroundReason ??= 'polling';
      i._passive = true;
    }
  }
}

class _Burst {
  _Burst(this.kind, this.lead) : members = [lead];
  final ActionBurstKind kind;
  final SessionTimelineItem lead;
  final List<SessionTimelineItem> members;

  DateTime get start => members
      .map((m) => m.startTime)
      .whereType<DateTime>()
      .reduce((a, b) => a.isBefore(b) ? a : b);
  DateTime get end => members
      .map((m) => m.endTime)
      .whereType<DateTime>()
      .reduce((a, b) => a.isAfter(b) ? a : b);
}

ScreenVisit _visit(_Segment s, String id, String label, Duration window) {
  final background = <SessionTimelineItem>[];
  final standalone = <SessionTimelineItem>[];
  final requests = <SessionTimelineItem>[];
  final actions = <SessionTimelineItem>[];
  final logs = <SessionTimelineItem>[];
  for (final i in s.items) {
    if (i.isBackground && !i.isProblem) {
      background.add(i);
    } else if (i.isBackground || i.startTime == null) {
      standalone.add(i);
    } else if (i.isHttp) {
      requests.add(i);
    } else if (i.actionName != null) {
      actions.add(i);
    } else if (i.type == 'log' || i.type == 'error' || i.type == 'crash') {
      logs.add(i);
    } else {
      standalone.add(i);
    }
  }

  requests.sort(_byStart);
  final bursts = <_Burst>[];
  final used = <SessionTimelineItem>{};

  final writes = [for (final r in requests) if (_writeItem(r)) r];
  for (final w in writes) {
    bursts.add(_Burst(ActionBurstKind.action, w));
    used.add(w);
  }
  for (final r in requests) {
    if (used.contains(r) || !_isRead(r)) continue;
    SessionTimelineItem? nearest;
    for (final w in writes) {
      final ws = w.startTime, rs = r.startTime;
      if (ws == null || rs == null || ws.isAfter(rs)) continue;
      if (nearest == null || ws.isAfter(nearest.startTime!)) nearest = w;
    }
    if (nearest == null || !_coupledRead(r, nearest)) continue;
    final burst = bursts.firstWhere((b) => identical(b.lead, nearest));
    burst.members.add(r);
    used.add(r);
  }

  final segStart = s.startedAt;
  if (s.kind == ScreenVisitKind.screen && !s.continued && segStart != null) {
    _Burst? load;
    for (final r in requests) {
      if (used.contains(r) || !_isRead(r) || r.startTime == null) continue;
      if (r.startTime!.difference(segStart) > window) continue;
      used.add(r);
      if (load == null) {
        load = _Burst(ActionBurstKind.screenLoad, r);
        bursts.add(load);
      } else {
        load.members.add(r);
      }
    }
  }

  final leftover = [for (final r in requests) if (!used.contains(r)) r];
  _Burst? reads;
  SessionTimelineItem? prevRead;
  for (final r in leftover) {
    final start = r.startTime ?? DateTime(0);
    final prevEnd = prevRead?.endTime ?? prevRead?.startTime;
    final near = prevEnd != null && start.difference(prevEnd) <= window;
    if (reads != null && near) {
      reads.members.add(r);
    } else {
      bursts.add(reads = _Burst(ActionBurstKind.read, r));
    }
    prevRead = r;
  }

  for (final a in actions) {
    final at = a.startTime ?? DateTime(0);
    final next = bursts.where((b) {
      final gap = b.start.difference(at);
      return !gap.isNegative && gap <= window;
    }).firstOrNull;
    if (next != null) {
      next.members.add(a);
    } else {
      standalone.add(a);
    }
  }

  final spans = [for (final b in bursts) (b: b, start: b.start, end: b.end)];
  for (final l in logs) {
    final at = l.startTime ?? DateTime(0);
    _Burst? target = l.traceId == null
        ? null
        : bursts
            .where((b) => b.members.any((m) => m.traceId == l.traceId))
            .firstOrNull;
    if (target == null) {
      Duration? best;
      for (final sp in spans) {
        final d = at.isBefore(sp.start)
            ? sp.start.difference(at)
            : at.isAfter(sp.end)
                ? at.difference(sp.end)
                : Duration.zero;
        if (d <= window && (best == null || d < best)) {
          best = d;
          target = sp.b;
        }
      }
    }
    if (target != null) {
      target.members.add(l);
    } else {
      standalone.add(l);
    }
  }

  final entries = <SessionTimelineEntry>[...standalone];
  for (final b in bursts) {
    final members = b.members..sort(_byStart);
    entries.add(ActionBurst(
      id: '$id-burst-${b.kind.name}-${b.lead.index}',
      kind: b.kind,
      label: b.kind == ActionBurstKind.screenLoad
          ? 'Screen Load'
          : b.kind == ActionBurstKind.read
              ? 'Requests'
              : _burstLabel(b.lead),
      items: List.unmodifiable(members),
      rollup: SessionTimelineRollup._of(members),
    ));
  }
  entries.sort((a, b) => _byStart(a.first, b.first));

  return ScreenVisit(
    id: id,
    kind: s.kind,
    label: label,
    route: s.route,
    startedAt: s.startedAt,
    visitNumber: s.visitNumber,
    visitCount: s.visitCount,
    continued: s.continued,
    entries: List.unmodifiable(entries),
    background: List.unmodifiable(background),
    rollup: SessionTimelineRollup._of(s.items, from: s.startedAt),
  );
}

final _versionSeg = RegExp(r'^v\d+(\.\d+)*$', caseSensitive: false);
const _genericApiSegs = {'api', 'rest', 'public', 'service', 'services'};

String _burstLabel(SessionTimelineItem i) {
  final segs = [
    for (final s in (i.path ?? '').split('/'))
      if (s.isNotEmpty) _decode(s),
  ];
  final meaningful = segs.lastWhere(
    (s) =>
        !isDynamicSegment(s) &&
        s != ':id' &&
        !_versionSeg.hasMatch(s) &&
        !_genericApiSegs.contains(s.toLowerCase()),
    orElse: () => segs.lastOrNull ?? i.path ?? 'request',
  );
  return i.method == null ? meaningful : '${i.method} $meaningful';
}

String _screenLabel(String route, Map<String, Map<String, dynamic>> catalog) {
  var key = normalizeScreenKey(route);
  var source = route;
  var entry = catalog[key];
  final alias = _str(entry?['aliasOf']);
  if (alias != null && entry?['aliasConfirmed'] == true) {
    key = normalizeScreenKey(alias);
    source = alias;
    entry = catalog[key];
  }
  final name = _str(entry?['displayName']);
  if (name != null) {
    String bare(String s) => s.startsWith('/') ? s.substring(1) : s;
    final n = normalizeScreenKey(name);
    if (bare(n) != bare(key) && bare(n) != bare(normalizeScreenKey(route)))
      return name;
  }
  return _humanize(source);
}

String _humanize(String route) {
  final clean = route.trim().split('?').first.split('#').first;
  final segs = [
    for (final s in clean.split('/'))
      if (s.trim().isNotEmpty) _decode(s.trim()),
  ];
  if (segs.isEmpty) return clean.isEmpty ? route : clean;
  final seg = segs.lastWhere(
      (s) => !isDynamicSegment(s) && s != ':id' && s != '{id}',
      orElse: () => segs.last);
  final words = seg
      .replaceAllMapped(RegExp(r'([a-z0-9])([A-Z])'), (m) => '${m[1]} ${m[2]}')
      .replaceAllMapped(
          RegExp(r'([A-Z]+)([A-Z][a-z])'), (m) => '${m[1]} ${m[2]}')
      .split(RegExp(r'[_\-\s]+'))
      .where((w) => w.isNotEmpty)
      .toList();
  if (words.length > 1 &&
      const {'screen', 'page', 'view'}.contains(words.last.toLowerCase())) {
    words.removeLast();
  }
  if (words.isEmpty) return seg;
  return words
      .map((w) => RegExp(r'^[A-Za-z]').hasMatch(w)
          ? w[0].toUpperCase() + w.substring(1).toLowerCase()
          : w)
      .join(' ');
}

List<String> _tokens(String path) => path
    .replaceAllMapped(RegExp(r'([a-z0-9])([A-Z])'), (m) => '${m[1]} ${m[2]}')
    .toLowerCase()
    .split(RegExp(r'[/_\-.\s]+'))
    .where((t) => t.isNotEmpty)
    .toList();

String _path(String url) {
  final noQuery = url.split('?').first.split('#').first;
  final scheme = noQuery.indexOf('://');
  if (scheme < 0) return noQuery;
  final slash = noQuery.indexOf('/', scheme + 3);
  return slash < 0 ? '/' : noQuery.substring(slash);
}

String _decode(String s) {
  if (!s.contains('%')) return s;
  try {
    return Uri.decodeComponent(s);
  } catch (_) {
    return s;
  }
}

int _byStart(SessionTimelineItem a, SessionTimelineItem b) {
  final x = a.startTime, y = b.startTime;
  if (x == null && y == null) return a.index.compareTo(b.index);
  if (x == null) return 1;
  if (y == null) return -1;
  final c = x.compareTo(y);
  return c != 0 ? c : a.index.compareTo(b.index);
}

DateTime? _time(Object? v) => switch (v) {
      DateTime d => d.toUtc(),
      String s => DateTime.tryParse(s)?.toUtc(),
      _ => null,
    };

int? _duration(Object? v) {
  final n = v is num ? v : num.tryParse('${v ?? ''}'.trim());
  if (n == null ||
      !n.isFinite ||
      n < 0 ||
      n > kSessionMaxRequestDuration.inMilliseconds) return null;
  return n.round();
}

String? _str(Object? v) {
  if (v == null) return null;
  final s = v.toString().trim();
  return s.isEmpty ? null : s;
}

bool? _bool(Object? v) => switch (v) {
      bool b => b,
      'true' => true,
      'false' => false,
      _ => null,
    };
