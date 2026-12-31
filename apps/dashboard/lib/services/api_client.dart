import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:scout_models/scout_models.dart';

import '../config/app_config.dart';
import 'rollup_get_cache.dart';
import 'dashboard_log_service.dart';
import '../utils/date_range.dart';
import '../utils/screen_load.dart';
import 'auth_service.dart';

List<Map<String, dynamic>> jsonListMaps(dynamic value) {
  if (value is! List) return [];
  return [for (final item in value) Map<String, dynamic>.from(item as Map)];
}

Map<String, dynamic> jsonMap(dynamic value) {
  if (value is Map) return Map<String, dynamic>.from(value);
  return {};
}

double? jsonNum(dynamic value) =>
    value is num ? value.toDouble() : double.tryParse('$value');

int? jsonInt(dynamic value) => value is int
    ? value
    : value is num
        ? value.toInt()
        : int.tryParse('$value');

String jsonPct(dynamic value, {String fallback = '0'}) {
  final n = jsonNum(value);
  return n == null ? fallback : n.toStringAsFixed(1);
}

class ScoutApi {
  ScoutApi({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;
  final _rollupCache = RollupGetCache();

  static bool _isHeavyPath(String path) {
    final p = path.toLowerCase();
    return p.contains('funnel') ||
        p.contains('retention') ||
        p.contains('insights') ||
        p.contains('api-hits') ||
        p.contains('apihits') ||
        p.contains('waf');
  }

  Future<http.Response> _timedGet(Uri uri,
      {Map<String, String>? headers}) async {
    final timeout =
        _isHeavyPath(uri.path) ? heavyScreenLoadTimeout : screenLoadTimeout;
    try {
      return await _client
          .get(uri, headers: headers ?? _headers)
          .timeout(timeout);
    } on TimeoutException {
      throw ScreenLoadTimeout(timeout);
    }
  }

  Future<http.Response> _get(Uri uri) async {
    final key = uri.toString();
    final res = await _timedGet(uri,
        headers: {..._headers, ..._rollupCache.headersFor(key)});
    return _rollupCache.reuse(key, res) ?? _rollupCache.remember(key, res);
  }

  Uri _uri(String path) {
    final base = AppConfig.I.apiBaseUrl;
    if (base.isEmpty) return Uri(path: path);
    return Uri.parse('$base$path');
  }

  Map<String, String> get _headers {
    final auth = AuthService.instance.token;
    return {
      'Accept': 'application/json',
      'Content-Type': 'application/json',
      if (auth != null && auth.isNotEmpty) 'Authorization': 'Bearer $auth',
    };
  }

  Future<Map<String, dynamic>> fetchMe() async {
    final res = await _client.get(_uri('/api/auth/me'), headers: _headers);
    _ok(res);
    return jsonMap((jsonDecode(res.body) as Map)['user']);
  }

  Future<List<Map<String, dynamic>>> fetchAdminUsers() async {
    final res = await _client.get(_uri('/api/admin/users'), headers: _headers);
    _ok(res);
    return jsonListMaps((jsonDecode(res.body) as Map)['users']);
  }

  Future<Map<String, dynamic>> updateAdminUser(
    String userId, {
    String? globalRole,
    bool? canCreateProjects,
  }) async {
    final body = <String, dynamic>{};
    if (globalRole != null) body['globalRole'] = globalRole;
    if (canCreateProjects != null)
      body['canCreateProjects'] = canCreateProjects;
    final res = await _client.patch(_uri('/api/admin/users/$userId'),
        headers: _headers, body: jsonEncode(body));
    _ok(res);
    return jsonMap((jsonDecode(res.body) as Map)['user']);
  }

  Future<Map<String, dynamic>> unverifyAdminUser(String userId) async {
    final res = await _client.post(_uri('/api/admin/users/$userId/unverify'),
        headers: _headers);
    _ok(res);
    return jsonMap((jsonDecode(res.body) as Map)['user']);
  }

  Future<void> deleteAdminUser(String userId) async {
    final res = await _client.delete(_uri('/api/admin/users/$userId'),
        headers: _headers);
    _ok(res);
  }

  Future<Map<String, dynamic>> fetchProjectCredentials(String projectId) async {
    final res = await _client.get(_uri('/api/projects/$projectId/credentials'),
        headers: _headers);
    _ok(res);
    return jsonMap((jsonDecode(res.body) as Map)['credentials']);
  }

  Future<List<Map<String, dynamic>>> fetchProjects() async {
    final res = await _client.get(_uri('/api/projects'), headers: _headers);
    _ok(res);
    final json = jsonDecode(res.body) as Map<String, dynamic>;
    return jsonListMaps(json['projects']);
  }

  /// Lightweight membership check — no analytics aggregates.
  Future<Map<String, dynamic>> fetchProjectAccess(String projectId) async {
    final res = await _client.get(_uri('/api/projects/$projectId/access'),
        headers: _headers);
    _ok(res, projectId: projectId);
    return Map<String, dynamic>.from(jsonDecode(res.body) as Map);
  }

  Future<Map<String, dynamic>> createProject(String name) async {
    final res = await _client.post(
      _uri('/api/projects'),
      headers: _headers,
      body: jsonEncode({'name': name}),
    );
    _ok(res);
    return jsonMap((jsonDecode(res.body) as Map)['project']);
  }

  Future<void> deleteProject(String projectId) async {
    final res = await _client.delete(_uri('/api/projects/$projectId'),
        headers: _headers);
    _ok(res);
  }

  Future<Map<String, dynamic>> purgeProjectData(String projectId,
      {required PeriodFilter period}) async {
    final uri = _uri('/api/projects/$projectId/data')
        .replace(queryParameters: period.toQuery());
    final res = await _client.delete(uri, headers: _headers);
    _ok(res);
    return jsonMap(jsonDecode(res.body) as Map);
  }

  Future<Map<String, dynamic>> fetchFilterFacets(
    String projectId, {
    PeriodFilter? period,
    String? environment,
    String? appVersion,
    String? deviceName,
  }) async {
    final params = {...(period ?? const PeriodFilter.days(30)).toQuery()};
    if (environment != null) params['environment'] = environment;
    if (appVersion != null) params['appVersion'] = appVersion;
    if (deviceName != null) params['device'] = deviceName;
    final uri = _uri('/api/projects/$projectId/facets')
        .replace(queryParameters: params);
    final res = await _get(uri);
    _ok(res);
    return jsonMap((jsonDecode(res.body) as Map)['facets']);
  }

  Future<Map<String, dynamic>> fetchOverview(String projectId,
      {PeriodFilter? period, bool hideNoise = true}) async {
    final uri =
        _uri('/api/projects/$projectId/overview').replace(queryParameters: {
      ...(period ?? const PeriodFilter.days(1)).toQuery(),
      'noise': hideNoise ? 'hide' : 'all',
    });
    final res = await _get(uri);
    _ok(res);
    return jsonMap((jsonDecode(res.body) as Map)['overview']);
  }

  Future<Map<String, dynamic>> fetchDashboard(String projectId,
      {PeriodFilter? period, bool hideNoise = true}) async {
    final uri =
        _uri('/api/projects/$projectId/dashboard').replace(queryParameters: {
      ...(period ?? const PeriodFilter.days(7)).toQuery(),
      'noise': hideNoise ? 'hide' : 'all',
    });
    final res = await _get(uri);
    _ok(res);
    return jsonMap((jsonDecode(res.body) as Map)['dashboard']);
  }

  Future<List<Map<String, dynamic>>> fetchUsers(String projectId,
          {PeriodFilter? period, int limit = 100, String? q}) async =>
      jsonListMaps((await fetchUsersPage(projectId,
          period: period, limit: limit, q: q))['users']);

  Future<Map<String, dynamic>> fetchUsersPage(
    String projectId, {
    PeriodFilter? period,
    int limit = 100,
    String? q,
    String? cursor,
  }) async {
    final params = <String, String>{
      ...(period ?? const PeriodFilter.days(7)).toQuery(),
      'limit': '$limit'
    };
    if (q != null && q.isNotEmpty) params['q'] = q;
    if (cursor != null && cursor.isNotEmpty) params['cursor'] = cursor;
    final uri =
        _uri('/api/projects/$projectId/users').replace(queryParameters: params);
    final res = await _client.get(uri, headers: _headers);
    _ok(res);
    final body = jsonDecode(res.body) as Map;
    final pag = body['pagination'] is Map
        ? Map<String, dynamic>.from(body['pagination'] as Map)
        : <String, dynamic>{};
    return {
      'users': jsonListMaps(body['users']),
      'hasMore': pag['hasMore'] == true,
      if (pag['nextCursor'] != null) 'nextCursor': pag['nextCursor'],
    };
  }

  Future<Map<String, dynamic>> fetchUser(String projectId, String userId,
      {PeriodFilter? period}) async {
    final uri =
        _uri('/api/projects/$projectId/users/${Uri.encodeComponent(userId)}')
            .replace(
                queryParameters:
                    (period ?? const PeriodFilter.days(7)).toQuery());
    final res = await _client.get(uri, headers: _headers);
    _ok(res);
    return jsonMap((jsonDecode(res.body) as Map)['user']);
  }

  Future<List<Map<String, dynamic>>> fetchUserScreens(
      String projectId, String userId,
      {PeriodFilter? period}) async {
    final uri = _uri(
            '/api/projects/$projectId/users/${Uri.encodeComponent(userId)}/screens')
        .replace(
            queryParameters: (period ?? const PeriodFilter.days(7)).toQuery());
    final res = await _client.get(uri, headers: _headers);
    _ok(res);
    return jsonListMaps((jsonDecode(res.body) as Map)['screens']);
  }

  Future<List<Map<String, dynamic>>> fetchDevices(String projectId,
          {PeriodFilter? period, int limit = 100, String? q}) async =>
      jsonListMaps((await fetchDevicesPage(projectId,
          period: period, limit: limit, q: q))['devices']);

  Future<Map<String, dynamic>> fetchDevicesPage(
    String projectId, {
    PeriodFilter? period,
    int limit = 100,
    String? q,
    String? cursor,
  }) async {
    final params = <String, String>{
      ...(period ?? const PeriodFilter.days(7)).toQuery(),
      'limit': '$limit'
    };
    if (q != null && q.isNotEmpty) params['q'] = q;
    if (cursor != null && cursor.isNotEmpty) params['cursor'] = cursor;
    final uri = _uri('/api/projects/$projectId/devices')
        .replace(queryParameters: params);
    final res = await _client.get(uri, headers: _headers);
    _ok(res);
    final body = jsonDecode(res.body) as Map;
    final pag = body['pagination'] is Map
        ? Map<String, dynamic>.from(body['pagination'] as Map)
        : <String, dynamic>{};
    return {
      'devices': jsonListMaps(body['devices']),
      'hasMore': pag['hasMore'] == true,
      if (pag['nextCursor'] != null) 'nextCursor': pag['nextCursor'],
    };
  }

  Future<Map<String, dynamic>> fetchDevice(String projectId, String installId,
      {PeriodFilter? period}) async {
    final uri = _uri(
            '/api/projects/$projectId/devices/${Uri.encodeComponent(installId)}')
        .replace(
            queryParameters: (period ?? const PeriodFilter.days(7)).toQuery());
    final res = await _client.get(uri, headers: _headers);
    _ok(res);
    return jsonMap((jsonDecode(res.body) as Map)['device']);
  }

  Future<Map<String, dynamic>> fetchStats(String projectId,
      {PeriodFilter? period, bool hideNoise = true}) async {
    final uri =
        _uri('/api/projects/$projectId/stats').replace(queryParameters: {
      ...(period ?? const PeriodFilter.days(7)).toQuery(),
      'noise': hideNoise ? 'hide' : 'all',
    });
    final res = await _get(uri);
    _ok(res);
    return jsonMap((jsonDecode(res.body) as Map)['stats']);
  }

  Future<Report> fetchReport(String projectId, String type,
      {PeriodFilter? period, ReportAudience? audience}) async {
    final params = <String, String>{
      ...(period ?? const PeriodFilter.days(30)).toQuery()
    };
    if (audience != null) params['audience'] = audience.id;
    final uri = _uri('/api/projects/$projectId/reports/$type')
        .replace(queryParameters: params);
    final res = await _client.get(uri, headers: _headers);
    _ok(res);
    return Report.fromJson(jsonMap((jsonDecode(res.body) as Map)['report']));
  }

  Future<Report> exportReport(
    String projectId,
    String type, {
    PeriodFilter? period,
    required ReportAudience audience,
    int expiresInDays = 30,
  }) async {
    final uri = _uri('/api/projects/$projectId/reports/$type/export').replace(
        queryParameters: (period ?? const PeriodFilter.days(30)).toQuery());
    final res = await _client.post(
      uri,
      headers: {..._headers, 'Content-Type': 'application/json'},
      body:
          jsonEncode({'audience': audience.id, 'expiresInDays': expiresInDays}),
    );
    _ok(res);
    return Report.fromJson(jsonMap((jsonDecode(res.body) as Map)['report']));
  }

  Future<List<Map<String, dynamic>>> fetchProblems(
    String projectId, {
    bool includeResolved = false,
    bool includeStale = false,
    bool currentVersionOnly = true,
  }) async {
    final res = await _client.get(
        _uri('/api/projects/$projectId/problems').replace(queryParameters: {
          if (includeResolved) 'includeResolved': '1',
          if (includeStale) 'includeStale': '1',
          if (!currentVersionOnly) 'currentVersion': '0',
        }),
        headers: _headers);
    _ok(res);
    return jsonListMaps((jsonDecode(res.body) as Map)['problems']);
  }

  Future<Map<String, dynamic>> labelProblem(
      String projectId, String problemId, String label) async {
    final res = await _client.patch(
      _uri('/api/projects/$projectId/problems/$problemId'),
      headers: {..._headers, 'Content-Type': 'application/json'},
      body: jsonEncode({'label': label}),
    );
    _ok(res);
    return jsonMap((jsonDecode(res.body) as Map)['problem']);
  }

  Future<List<Map<String, dynamic>>> labelProblems(
      String projectId, List<String> ids, String label) async {
    final res = await _client.post(
      _uri('/api/projects/$projectId/problems/labels'),
      headers: {..._headers, 'Content-Type': 'application/json'},
      body: jsonEncode({'ids': ids, 'label': label}),
    );
    _ok(res);
    return jsonListMaps((jsonDecode(res.body) as Map)['problems']);
  }

  Future<Map<String, dynamic>> fetchAlertSettings(String projectId) async {
    final res = await _client.get(
        _uri('/api/projects/$projectId/alerts/settings'),
        headers: _headers);
    _ok(res, projectId: projectId);
    return jsonMap(jsonDecode(res.body));
  }

  Future<Map<String, dynamic>> updateAlertSettings(
      String projectId, Map<String, dynamic> body) async {
    final res = await _client.put(
      _uri('/api/projects/$projectId/alerts/settings'),
      headers: {..._headers, 'Content-Type': 'application/json'},
      body: jsonEncode(body),
    );
    _ok(res, projectId: projectId);
    return jsonMap((jsonDecode(res.body) as Map)['settings']);
  }

  Future<List<Map<String, dynamic>>> fetchAlertHistory(
    String projectId, {
    String? decision,
  }) async {
    final res = await _client.get(
      _uri('/api/projects/$projectId/alerts/history').replace(queryParameters: {
        if (decision != null && decision.isNotEmpty) 'decision': decision,
      }),
      headers: _headers,
    );
    _ok(res, projectId: projectId);
    return jsonListMaps((jsonDecode(res.body) as Map)['events']);
  }

  Future<void> sendDetectorTestAlert(
      String projectId, String patternId, String channel) async {
    final res = await _client.post(
      _uri('/api/projects/$projectId/alerts/test'),
      headers: {..._headers, 'Content-Type': 'application/json'},
      body: jsonEncode({'patternId': patternId, 'channel': channel}),
    );
    _ok(res, projectId: projectId);
  }

  Future<Map<String, dynamic>> fetchScreens(String projectId,
      {String? q}) async {
    final path = q == null || q.isEmpty
        ? '/api/projects/$projectId/screens'
        : '/api/projects/$projectId/screens?q=${Uri.encodeQueryComponent(q)}';
    final res = await _client.get(_uri(path), headers: _headers);
    _ok(res);
    return jsonMap(jsonDecode(res.body));
  }

  Future<void> mergeScreens(String projectId,
      {required String keep, required String alias}) async {
    final res = await _client.post(
      _uri('/api/projects/$projectId/screens/merge'),
      headers: {..._headers, 'Content-Type': 'application/json'},
      body: jsonEncode({'keep': keep, 'alias': alias}),
    );
    _ok(res);
  }

  Future<void> unmergeScreen(String projectId, String alias) async {
    final res = await _client.post(
      _uri('/api/projects/$projectId/screens/unmerge'),
      headers: {..._headers, 'Content-Type': 'application/json'},
      body: jsonEncode({'alias': alias}),
    );
    _ok(res);
  }

  Future<List<String>> fetchCriticalScreens(String projectId) async {
    final res = await _client.get(
        _uri('/api/projects/$projectId/patterns/critical-screens'),
        headers: _headers);
    _ok(res);
    final raw = (jsonDecode(res.body) as Map)['criticalScreens'];
    return [
      if (raw is List)
        for (final s in raw) s.toString()
    ];
  }

  Future<Map<String, dynamic>> fetchRoles(String projectId) async {
    final res = await _client.get(_uri('/api/projects/$projectId/roles'),
        headers: _headers);
    _ok(res);
    return Map<String, dynamic>.from(jsonDecode(res.body) as Map);
  }

  Future<void> saveRoles(
      String projectId, List<Map<String, String>> roles) async {
    final res = await _client.put(
      _uri('/api/projects/$projectId/roles'),
      headers: {..._headers, 'Content-Type': 'application/json'},
      body: jsonEncode({'roles': roles}),
    );
    _ok(res);
  }

  Future<void> saveCriticalScreens(String projectId, List<String> keys) async {
    final res = await _client.put(
      _uri('/api/projects/$projectId/patterns/critical-screens'),
      headers: {..._headers, 'Content-Type': 'application/json'},
      body: jsonEncode({'criticalScreens': keys}),
    );
    _ok(res);
  }

  Future<List<Map<String, dynamic>>> fetchPatterns(String projectId) async {
    final res = await _client.get(_uri('/api/projects/$projectId/patterns'),
        headers: _headers);
    _ok(res);
    return jsonListMaps((jsonDecode(res.body) as Map)['patterns']);
  }

  Future<String> startOnboardingScan(String projectId) async {
    final res = await _client.post(
      _uri('/api/projects/$projectId/onboarding/scan'),
      headers: {..._headers, 'Content-Type': 'application/json'},
      body: jsonEncode({'manual': true}),
    );
    _ok(res);
    return '${(jsonDecode(res.body) as Map)['scanId']}';
  }

  Future<Map<String, dynamic>> fetchOnboardingScan(String projectId) async {
    final res = await _client.get(
        _uri('/api/projects/$projectId/onboarding/scan'),
        headers: _headers);
    _ok(res);
    return jsonMap(jsonDecode(res.body));
  }

  Future<Map<String, dynamic>> fetchOnboardingReport(String projectId) async {
    final res = await _client.get(
        _uri('/api/projects/$projectId/onboarding/report'),
        headers: _headers);
    _ok(res);
    return jsonMap((jsonDecode(res.body) as Map)['report']);
  }

  Future<void> pauseOnboardingScan(String projectId) async {
    final res = await _client.post(
        _uri('/api/projects/$projectId/onboarding/scan/pause'),
        headers: _headers);
    _ok(res);
  }

  Future<void> cancelOnboardingScan(String projectId) async {
    final res = await _client.post(
        _uri('/api/projects/$projectId/onboarding/scan/cancel'),
        headers: _headers);
    _ok(res);
  }

  Future<void> resumeOnboardingScan(String projectId) async {
    final res = await _client.post(
        _uri('/api/projects/$projectId/onboarding/scan/resume'),
        headers: _headers);
    _ok(res);
  }

  Future<void> promotePattern(String projectId, String patternId) async {
    final res = await _client.post(
      _uri(
          '/api/projects/$projectId/patterns/${Uri.encodeComponent(patternId)}/promote'),
      headers: _headers,
    );
    _ok(res);
  }

  Future<void> acceptNoise(String projectId, String token) async {
    final res = await _client.post(
      _uri(
          '/api/projects/$projectId/noise/${Uri.encodeComponent(token)}/accept'),
      headers: _headers,
    );
    _ok(res);
  }

  Future<void> dismissNoise(String projectId, String token) async {
    final res = await _client.post(
      _uri(
          '/api/projects/$projectId/noise/${Uri.encodeComponent(token)}/dismiss'),
      headers: _headers,
    );
    _ok(res);
  }

  Future<void> confirmIncident(String projectId, String labelId) async {
    final res = await _client.post(
      _uri(
          '/api/projects/$projectId/incidents/${Uri.encodeComponent(labelId)}/confirm'),
      headers: _headers,
    );
    _ok(res);
  }

  Future<List<Map<String, dynamic>>> fetchIssues(
    String projectId, {
    String? type,
    String? status,
    String? q,
    String? environment,
    String? appVersion,
    String? deviceName,
    PeriodFilter? period,
    bool hideNoise = false,
    bool byPriority = false,
    String? firstRelease,
    int limit = 100,
    String? cursor,
  }) async =>
      jsonListMaps((await fetchIssuesPage(
        projectId,
        type: type,
        status: status,
        q: q,
        environment: environment,
        appVersion: appVersion,
        deviceName: deviceName,
        period: period,
        hideNoise: hideNoise,
        byPriority: byPriority,
        firstRelease: firstRelease,
        limit: limit,
        cursor: cursor,
      ))['issues']);

  Future<Map<String, dynamic>> fetchIssuesPage(
    String projectId, {
    String? type,
    String? status,
    String? q,
    String? environment,
    String? appVersion,
    String? deviceName,
    PeriodFilter? period,
    bool hideNoise = false,
    bool byPriority = false,
    String? firstRelease,
    int limit = 50,
    String? cursor,
  }) async {
    final params = <String, String>{'limit': '$limit'};
    if (type != null) params['type'] = type;
    if (status != null) params['status'] = status;
    if (q != null && q.isNotEmpty) params['q'] = q;
    if (environment != null) params['environment'] = environment;
    if (appVersion != null) params['appVersion'] = appVersion;
    if (deviceName != null) params['device'] = deviceName;
    if (hideNoise) params['noise'] = 'hide';
    if (byPriority) params['sort'] = 'priority';
    if (firstRelease != null) params['firstRelease'] = firstRelease;
    if (cursor != null && cursor.isNotEmpty) params['cursor'] = cursor;
    params.addAll((period ?? const PeriodFilter.days(30)).toQuery());
    final uri = _uri('/api/projects/$projectId/issues')
        .replace(queryParameters: params);
    final res = await _client.get(uri, headers: _headers);
    _ok(res);
    final body = jsonDecode(res.body) as Map;
    final pag = body['pagination'] is Map
        ? Map<String, dynamic>.from(body['pagination'] as Map)
        : <String, dynamic>{};
    return {
      'issues': jsonListMaps(body['issues']),
      'hasMore': pag['hasMore'] == true,
      if (pag['nextCursor'] != null) 'nextCursor': pag['nextCursor'],
    };
  }

  Future<Map<String, dynamic>> fetchIssue(
      String projectId, String issueId) async {
    final res = await _client.get(
        _uri('/api/projects/$projectId/issues/$issueId'),
        headers: _headers);
    _ok(res);
    return jsonMap((jsonDecode(res.body) as Map)['issue']);
  }

  Future<List<Map<String, dynamic>>> fetchSimilarIssues(
      String projectId, String issueId,
      {int limit = 10}) async {
    final uri = _uri('/api/projects/$projectId/issues/$issueId/similar')
        .replace(queryParameters: {'limit': '$limit'});
    final res = await _client.get(uri, headers: _headers);
    _ok(res);
    return jsonListMaps((jsonDecode(res.body) as Map)['similar']);
  }

  Future<Map<String, dynamic>> fetchEvents(
    String projectId, {
    String? type,
    String? level,
    String? category,
    String? q,
    String? country,
    String? environment,
    String? appVersion,
    String? deviceName,
    PeriodFilter? period,
    int limit = 50,
    int offset = 0,
    String? cursor,
    String view = 'focus',
    String? groupKey,
    String? userId,
  }) async {
    final params = <String, String>{
      'limit': '$limit',
      'offset': '$offset',
      'view': view
    };
    if (cursor != null && cursor.isNotEmpty) params['cursor'] = cursor;
    if (type != null) params['type'] = type;
    if (level != null) params['level'] = level;
    if (category != null) params['category'] = category;
    if (q != null && q.isNotEmpty) params['q'] = q;
    if (country != null) params['country'] = country;
    if (environment != null) params['environment'] = environment;
    if (appVersion != null) params['appVersion'] = appVersion;
    if (deviceName != null) params['device'] = deviceName;
    if (groupKey != null && groupKey.isNotEmpty) params['group'] = groupKey;
    if (userId != null && userId.isNotEmpty) params['userId'] = userId;
    params.addAll((period ?? const PeriodFilter.days(30)).toQuery());
    final uri = _uri('/api/projects/$projectId/events')
        .replace(queryParameters: params);
    final res = await _client.get(uri, headers: _headers);
    _ok(res);
    final body = jsonDecode(res.body) as Map;
    final pag = body['pagination'] is Map
        ? Map<String, dynamic>.from(body['pagination'] as Map)
        : <String, dynamic>{};
    return {
      'view': body['view']?.toString() ?? view,
      'events': jsonListMaps(body['events']),
      'groups': jsonListMaps(body['groups']),
      'total': pag['total'] as int? ?? 0,
      'limit': pag['limit'] as int? ?? limit,
      'offset': pag['offset'] as int? ?? offset,
      'hasMore': pag['hasMore'] == true,
      if (pag['nextCursor'] != null) 'nextCursor': pag['nextCursor'],
      if (body['waf'] is Map)
        'waf': Map<String, dynamic>.from(body['waf'] as Map),
    };
  }

  Future<Map<String, dynamic>> searchLogs(
    String projectId, {
    required String q,
    PeriodFilter? period,
    int limit = 50,
    int offset = 0,
    String? cursor,
  }) async {
    final params = <String, String>{
      'q': q,
      'limit': '$limit',
      'offset': cursor == null ? '$offset' : '0',
      ...(period ?? const PeriodFilter.days(7)).toQuery(),
    };
    if (cursor != null && cursor.isNotEmpty) params['cursor'] = cursor;
    final uri = _uri('/api/projects/$projectId/search')
        .replace(queryParameters: params);
    final res = await _client.get(uri, headers: _headers);
    _ok(res, projectId: projectId);
    final body = jsonDecode(res.body) as Map;
    final pag = body['pagination'] is Map
        ? Map<String, dynamic>.from(body['pagination'] as Map)
        : <String, dynamic>{};
    return {
      'events': jsonListMaps(body['events']),
      'total': pag['total'] as int? ?? 0,
      'limit': pag['limit'] as int? ?? limit,
      'offset': pag['offset'] as int? ?? offset,
      'hasMore': pag['hasMore'] == true,
      if (pag['nextCursor'] != null) 'nextCursor': pag['nextCursor'],
      'indexing': body['indexing'] == true,
    };
  }

  Future<Map<String, dynamic>> updateIssueStatus(
    String projectId,
    String issueId,
    String status,
  ) async {
    final res = await _client.patch(
      _uri('/api/projects/$projectId/issues/$issueId'),
      headers: {..._headers, 'Content-Type': 'application/json'},
      body: jsonEncode({'status': status}),
    );
    _ok(res);
    return jsonMap((jsonDecode(res.body) as Map)['issue']);
  }

  /// Mute + add expected-network rule from a sample event on this issue.
  Future<Map<String, dynamic>> markIssueAsExpected(
    String projectId,
    String issueId, {
    String? note,
  }) async {
    final res = await _client.patch(
      _uri('/api/projects/$projectId/issues/$issueId'),
      headers: {..._headers, 'Content-Type': 'application/json'},
      body: jsonEncode({
        'markExpected': true,
        if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
      }),
    );
    _ok(res);
    return jsonMap((jsonDecode(res.body) as Map)['issue']);
  }

  Future<Map<String, dynamic>> assignIssue(
      String projectId, String issueId, String? userId) async {
    final res = await _client.patch(
      _uri('/api/projects/$projectId/issues/$issueId'),
      headers: {..._headers, 'Content-Type': 'application/json'},
      body: jsonEncode({'assigneeUserId': userId ?? ''}),
    );
    _ok(res);
    return jsonMap((jsonDecode(res.body) as Map)['issue']);
  }

  Future<List<Map<String, dynamic>>> fetchAssignableMembers(
      String projectId) async {
    final res = await _client.get(_uri('/api/projects/$projectId/assignees'),
        headers: _headers);
    _ok(res, projectId: projectId);
    return jsonListMaps((jsonDecode(res.body) as Map)['members']);
  }

  Future<Map<String, dynamic>> addIssueNote(
      String projectId, String issueId, String body) async {
    final res = await _client.post(
      _uri('/api/projects/$projectId/issues/$issueId/notes'),
      headers: {..._headers, 'Content-Type': 'application/json'},
      body: jsonEncode({'body': body}),
    );
    _ok(res, projectId: projectId);
    return jsonMap((jsonDecode(res.body) as Map)['note']);
  }

  Future<Map<String, dynamic>> fetchEvent(
      String projectId, String eventId) async {
    final res = await _client.get(
        _uri('/api/projects/$projectId/events/$eventId'),
        headers: _headers);
    _ok(res);
    return jsonMap((jsonDecode(res.body) as Map)['event']);
  }

  Future<Map<String, dynamic>> fetchShare(String token) async {
    final res = await _client.get(_uri('/v1/share/$token'),
        headers: const {'Accept': 'application/json'});
    _ok(res);
    return Map<String, dynamic>.from(jsonDecode(res.body) as Map);
  }

  Future<Map<String, dynamic>> createShareLink(
    String projectId, {
    required String type,
    String? resourceId,
    Map<String, dynamic>? filters,
    int expiresInDays = 30,
  }) async {
    final res = await _client.post(
      _uri('/api/projects/$projectId/share'),
      headers: _headers,
      body: jsonEncode({
        'type': type,
        if (resourceId != null) 'resourceId': resourceId,
        if (filters != null) 'filters': filters,
        'expiresInDays': expiresInDays,
      }),
    );
    _ok(res);
    return Map<String, dynamic>.from(jsonDecode(res.body) as Map);
  }

  Future<List<Map<String, dynamic>>> fetchGeo(String projectId,
      {PeriodFilter? period}) async {
    final uri = _uri('/api/projects/$projectId/geo').replace(
        queryParameters: (period ?? const PeriodFilter.days(7)).toQuery());
    final res = await _get(uri);
    _ok(res);
    return jsonListMaps((jsonDecode(res.body) as Map)['geo']);
  }

  Future<List<String>> fetchRoutes(String projectId,
      {PeriodFilter? period}) async {
    final uri = _uri('/api/projects/$projectId/analytics/routes').replace(
        queryParameters: (period ?? const PeriodFilter.days(30)).toQuery());
    final res = await _timedGet(uri);
    _ok(res);
    final routes = (jsonDecode(res.body) as Map)['routes'];
    if (routes is! List) return [];
    return routes.map((r) => r.toString()).toList();
  }

  Future<Map<String, dynamic>> fetchFriction(String projectId,
      {PeriodFilter? period}) async {
    final uri = _uri('/api/projects/$projectId/analytics/friction').replace(
        queryParameters: (period ?? const PeriodFilter.days(7)).toQuery());
    final res = await _timedGet(uri);
    _ok(res);
    return jsonMap((jsonDecode(res.body) as Map)['friction']);
  }

  Future<Map<String, dynamic>> fetchFunnel(String projectId, List<String> steps,
      {PeriodFilter? period}) async {
    final uri = _uri('/api/projects/$projectId/analytics/funnel')
        .replace(queryParameters: {
      'steps': steps.join(','),
      ...(period ?? const PeriodFilter.days(30)).toQuery(),
    });
    final res = await _timedGet(uri);
    _ok(res);
    return jsonMap((jsonDecode(res.body) as Map)['funnel']);
  }

  Future<Map<String, dynamic>> fetchRetention(String projectId,
      {int weeks = 8}) async {
    final uri = _uri('/api/projects/$projectId/analytics/retention')
        .replace(queryParameters: {'weeks': '$weeks'});
    final res = await _timedGet(uri);
    _ok(res);
    return jsonMap((jsonDecode(res.body) as Map)['retention']);
  }

  Future<List<Map<String, dynamic>>> fetchReleaseComparison(String projectId,
      {PeriodFilter? period}) async {
    final uri = _uri('/api/projects/$projectId/analytics/releases').replace(
        queryParameters: (period ?? const PeriodFilter.days(30)).toQuery());
    final res = await _timedGet(uri);
    _ok(res);
    return jsonListMaps((jsonDecode(res.body) as Map)['releases']);
  }

  Future<List<Map<String, dynamic>>> fetchSessions(String projectId,
          {PeriodFilter? period, int limit = 50}) async =>
      jsonListMaps((await fetchSessionsPage(projectId,
          period: period, limit: limit))['sessions']);

  Future<Map<String, dynamic>> fetchSessionsPage(
    String projectId, {
    PeriodFilter? period,
    int limit = 50,
    String? cursor,
    String? userId,
    String? screen,
    String? endpoint,
    String? session,
    bool hideEmpty = false,
  }) async {
    final params = <String, String>{
      ...(period ?? const PeriodFilter.days(7)).toQuery(),
      'limit': '$limit'
    };
    if (cursor != null && cursor.isNotEmpty) params['cursor'] = cursor;
    if (userId != null && userId.isNotEmpty) params['userId'] = userId;
    if (screen != null && screen.isNotEmpty) params['screen'] = screen;
    if (endpoint != null && endpoint.isNotEmpty) params['endpoint'] = endpoint;
    if (session != null && session.isNotEmpty) params['session'] = session;
    if (hideEmpty) params['hideEmpty'] = 'true';
    final uri = _uri('/api/projects/$projectId/sessions')
        .replace(queryParameters: params);
    final res = await _timedGet(uri);
    _ok(res);
    final body = jsonDecode(res.body) as Map;
    final pag = body['pagination'] is Map
        ? Map<String, dynamic>.from(body['pagination'] as Map)
        : <String, dynamic>{};
    return {
      'sessions': jsonListMaps(body['sessions']),
      'hasMore': pag['hasMore'] == true,
      if (pag['nextCursor'] != null) 'nextCursor': pag['nextCursor'],
      'scanLimited': body['scanLimited'] == true,
    };
  }

  Future<Map<String, dynamic>> fetchSessionTimeline(
      String projectId, String sessionId) async {
    final res = await _client.get(
        _uri('/api/projects/$projectId/sessions/$sessionId/timeline'),
        headers: _headers);
    _ok(res);
    return jsonMap((jsonDecode(res.body) as Map)['session']);
  }

  Future<Map<String, dynamic>> fetchSdkHealth(String projectId,
      {PeriodFilter? period}) async {
    final uri = _uri('/api/projects/$projectId/sdk-health').replace(
        queryParameters: (period ?? const PeriodFilter.days(7)).toQuery());
    final res = await _client.get(uri, headers: _headers);
    _ok(res);
    return jsonMap((jsonDecode(res.body) as Map)['health']);
  }

  Future<Map<String, dynamic>> fetchHealthCheck(String projectId) async {
    final res = await _client.get(_uri('/api/projects/$projectId/health-check'),
        headers: _headers);
    _ok(res);
    final body = jsonDecode(res.body) as Map;
    return {
      'script': jsonMap(body['script']),
      'uptime': body['uptime'] == null ? null : jsonMap(body['uptime']),
      'uptimeIntervalMinutes': body['uptimeIntervalMinutes'],
      'latestRun':
          body['latestRun'] == null ? null : jsonMap(body['latestRun']),
      'share': body['share'] == null ? null : jsonMap(body['share']),
    };
  }

  Future<List<Map<String, dynamic>>> fetchHealthCheckRuns(String projectId,
      {int limit = 20}) async {
    final uri = _uri('/api/projects/$projectId/health-check/runs')
        .replace(queryParameters: {'limit': '$limit'});
    final res = await _client.get(uri, headers: _headers);
    _ok(res);
    return jsonListMaps((jsonDecode(res.body) as Map)['runs']);
  }

  Future<Map<String, dynamic>> saveHealthCheckScript(
      String projectId, String script) async {
    final res = await _client.put(
      _uri('/api/projects/$projectId/health-check/script'),
      headers: _headers,
      body: jsonEncode({'script': script}),
    );
    _ok(res, projectId: projectId);
    return jsonMap((jsonDecode(res.body) as Map)['script']);
  }

  Future<Map<String, dynamic>> saveHealthCheckUptime(
    String projectId, {
    required bool enabled,
    required String urlsText,
    List<Map<String, dynamic>>? targets,
  }) async {
    final res = await _client.put(
      _uri('/api/projects/$projectId/health-check/uptime'),
      headers: _headers,
      body: jsonEncode({
        'enabled': enabled,
        'urlsText': urlsText,
        if (targets != null) 'targets': targets,
      }),
    );
    _ok(res, projectId: projectId);
    return jsonMap((jsonDecode(res.body) as Map)['uptime']);
  }

  Future<Map<String, dynamic>> checkHealthCheckUptime(String projectId) async {
    final res = await _client.post(
        _uri('/api/projects/$projectId/health-check/uptime/check'),
        headers: _headers);
    _ok(res, projectId: projectId);
    return jsonMap((jsonDecode(res.body) as Map)['uptime']);
  }

  Future<Map<String, dynamic>> fetchUptimeHistory(String projectId,
      {int days = kUptimeHistoryDefaultDays}) async {
    final uri = _uri('/api/projects/$projectId/health-check/uptime/history')
        .replace(queryParameters: {'days': '$days'});
    final res = await _client.get(uri, headers: _headers);
    _ok(res, projectId: projectId);
    return Map<String, dynamic>.from(jsonDecode(res.body) as Map);
  }

  Future<Map<String, dynamic>> shareUptimeHistory(
    String projectId, {
    int days = kUptimeHistoryDefaultDays,
    int expiresInDays = 30,
  }) async {
    final res = await _client.post(
      _uri('/api/projects/$projectId/health-check/uptime/share'),
      headers: _headers,
      body: jsonEncode({'days': days, 'expiresInDays': expiresInDays}),
    );
    _ok(res, projectId: projectId);
    return Map<String, dynamic>.from(jsonDecode(res.body) as Map);
  }

  Future<Map<String, dynamic>> runHealthCheck(String projectId) async {
    final res = await _client.post(
        _uri('/api/projects/$projectId/health-check/run'),
        headers: _headers);
    _ok(res, projectId: projectId);
    final body = jsonDecode(res.body) as Map;
    return {
      'run': jsonMap(body['run']),
      'share': body['share'] == null ? null : jsonMap(body['share']),
    };
  }

  Future<Map<String, dynamic>> fetchProjectSettings(String projectId) async {
    final res = await _client.get(_uri('/api/projects/$projectId/settings'),
        headers: _headers);
    _ok(res);
    return jsonMap((jsonDecode(res.body) as Map)['settings']);
  }

  Future<Map<String, dynamic>> fetchWafExport(
    String projectId, {
    PeriodFilter? period,
    String? q,
    String? environment,
    String? appVersion,
    int limit = 500,
  }) async {
    final params = <String, String>{
      ...(period ?? const PeriodFilter.days(30)).toQuery(),
      'limit': '$limit',
    };
    if (q != null && q.isNotEmpty) params['q'] = q;
    if (environment != null) params['environment'] = environment;
    if (appVersion != null) params['appVersion'] = appVersion;
    final uri = _uri('/api/projects/$projectId/waf/export')
        .replace(queryParameters: params);
    final res = await _client.get(uri, headers: _headers);
    _ok(res, projectId: projectId);
    return Map<String, dynamic>.from(jsonDecode(res.body) as Map);
  }

  /// [period] must be a calendar range; days run midnight to midnight in [timeZone].
  Future<Map<String, dynamic>> fetchApiHits(
    String projectId, {
    required PeriodFilter period,
    required String timeZone,
    String? endpoint,
  }) async {
    final uri =
        _uri('/api/projects/$projectId/api-hits').replace(queryParameters: {
      ...period.toQuery(),
      'tz': timeZone,
      if (endpoint != null && endpoint.isNotEmpty) 'endpoint': endpoint,
    });
    final res = await _client.get(uri, headers: _headers);
    _ok(res, projectId: projectId);
    return Map<String, dynamic>.from(jsonDecode(res.body) as Map);
  }

  Future<Map<String, dynamic>> updateProjectSettings(
      String projectId, Map<String, dynamic> body) async {
    final res = await _client.patch(
      _uri('/api/projects/$projectId/settings'),
      headers: _headers,
      body: jsonEncode(body),
    );
    _ok(res, projectId: projectId);
    return jsonMap((jsonDecode(res.body) as Map)['settings']);
  }

  Future<List<Map<String, dynamic>>> fetchProjectMembers(
      String projectId) async {
    final res = await _client.get(_uri('/api/projects/$projectId/members'),
        headers: _headers);
    _ok(res, projectId: projectId);
    return jsonListMaps((jsonDecode(res.body) as Map)['members']);
  }

  Future<Map<String, dynamic>> addProjectMember(
    String projectId, {
    required String email,
    required String password,
    required String role,
  }) async {
    final res = await _client.post(
      _uri('/api/projects/$projectId/members'),
      headers: _headers,
      body: jsonEncode({'email': email, 'password': password, 'role': role}),
    );
    _ok(res, projectId: projectId);
    return jsonMap((jsonDecode(res.body) as Map)['member']);
  }

  Future<Map<String, dynamic>> updateProjectMemberRole(
      String projectId, String userId, String role) async {
    final res = await _client.patch(
      _uri('/api/projects/$projectId/members/$userId'),
      headers: _headers,
      body: jsonEncode({'role': role}),
    );
    _ok(res, projectId: projectId);
    return jsonMap((jsonDecode(res.body) as Map)['member']);
  }

  Future<void> removeProjectMember(String projectId, String userId) async {
    final res = await _client.delete(
        _uri('/api/projects/$projectId/members/$userId'),
        headers: _headers);
    _ok(res, projectId: projectId);
  }

  Future<Map<String, dynamic>> fetchProjectNotifications(
      String projectId) async {
    final res = await _client
        .get(_uri('/api/projects/$projectId/notifications'), headers: _headers);
    _ok(res, projectId: projectId);
    return jsonMap((jsonDecode(res.body) as Map)['notifications']);
  }

  Future<Map<String, dynamic>> updateProjectNotifications(
      String projectId, Map<String, dynamic> body) async {
    final res = await _client.patch(
      _uri('/api/projects/$projectId/notifications'),
      headers: _headers,
      body: jsonEncode(body),
    );
    _ok(res, projectId: projectId);
    return jsonMap((jsonDecode(res.body) as Map)['notifications']);
  }

  Future<Map<String, dynamic>> connectTelegram(String projectId) async {
    final res = await _client.post(
        _uri('/api/projects/$projectId/notifications/telegram/connect'),
        headers: _headers);
    _ok(res, projectId: projectId);
    return jsonMap(jsonDecode(res.body) as Map);
  }

  Future<Map<String, dynamic>> disconnectTelegram(String projectId) async {
    final res = await _client.post(
        _uri('/api/projects/$projectId/notifications/telegram/disconnect'),
        headers: _headers);
    _ok(res, projectId: projectId);
    return jsonMap((jsonDecode(res.body) as Map)['notifications']);
  }

  Future<void> testProjectNotification(String projectId, String channel) async {
    final res = await _client.post(
      _uri('/api/projects/$projectId/notifications/test'),
      headers: _headers,
      body: jsonEncode({'channel': channel}),
    );
    _ok(res, projectId: projectId);
  }

  Future<List<String>> fetchNotifyChannels(String projectId) async {
    final res = await _client.get(
        _uri('/api/projects/$projectId/notifications/channels'),
        headers: _headers);
    _ok(res, projectId: projectId);
    return ((jsonDecode(res.body) as Map)['channels'] as List?)
            ?.map((e) => e.toString())
            .toList() ??
        const [];
  }

  Future<Map<String, dynamic>> notifyTeamShare(
    String projectId, {
    required String resourceType,
    required String resourceId,
    required List<String> channels,
  }) async {
    final res = await _client.post(
      _uri('/api/projects/$projectId/notifications/share'),
      headers: _headers,
      body: jsonEncode({
        'resourceType': resourceType,
        'resourceId': resourceId,
        'channels': channels,
      }),
    );
    _ok(res, projectId: projectId);
    return jsonMap(jsonDecode(res.body) as Map);
  }

  Future<Map<String, dynamic>> fetchNotificationDeliveries(String projectId,
      {int limit = 50}) async {
    final uri = _uri('/api/projects/$projectId/notifications/deliveries')
        .replace(queryParameters: {'limit': '$limit'});
    final res = await _client.get(uri, headers: _headers);
    _ok(res, projectId: projectId);
    final body = jsonDecode(res.body) as Map;
    return {
      'deliveries': jsonListMaps(body['deliveries']),
      'summary': jsonMap(body['summary']),
    };
  }

  Future<Map<String, dynamic>> fetchAllNotificationDeliveries(
      {int limit = 100, int hours = 24}) async {
    final uri = _uri('/api/notifications/deliveries')
        .replace(queryParameters: {'limit': '$limit', 'hours': '$hours'});
    final res = await _client.get(uri, headers: _headers);
    _ok(res);
    final body = jsonDecode(res.body) as Map;
    return {
      'deliveries': jsonListMaps(body['deliveries']),
      'summary': jsonMap(body['summary'])
    };
  }

  Future<Map<String, dynamic>> fetchNotificationPolicy() async {
    final res = await _client.get(_uri('/api/admin/notification-policy'),
        headers: _headers);
    _ok(res);
    return jsonMap((jsonDecode(res.body) as Map)['policy']);
  }

  Future<Map<String, dynamic>> updateNotificationPolicy(
      Map<String, dynamic> policy) async {
    final res = await _client.patch(
      _uri('/api/admin/notification-policy'),
      headers: _headers,
      body: jsonEncode({'policy': policy}),
    );
    _ok(res);
    return jsonMap((jsonDecode(res.body) as Map)['policy']);
  }

  Future<List<Map<String, dynamic>>> fetchDashboardLogs(String projectId,
      {String? level, int limit = 100}) async {
    final params = <String, String>{'limit': '$limit'};
    if (level != null) params['level'] = level;
    final uri = _uri('/api/projects/$projectId/dashboard-logs')
        .replace(queryParameters: params);
    final res = await _client.get(uri, headers: _headers);
    _ok(res, projectId: projectId);
    return jsonListMaps((jsonDecode(res.body) as Map)['logs']);
  }

  static String? _projectFromPath(String path) {
    final m = RegExp(r'/projects/([^/]+)').firstMatch(path);
    return m?.group(1);
  }

  String _formatErr(http.Response res) {
    try {
      final json = jsonDecode(res.body) as Map<String, dynamic>;
      final err = json['error']?.toString();
      if (err != null && err.isNotEmpty) return err;
    } catch (_) {}
    final body = res.body.trim();
    if (body.isEmpty) return 'Request failed';
    return body.length > 200 ? '${body.substring(0, 200)}…' : body;
  }

  void _ok(http.Response res, {String? projectId}) {
    if (res.statusCode >= 200 && res.statusCode < 300) return;
    final path = res.request?.url.path ?? '';
    final pid = projectId ?? _projectFromPath(path);
    final err = _formatErr(res);
    if (pid != null && !path.contains('/dashboard-logs')) {
      DashboardLogService.record(
        projectId: pid,
        message: 'HTTP ${res.statusCode} · $err',
        context: {'path': path, 'status': res.statusCode},
      );
    }
    throw ApiException(err, statusCode: res.statusCode);
  }
}
