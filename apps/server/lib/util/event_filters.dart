/// SQL ↔ Dart duals: edit both sides (+ a migration if it backs a generated column).
library;

import 'package:scout_models/scout_models.dart'
    show apiEndpointPath, isExpectedOrNonOperationalNetwork;

/// SQL fragment — append as `AND $sqlHideSessionHeartbeat` on events queries.
/// Matches the `WHERE NOT is_heartbeat` partial indexes (016) verbatim.
const sqlHideSessionHeartbeat = 'NOT is_heartbeat';

bool isSessionHeartbeat(String type, Map<String, dynamic> payload) =>
    type == 'session' && payload['action']?.toString() == 'heartbeat';

/// Soft failures clients often send as `crash` with `level=error` (PlatformException,
/// TimeoutException). Keep true fatals as `crash` so Issues "Crash" = `type == crash`.
String canonicalIssueEventType(String type, Map<String, dynamic> payload) {
  if (type != 'crash') return type;
  final level = (payload['level']?.toString() ?? '').toLowerCase();
  if (level == 'fatal') return 'crash';
  if (level == 'error' || level == 'warning' || level == 'info') return 'error';
  final msg = payload['message']?.toString() ?? '';
  if (RegExp(r'PlatformException|TimeoutException', caseSensitive: false)
      .hasMatch(msg)) {
    return 'error';
  }
  return 'crash';
}

/// Routine lifecycle noise — hide in Focus view; still visible in All / Grouped.
const sqlIsRoutineEvent = '''
(
  (
    type = 'session'
    AND LOWER(COALESCE(payload->>'action', '')) IN (
      'start', 'end', 'session_start', 'session_end'
    )
  )
  OR (
    type IN ('log', 'session')
    AND (
      LOWER(COALESCE(payload->>'action', '')) IN (
        'session_start', 'session_end',
        'app_background', 'app_foreground', 'app_resumed', 'app_paused',
        'app_backgrounded', 'app_foregrounded'
      )
      OR LOWER(TRIM(COALESCE(message, ''))) IN (
        'session_start', 'session_end', 'session start', 'session end',
        'app backgrounded', 'app foregrounded', 'app resumed', 'app paused'
      )
      OR LOWER(TRIM(COALESCE(message, ''))) ~
        '^(session[ _-]?(start|end)|app (backgrounded|foregrounded|resumed|paused))\$'
    )
  )
)
''';

/// Append as `AND $sqlFocusWorthyEvent` when view=focus.
const sqlFocusWorthyEvent = 'NOT $sqlIsRoutineEvent';

/// Raw events eligible for routine retention (logs, sessions, spans, success network).
/// Keeps errors, crashes, and issue-linked rows for [errorDays].
const sqlRoutineRetentionEvent = '''
(
  issue_id IS NULL
  AND NOT is_error
  AND NOT is_heartbeat
)
''';

/// Raw events eligible for error retention when errorDays > 0.
const sqlErrorRetentionEvent = '(is_error OR issue_id IS NOT NULL)';

/// Stable bucket key for Grouped events view (ephemeral API rollup).
String sqlEventGroupKey({String alias = '', String payload = 'payload'}) {
  final p = alias.isEmpty ? '' : '$alias.';
  return '''
CASE
  WHEN ${p}issue_id IS NOT NULL THEN 'issue|' || ${p}issue_id::text
  WHEN ${p}type = 'network' THEN
    'network|' || UPPER(COALESCE(${p}payload->'network'->>'method', 'GET')) || '|' ||
    SPLIT_PART(COALESCE($payload->'network'->>'url', $payload->'network'->>'path', ${p}route, ''), '?', 1)
  ELSE
    ${p}type || '|' || LOWER(LEFT(TRIM(BOTH FROM COALESCE(
      NULLIF(${p}payload->>'action', ''),
      NULLIF(${p}message, ''),
      ${p}type
    )), 160))
END''';
}

