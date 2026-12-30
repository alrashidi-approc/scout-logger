import 'package:scout_models/scout_models.dart';

import 'dates.dart';
import 'redaction.dart';

const kSessionFilterCursorPrefix = 'f:';
const kSessionCandidateBatch = 100;
const kSessionEventsCap = 100;

final _sessionId = RegExp(r'^[A-Za-z0-9_-]+$');
final _methods = {'GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'HEAD'};
final _writes = {'POST', 'PUT', 'PATCH', 'DELETE'};
final _fold = RegExp(r'[\s_\-]+');
const _genericSegs = {'api', 'rest', 'public', 'service', 'services'};

class SessionListFilter {
  const SessionListFilter({
    this.screen,
    this.endpoint,
    this.method,
    this.session,
    this.hideEmpty = false,
  });

  final String? screen;
  final String? endpoint;
  final String? method;
  final String? session;
  final bool hideEmpty;

  bool get active =>
      screen != null || endpoint != null || session != null || hideEmpty;
}

SessionListFilter parseSessionListFilter(Map<String, String> q) {
  String? bounded(String key, int min, int max) {
    final raw = q[key]?.trim();
    if (raw == null || raw.isEmpty) return null;
    if (raw.length < min || raw.length > max) {
      throw FormatException('$key must be $min–$max characters');
    }
    return raw;
  }

  final screen = bounded('screen', 3, 100);
  var endpoint = q['endpoint']?.trim();
  String? method;
  if (endpoint != null && endpoint.isNotEmpty) {
    endpoint = endpoint.split('?').first.split('#').first.trim();
    final sp = endpoint.indexOf(' ');
    if (sp > 0) {
      final m = endpoint.substring(0, sp).toUpperCase();
      if (_methods.contains(m)) {
        method = m;
        endpoint = endpoint.substring(sp + 1).trim();
      }
    }
    if (endpoint.length < 3 || endpoint.length > 120) {
      throw const FormatException('endpoint must be 3–120 characters');
    }
  } else {
    endpoint = null;
  }

  final session = bounded('session', 4, 64);
  if (session != null && !_sessionId.hasMatch(session)) {
    throw const FormatException(
        'session may only contain letters, digits, - and _');
  }

  final hide = q['hideEmpty']?.toLowerCase();
  if (hide != null && hide.isNotEmpty && hide != 'true' && hide != 'false') {
    throw const FormatException('hideEmpty must be true or false');
  }

  return SessionListFilter(
    screen: screen,
    endpoint: endpoint,
    method: method,
    session: session,
    hideEmpty: hide == 'true',
  );
}

TimeWindow boundSessionFilterWindow(TimeWindow w) {
  final now = DateTime.now().toUtc();
  final since = w.since == null
      ? now.subtract(const Duration(days: 7))
      : DateTime.parse(w.since!).toUtc();
  final until = w.until == null ? now : DateTime.parse(w.until!).toUtc();
  if (until.difference(since) > const Duration(days: 7, seconds: 2)) {
    throw const FormatException('Choose a period of 7 days or less');
  }
  return TimeWindow(
      since: since.toIso8601String(), until: until.toIso8601String());
}

String escapeLike(String raw) =>
    raw.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_');

String encodeFilteredSessionCursor(DateTime at, String id) =>
    '$kSessionFilterCursorPrefix${at.toUtc().toIso8601String()}|$id';

({DateTime at, String id})? parseFilteredSessionCursor(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  if (!raw.startsWith(kSessionFilterCursorPrefix)) {
    throw const FormatException('Invalid session cursor');
  }
  final i = raw.indexOf('|');
  if (i <= kSessionFilterCursorPrefix.length || i == raw.length - 1) {
    throw const FormatException('Invalid session cursor');
  }
  final at =
      DateTime.tryParse(raw.substring(kSessionFilterCursorPrefix.length, i));
  if (at == null) throw const FormatException('Invalid session cursor');
  return (at: at.toUtc(), id: raw.substring(i + 1));
}

String foldScreen(String raw) => raw
    .split('?')
    .first
    .split('#')
    .first
    .toLowerCase()
    .replaceAll(_fold, '')
    .replaceAll('/', '');

Set<String> screenKeysForQuery(
    String query, List<Map<String, dynamic>> labels) {
  final q = foldScreen(query);
  final keys = <String>{};
  for (final row in labels) {
    final key = '${row['canonicalKey'] ?? ''}';
    final name = '${row['displayName'] ?? ''}';
    final alias =
        row['aliasConfirmed'] == true ? '${row['aliasOf'] ?? ''}' : '';
    if (foldScreen(key).contains(q) ||
        foldScreen(name).contains(q) ||
        (alias.isNotEmpty && foldScreen(alias).contains(q))) {
      if (key.isNotEmpty) keys.add(normalizeScreenKey(key));
      if (alias.isNotEmpty) keys.add(normalizeScreenKey(alias));
    }
  }
  return keys;
}

bool sessionMatchesScreen({
  required String query,
  required Set<String> keys,
  required Iterable<String?> screens,
  required Iterable<String> trail,
}) {
  final q = foldScreen(query);
  bool hit(String? raw) {
    if (raw == null || raw.isEmpty) return false;
    if (foldScreen(raw).contains(q)) return true;
    final key = normalizeScreenKey(raw);
    return keys.contains(key);
  }

  return screens.any(hit) || trail.any(hit);
}

String endpointPath(String route) {
  final clean = route.split('?').first.split('#').first;
  final slash = clean.indexOf('/');
  if (slash >= 0) return clean.substring(slash);
  return clean.startsWith('/') ? clean : '';
}

bool eventMatchesEndpoint({
  required String fragment,
  String? method,
  required String type,
  String? route,
  String? eventMethod,
}) {
  final http = type == 'network' || (type == 'span' && eventMethod != null);
  if (!http || route == null || route.isEmpty) return false;
  if (method != null && (eventMethod ?? '').toUpperCase() != method) {
    return false;
  }
  return endpointPath(route).toLowerCase().contains(fragment.toLowerCase());
}

bool sessionMatchesEndpoint({
  required String fragment,
  String? method,
  required Iterable<({String type, String? route, String? method})> events,
}) {
  for (final e in events) {
    if (eventMatchesEndpoint(
      fragment: fragment,
      method: method,
      type: e.type,
      route: e.route,
      eventMethod: e.method,
    )) {
      return true;
    }
  }
  return false;
}

String writeLabel(String path, String method) {
  final segs = [
    for (final s in path.split('/'))
      if (s.isNotEmpty) s,
  ];
  for (var i = segs.length - 1; i >= 0; i--) {
    final s = segs[i];
    if (isDynamicSegment(s) ||
        s == ':id' ||
        (s.startsWith('{') && s.endsWith('}')) ||
        RegExp(r'^v\d+(\.\d+)*$', caseSensitive: false).hasMatch(s) ||
        _genericSegs.contains(s.toLowerCase())) {
      continue;
    }
    return s;
  }
  return method;
}

class _ScanClass {
  _ScanClass(this.event, this.http, this.path, this.screenOpen);
  final SessionScanEvent event;
  final SessionHttpClass http;
  final String path;
  final bool screenOpen;

  String get method => (event.method ?? '').toUpperCase();
  String get key => '$method ${normalizeRoute(path)}';
  bool get write => _writes.contains(method);
  bool get eligibleWrite =>
      write &&
      !http.isExpected &&
      !http.isSuppressed &&
      http.backgroundReason == null;
}

Map<String, dynamic>? sessionMainAction({
  required List<SessionScanEvent> events,
  required SessionTimelineConfig config,
  required Set<String> extraKeys,
  DateTime? sessionStartedAt,
  String? endpoint,
  String? method,
}) {
  final classified = _classifyScan(events, config, sessionStartedAt);
  if (endpoint != null) {
    return _endpointAction(
      classified,
      extraKeys: extraKeys,
      endpoint: endpoint,
      method: method,
    );
  }

  final writes = [
    for (final c in classified)
      if (c.eligibleWrite) c
  ];
  if (writes.isEmpty) return _screenFallback(events, extraKeys);

  _ScanClass latest(Iterable<_ScanClass> xs) =>
      xs.reduce((a, b) => a.event.at.isAfter(b.event.at) ? a : b);

  final failed = [
    for (final w in writes)
      if (w.http.isError) w
  ];
  final user = [
    for (final w in writes)
      if (!w.http.isError && !w.screenOpen) w
  ];
  final open = [
    for (final w in writes)
      if (!w.http.isError && w.screenOpen) w
  ];
  final pick = failed.isNotEmpty
      ? latest(failed)
      : user.isNotEmpty
          ? latest(user)
          : latest(open);
  return _actionOf(pick, writes, extraKeys);
}

List<_ScanClass> _classifyScan(
  List<SessionScanEvent> events,
  SessionTimelineConfig config,
  DateTime? sessionStartedAt,
) {
  final ordered = [...events]..sort((a, b) => a.at.compareTo(b.at));
  var segmentStart = sessionStartedAt ?? ordered.firstOrNull?.at;
  String? currentScreen;
  final out = <_ScanClass>[];
  for (final e in ordered) {
    final screen = e.screen ?? (e.type == 'network' ? null : e.route);
    if (screen != null && screen.isNotEmpty && screen != currentScreen) {
      if (currentScreen != null) segmentStart = e.at;
      currentScreen = screen;
    }
    if (e.type != 'network' && e.type != 'span') continue;
    final path = endpointPath(e.route ?? '');
    if (path.isEmpty) continue;
    final http = classifySessionHttp(
      config: config,
      method: e.method,
      url: path,
      path: path,
      status: e.statusCode,
      contentType: e.contentType,
      error: e.error,
      failureKind: e.failureKind,
    );
    final start = segmentStart;
    final open = start != null &&
        !e.at.isBefore(start) &&
        e.at.difference(start) <= kSessionOpenWriteWindow;
    out.add(_ScanClass(e, http, path, open));
  }
  return out;
}

Map<String, dynamic>? _endpointAction(
  List<_ScanClass> classified, {
  required Set<String> extraKeys,
  required String endpoint,
  String? method,
}) {
  final matches = [
    for (final c in classified)
      if (eventMatchesEndpoint(
        fragment: endpoint,
        method: method,
        type: c.event.type,
        route: c.event.route,
        eventMethod: c.event.method,
      ))
        c
  ];
  if (matches.isEmpty) return null;

  _ScanClass latest(Iterable<_ScanClass> xs) =>
      xs.reduce((a, b) => a.event.at.isAfter(b.event.at) ? a : b);
  final failed = [
    for (final m in matches)
      if (m.http.isError && !m.http.isExpected && !m.http.isSuppressed) m
  ];
  final live = [
    for (final m in matches)
      if (m.http.backgroundReason == null) m
  ];
  final pick = failed.isNotEmpty
      ? latest(failed)
      : live.isNotEmpty
          ? latest(live)
          : latest(matches);
  return _actionOf(pick, matches, extraKeys);
}

Map<String, dynamic> _actionOf(
  _ScanClass pick,
  List<_ScanClass> pool,
  Set<String> extraKeys,
) {
  final group = [
    for (final w in pool)
      if (w.key == pick.key) w
  ];
  final result = pick.http.isExpected
      ? 'expected'
      : pick.http.isSuppressed
          ? 'ignored'
          : pick.http.isError
              ? 'failed'
              : (pick.event.statusCode == null ? 'unknown' : 'ok');
  var label = writeLabel(pick.path, pick.event.method ?? '');
  if (group.length > 1) label = '$label ×${group.length}';
  return {
    'label': redactText(label, extraKeys: extraKeys),
    'method': pick.event.method,
    'statusCode': pick.event.statusCode,
    'result': result,
    'count': group.length,
  };
}

Map<String, dynamic>? _screenFallback(
  List<SessionScanEvent> events,
  Set<String> extraKeys,
) {
  for (final e in events.reversed) {
    final screen = e.screen ?? (e.type == 'network' ? null : e.route);
    if (screen == null || screen.isEmpty) continue;
    return {
      'label': redactText(screen.split('?').first, extraKeys: extraKeys),
      'result': 'screen',
    };
  }
  return null;
}

int sessionDisplayDurationMs({
  required DateTime startedAt,
  DateTime? endedAt,
  DateTime? lastSeenAt,
  DateTime? latestEventAt,
  int? storedMs,
}) {
  var end = startedAt;
  for (final t in [endedAt, lastSeenAt, latestEventAt]) {
    if (t != null && t.isAfter(end)) end = t;
  }
  final computed = end.difference(startedAt).inMilliseconds;
  final stored = storedMs ?? 0;
  return computed > stored ? computed : stored;
}

bool hideEmptySession({
  required bool open,
  required int durationMs,
  required bool hasFailure,
}) =>
    !open && !hasFailure && durationMs < 1000;

class SessionScanEvent {
  SessionScanEvent({
    required this.type,
    required this.at,
    this.route,
    this.statusCode,
    this.contentType,
    this.level,
    this.method,
    this.screen,
    this.isError = false,
    this.failureKind,
    this.error,
  });

  final String type;
  final DateTime at;
  final String? route;
  final int? statusCode;
  final String? contentType;
  final String? level;
  final String? method;
  final String? screen;
  final bool isError;
  final String? failureKind;
  final String? error;
}