/// Mirror of [sqlIsRoutineEvent] for unit tests / clients.
bool isRoutineEvent(String type, Map<String, dynamic> payload,
    {String? message}) {
  if (isSessionHeartbeat(type, payload)) return true;
  final action = (payload['action']?.toString() ?? '').toLowerCase().trim();
  final msg =
      (message ?? payload['message']?.toString() ?? '').toLowerCase().trim();
  const sessionActions = {'start', 'end', 'session_start', 'session_end'};
  const lifeActions = {
    'session_start',
    'session_end',
    'app_background',
    'app_foreground',
    'app_resumed',
    'app_paused',
    'app_backgrounded',
    'app_foregrounded',
  };
  const lifeMessages = {
    'session_start',
    'session_end',
    'session start',
    'session end',
    'app backgrounded',
    'app foregrounded',
    'app resumed',
    'app paused',
  };
  if (type == 'session' && sessionActions.contains(action)) return true;
  if (type == 'log' || type == 'session') {
    if (lifeActions.contains(action) || lifeMessages.contains(msg)) return true;
    if (RegExp(
            r'^(session[ _-]?(start|end)|app (backgrounded|foregrounded|resumed|paused))$')
        .hasMatch(msg)) {
      return true;
    }
  }
  return false;
}

String eventGroupKey({
  required String type,
  String? issueId,
  String? message,
  Map<String, dynamic>? payload,
}) {
  final p = payload ?? const <String, dynamic>{};
  if (issueId != null && issueId.isNotEmpty) return 'issue|$issueId';
  if (type == 'network') {
    final network = p['network'] is Map
        ? Map<String, dynamic>.from(p['network'] as Map)
        : p;
    final method = (network['method']?.toString() ?? 'GET').toUpperCase();
    final url =
        (network['url'] ?? network['path'] ?? '').toString().split('?').first;
    return 'network|$method|$url';
  }
  final action = p['action']?.toString().trim();
  final title = (action != null && action.isNotEmpty)
      ? action
      : (message ?? p['message']?.toString() ?? type);
  final clipped = title.length > 160 ? title.substring(0, 160) : title;
  return '$type|${clipped.toLowerCase()}';
}

/// True failures only — generated column (023), matches `events_project_error`.
/// Keep 023_is_error_expected_network.sql in sync with [isErrorEvent].
String sqlIsErrorEvent({String alias = ''}) =>
    '${alias.isEmpty ? '' : '$alias.'}is_error';

/// Successful outcomes — generated column (014), matches `events_project_success`.
String sqlIsSuccessEvent({String alias = ''}) =>
    '${alias.isEmpty ? '' : '$alias.'}is_success';

/// API hits grouping path — keep in sync with `apiEndpointPath` in scout_models.
const sqlApiEndpointPath = r'''
regexp_replace(
  regexp_replace(
    regexp_replace(
      split_part(split_part(btrim(COALESCE(payload->'network'->>'url', payload->'network'->>'path', '')), '?', 1), '#', 1),
      '^[a-zA-Z][a-zA-Z0-9+.-]*://', ''),
    '/(\d+|[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})(?=/|$)', '/:id', 'g'),
  '(.)/+$', '\1')''';

/// Keep in sync with `apiEndpointMethod` in scout_models.
const sqlApiEndpointMethod =
    "UPPER(COALESCE(NULLIF(btrim(payload->'network'->>'method'), ''), 'REQUEST'))";

String sqlDeviceNameExpr({String alias = ''}) {
  final payload = sqlFullPayload(alias: alias);
  return "COALESCE(NULLIF($payload->'device'->>'deviceName', ''), NULLIF($payload->'device'->>'deviceModel', ''), NULLIF($payload->'device'->>'model', ''))";
}

/// Text matched by event search. Uses `events.search_text` and
/// `events_search_text_trgm` so ILIKE does not scan payload JSON.
String sqlEventSearchText({String alias = ''}) {
  final p = alias.isEmpty ? '' : '$alias.';
  return '${p}search_text';
}

/// Matches the `user_stats_search_trgm` index (028).
String sqlUserStatsSearchText(String alias) => _searchText([
      for (final c in [
        'user_id',
        'email',
        'display_name',
        'phone',
        'username',
        'device_name',
        'country',
        'install_id'
      ])
        '$alias.$c',
    ]);

/// Matches the `device_stats_search_trgm` index (029).
String sqlDeviceStatsSearchText(String alias) => _searchText([
      for (final c in ['install_id', 'device_name', 'platform', 'country'])
        '$alias.$c',
    ]);

/// Fields joined by a unit separator so a query can't match across two fields.
String _searchText(List<String> fields) =>
    '(${fields.map((f) => "COALESCE($f, '')").join(r" || E'\x1f' || ")})';

String sqlSearchMatch(String text) => "$text ILIKE '%' || @q::text || '%'";

class SessionSearchQuery {
  const SessionSearchQuery(this.prefix, {required this.explicit});
  final String prefix;
  final bool explicit;

  bool get fullId {
    final hex = prefix.replaceAll('-', '');
    return prefix.length >= 32 && hex.length >= 32;
  }
}

/// Session-id-like events search: hex/hyphen 8–36 with a digit, or `session:`.
SessionSearchQuery? parseSessionSearchQuery(String? q) {
  final raw = q?.trim() ?? '';
  if (raw.isEmpty) return null;
  if (raw.toLowerCase().startsWith('session:')) {
    final prefix = raw.substring(8).trim();
    if (prefix.length < 4 || prefix.length > 64) return null;
    if (!RegExp(r'^[A-Za-z0-9_\-]+$').hasMatch(prefix)) return null;
    return SessionSearchQuery(prefix, explicit: true);
  }
  if (raw.length < 8 || raw.length > 36) return null;
  if (!RegExp(r'^[0-9A-Fa-f\-]+$').hasMatch(raw)) return null;
  final hex = raw.replaceAll('-', '');
  if (hex.length < 8 || !RegExp(r'\d').hasMatch(hex)) return null;
  return SessionSearchQuery(raw, explicit: false);
}

String sqlLikePrefix(String prefix) =>
    '${prefix.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_')}%';

String sqlAppVersionExpr({String alias = ''}) {
  final p = alias.isEmpty ? '' : '$alias.';
  return "COALESCE(NULLIF(${p}app_version, ''), NULLIF(${p}payload->'device'->>'appVersion', ''), NULLIF(${p}payload->'device'->>'version', ''))";
}

String sqlEnvironmentExpr({String alias = ''}) {
  final p = alias.isEmpty ? '' : '$alias.';
  return "COALESCE(NULLIF(${p}environment, ''), NULLIF(${p}payload->>'environment', ''), NULLIF(${p}payload->'release'->>'environment', ''), 'unknown')";
}

/// Prefer `1.0.2+46` when SDK sends version and build separately.
String? composeAppVersion({
  String? appVersion,
  String? buildNumber,
  String? releaseVersion,
  String? releaseBuild,
}) {
  final ver = (appVersion ?? releaseVersion)?.trim();
  if (ver == null || ver.isEmpty) return null;
  if (ver.contains('+')) return ver;
  final build = (buildNumber ?? releaseBuild)?.trim();
  if (build == null || build.isEmpty) return ver;
  return '$ver+$build';
}

String? composeAppVersionFromDevice(Map<String, dynamic> device,
    {Map<String, dynamic>? release}) {
  return composeAppVersion(
    appVersion: device['appVersion']?.toString(),
    buildNumber:
        device['buildNumber']?.toString() ?? device['build']?.toString(),
    releaseVersion: release?['version']?.toString(),
    releaseBuild: release?['buildNumber']?.toString(),
  );
}

/// Optional env / version / device filters — bind @env, @ver, @device (null = ignore).
/// Each part starts with AND; do not prefix with another AND.
String sqlEventFacetFilters({
  String alias = '',
  bool applyEnvironment = true,
  bool applyAppVersion = true,
  bool applyDevice = true,
}) {
  final parts = <String>[];
  if (applyEnvironment) {
    parts.add(
        'AND (@env::text IS NULL OR ${sqlEnvironmentExpr(alias: alias)} = @env::text)');
  }
  if (applyAppVersion) {
    parts.add(
        'AND (@ver::text IS NULL OR ${sqlAppVersionExpr(alias: alias)} = @ver::text)');
  }
  if (applyDevice) {
    parts.add(
        'AND (@device::text IS NULL OR ${sqlDeviceNameExpr(alias: alias)} = @device::text)');
  }
  return parts.join('\n          ');
}

bool hasEventFacetFilters(
        {String? environment, String? appVersion, String? deviceName}) =>
    environment != null || appVersion != null || deviceName != null;

/// Bind only facet placeholders present in [sqlEventFacetFilters] for this query.
Map<String, dynamic> eventFacetParameters({
  required String projectId,
  required Map<String, dynamic> time,
  String? environment,
  String? appVersion,
  String? deviceName,
  bool applyEnvironment = true,
  bool applyAppVersion = true,
  bool applyDevice = true,
}) {
  return {
    'pid': projectId,
    ...time,
    if (applyEnvironment) 'env': environment,
    if (applyAppVersion) 'ver': appVersion,
    if (applyDevice) 'device': deviceName,
  };
}

/// Events tied to an issue row, optionally scoped to the report period and facets.
String sqlIssueEventScope({
  String alias = 'e',
  String issueIdExpr = 'issues.id',
  bool requireError = true,
  bool applyEnvironment = true,
  bool applyAppVersion = true,
  bool applyDevice = true,
}) {
  final err = requireError ? 'AND ${sqlIsErrorEvent(alias: alias)}' : '';
  return '''
$alias.project_id = @pid AND $alias.issue_id = $issueIdExpr
          $err
          AND ${sqlOccurredInWindow(alias: alias)}
          ${sqlEventFacetFilters(alias: alias, applyEnvironment: applyEnvironment, applyAppVersion: applyAppVersion, applyDevice: applyDevice)}''';
}

String sqlOccurredInWindow({String alias = ''}) {
  final p = alias.isEmpty ? '' : '$alias.';
  return '''
(@since::timestamptz IS NULL OR ${p}occurred_at >= @since::timestamptz)
AND (@until::timestamptz IS NULL OR ${p}occurred_at < @until::timestamptz)''';
}

/// Mirrors [sqlIsErrorEvent] for unit tests and ingest-side checks.
bool isErrorEvent(String type, Map<String, dynamic> payload) {
  if (type == 'error' || type == 'crash') return true;
  if (type != 'network') return false;
  final level = (payload['level']?.toString() ?? '').toLowerCase();
  final eff = level.isEmpty ? 'error' : level;
  if (eff == 'info' || eff == 'success') return false;
  final network = payload['network'];
  if (network is! Map) return eff == 'error' || eff == 'warning';
  final readable = network['readable'];
  if (readable is Map && isExpectedOrNonOperationalNetwork(readable))
    return false;
  final err = network['error'];
  if (err != null && err.toString().isNotEmpty) return true;
  final codeStr = network['statusCode']?.toString() ?? '';
  if (codeStr.isEmpty) return true;
  final code = int.tryParse(codeStr);
  if (code == null) return true;
  return code >= 400;
}

/// Mirrors [sqlIsSuccessEvent] for unit tests.
bool isSuccessEvent(String type, Map<String, dynamic> payload) {
  final level = (payload['level']?.toString() ?? '').toLowerCase();
  if (level == 'success') return true;
  if (type != 'network') return false;
  if (level == 'info') return true;
  final network = payload['network'];
  if (network is! Map) return false;
  final err = network['error'];
  if (err != null && err.toString().isNotEmpty) return false;
  final codeStr = network['statusCode']?.toString() ?? '';
  final code = int.tryParse(codeStr);
  if (code == null) return false;
  return code < 400;
}

/// Best-effort Content-Type from network payload (headers map or flat fields).
String sqlNetworkContentType({String alias = ''}) {
  final p = alias.isEmpty ? '' : '$alias.';
  return '''
LOWER(SPLIT_PART(TRIM(BOTH FROM COALESCE(
  NULLIF(${p}payload->'network'->'response'->'headers'->>'content-type', ''),
  NULLIF(${p}payload->'network'->'response'->'headers'->>'Content-Type', ''),
  NULLIF(${p}payload->'network'->'response'->>'contentType', ''),
  NULLIF(${p}payload->'network'->'response'->>'content-type', ''),
  NULLIF(${p}payload->'network'->>'contentType', ''),
  NULLIF(${p}payload->'network'->>'content-type', ''),
  ''
)), ';', 1))''';
}

Map<String, dynamic>? _networkMap(Map<String, dynamic> payload) {
  final n = payload['network'];
  return n is Map ? Map<String, dynamic>.from(n) : null;
}

int? networkStatusCode(Map<String, dynamic> payload) {
  final raw = _networkMap(payload)?['statusCode'];
  if (raw is int) return raw;
  if (raw is num) return raw.toInt();
  return int.tryParse('$raw');
}

String? networkContentType(Map<String, dynamic> payload) {
  final n = _networkMap(payload);
  if (n == null) return null;
  final response = n['response'] is Map
      ? Map<String, dynamic>.from(n['response'] as Map)
      : const <String, dynamic>{};
  final headers = response['headers'] is Map
      ? Map<String, dynamic>.from(response['headers'] as Map)
      : const <String, dynamic>{};
  String? first(List<Object?> values) {
    for (final v in values) {
      final s = v?.toString().trim() ?? '';
      if (s.isNotEmpty) return s;
    }
    return null;
  }

  final raw = first([
    headers['content-type'],
    headers['Content-Type'],
    response['contentType'],
    response['content-type'],
    n['contentType'],
    n['content-type'],
  ]);
  if (raw == null) return null;
  return raw.split(';').first.trim().toLowerCase();
}

String? networkHitRoute(Map<String, dynamic> payload) {
  final n = _networkMap(payload);
  if (n == null) return null;
  final url = (n['url'] ?? n['path'] ?? '').toString();
  final route = apiEndpointPath(url);
  return route.isEmpty ? null : route;
}

String sqlNetworkResponseBody({String alias = '', String? payload}) {
  final p = alias.isEmpty ? '' : '$alias.';
  final src = payload ?? '${p}payload';
  return '''
COALESCE(
  $src->'network'->'response'->>'body',
  $src->'network'->>'responseBody',
  ''
)''';
}

String _sqlTextList(List<String> values) =>
    values.map((v) => "'${v.replaceAll("'", "''")}'").join(', ');

/// Network events that look like WAF / edge HTML block pages.
///
/// Tuned for list scans: text status match (no cast/regex), short body peek
/// for the HTML fallback. Content-Type is checked before touching the body.
String sqlIsWafRejectEvent({
  String alias = '',
  required List<int> statusCodes,
  required List<String> contentTypes,
  bool promoted = true,
  String? payload,
}) {
  if (statusCodes.isEmpty || contentTypes.isEmpty) return 'FALSE';
  final p = alias.isEmpty ? '' : '$alias.';
  final src = payload ?? '${p}payload';
  final ct = sqlNetworkContentType(alias: alias);
  final body = sqlNetworkResponseBody(alias: alias, payload: src);
  // Text IN is cheaper than ::int cast + digit regex on every network row.
  final codes = _sqlTextList(statusCodes.map((c) => '$c').toList());
  final types = _sqlTextList(contentTypes.map((e) => e.toLowerCase()).toList());
  final codeExpr = promoted
      ? 'COALESCE(${p}status_code::text, $src->\'network\'->>\'statusCode\')'
      : '$src->\'network\'->>\'statusCode\'';
  final ctExpr =
      promoted ? 'COALESCE(NULLIF(${p}content_type, \'\'), $ct)' : ct;
  return '''
(
  ${p}type = 'network'
  AND $codeExpr IN ($codes)
  AND (
    (
      $ctExpr <> ''
      AND $ctExpr IN ($types)
    )
    OR (
      $ctExpr = ''
      AND LEFT($body, 1024) ~* '(<html|request rejected|cf-ray|attention required|access denied)'
    )
  )
)''';
}

/// Optional multi-value env / version filters from WAF project settings.
/// Empty lists mean “all”.
String sqlWafSettingsFacets({
  String alias = '',
  List<String> environments = const [],
  List<String> appVersions = const [],
}) {
  final parts = <String>[];
  if (environments.isNotEmpty) {
    parts.add(
        '${sqlEnvironmentExpr(alias: alias)} IN (${_sqlTextList(environments)})');
  }
  if (appVersions.isNotEmpty) {
    parts.add(
        '${sqlAppVersionExpr(alias: alias)} IN (${_sqlTextList(appVersions)})');
  }
  if (parts.isEmpty) return '';
  return parts.map((p) => 'AND $p').join('\n          ');
}

bool isWafRejectEvent(
  String type,
  Map<String, dynamic> payload, {
  required List<int> statusCodes,
  required List<String> contentTypes,
}) {
  if (type != 'network' || statusCodes.isEmpty || contentTypes.isEmpty)
    return false;
  final network = payload['network'];
  if (network is! Map) return false;
  final code = int.tryParse('${network['statusCode'] ?? ''}');
  if (code == null || !statusCodes.contains(code)) return false;

  final response = network['response'] is Map
      ? Map<String, dynamic>.from(network['response'] as Map)
      : <String, dynamic>{};
  final headers = response['headers'] is Map
      ? Map<String, dynamic>.from(response['headers'] as Map)
      : <String, dynamic>{};
  String? rawCt;
  for (final key in ['content-type', 'Content-Type', 'contentType']) {
    rawCt ??= headers[key]?.toString() ??
        response[key]?.toString() ??
        network[key]?.toString();
  }
  final ct = (rawCt ?? '').split(';').first.trim().toLowerCase();
  final types = contentTypes.map((e) => e.toLowerCase()).toList();
  if (ct.isNotEmpty) return types.contains(ct);
  final body = '${response['body'] ?? network['responseBody'] ?? ''}';
  final peek = body.length > 1024 ? body.substring(0, 1024) : body;
  return RegExp(
          r'(<html|request rejected|cf-ray|attention required|access denied)',
          caseSensitive: false)
      .hasMatch(peek);
}

/// Pull support / ray / request id from WAF HTML body or CF-Ray header.
String? extractWafRequestId(String? html, {String? headerRay}) {
  final body = html ?? '';
  final patterns = <RegExp>[
    RegExp(r'support\s*ID\s*is\s*[:\s]*([A-Za-z0-9_-]+)', caseSensitive: false),
    RegExp(r'request\s*ID\s*[:\s#]*([A-Za-z0-9_-]+)', caseSensitive: false),
    RegExp(r'ray\s*ID\s*[:\s]*([A-Za-z0-9_-]+)', caseSensitive: false),
    RegExp(r'cf-ray["\s:=]+([A-Za-z0-9_-]+)', caseSensitive: false),
    RegExp(r'incident\s*ID\s*[:\s]*([A-Za-z0-9_-]+)', caseSensitive: false),
  ];
  for (final re in patterns) {
    final m = re.firstMatch(body);
    if (m != null) {
      final id = m.group(1)?.trim();
      if (id != null && id.isNotEmpty) return id;
    }
  }
  final ray = headerRay?.trim();
  if (ray != null && ray.isNotEmpty) return ray;
  return null;
}

const eventSummaryLimit = 512;

/// Filterable JSON kept on `events.payload`. Bodies, breadcrumbs, and device
/// context live in `event_details`.
Map<String, dynamic> eventSummary(Map<String, dynamic> payload) {
  final device = _sumMap(payload['device']);
  final network = _sumMap(payload['network']);
  final readable = _sumMap(network['readable']);
  final screen = _sumMap(payload['screen']);
  final summary = <String, dynamic>{
    if (payload['level'] != null) 'level': payload['level'],
    if (payload['category'] != null) 'category': payload['category'],
    if (payload['action'] != null) 'action': payload['action'],
    if (screen['currentRoute'] != null)
      'screen': {'currentRoute': screen['currentRoute']},
    if (device['isSimulator'] != null)
      'device': {'isSimulator': device['isSimulator']},
    if (network.isNotEmpty)
      'network': {
        for (final key in ['method', 'statusCode', 'error'])
          if (network[key] != null)
            key: key == 'error' ? _sumClip(network[key], 120) : network[key],
        if (readable.isNotEmpty)
          'readable': {
            for (final key in ['faultKind', 'operationalError'])
              if (readable[key] != null) key: readable[key],
          },
      },
  };
  return summary;
}

String? eventFailureKind(Map<String, dynamic> payload) {
  final readable = _sumMap(_sumMap(payload['network'])['readable']);
  final failure = readable['failureKind']?.toString();
  if (failure != null && failure.isNotEmpty) return failure;
  final fault = readable['faultKind']?.toString();
  if (fault != null && fault.isNotEmpty) return fault;
  return null;
}

String sqlEventsFrom({String alias = '', bool details = true}) =>
    alias.isEmpty ? 'events' : 'events $alias';

String sqlFullPayload({String alias = '', bool details = true}) {
  final col = alias.isEmpty ? 'payload' : '$alias.payload';
  if (!details) return col;
  final id = alias.isEmpty ? 'id' : '$alias.id';
  final recv = alias.isEmpty ? 'received_at' : '$alias.received_at';
  return 'COALESCE((SELECT payload FROM event_details WHERE event_id = $id AND received_at = $recv), $col)';
}

/// Drops breadcrumbs that friction and journey detection never read.
/// Every event repeats the session's breadcrumb buffer, so loading it whole
/// for long sessions can exhaust server memory.
String sqlDetectorPayload(String p) => '''
CASE WHEN jsonb_typeof($p->'breadcrumbs') = 'array' THEN
  jsonb_set($p, '{breadcrumbs}', COALESCE((
    SELECT jsonb_agg(c ORDER BY n)
    FROM jsonb_array_elements($p->'breadcrumbs') WITH ORDINALITY AS b(c, n)
    WHERE c->>'type' IN ('lifecycle', 'action')
       OR lower(COALESCE(c->>'message', c->>'name', '')) ~ 'went offline|back online'
  ), '[]'::jsonb))
ELSE $p END''';

String sqlFullEnrichment({String alias = '', bool details = true}) {
  final col = alias.isEmpty ? 'enrichment' : '$alias.enrichment';
  if (!details) return col;
  final id = alias.isEmpty ? 'id' : '$alias.id';
  final recv = alias.isEmpty ? 'received_at' : '$alias.received_at';
  return 'COALESCE((SELECT enrichment FROM event_details WHERE event_id = $id AND received_at = $recv), $col)';
}

Map<String, dynamic> _sumMap(Object? value) =>
    value is Map ? Map<String, dynamic>.from(value) : const {};

String _sumClip(Object? value, int max) {
  final text = value?.toString() ?? '';
  return text.length <= max ? text : text.substring(0, max);
}
