import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:scout_models/scout_models.dart';

import 'event_filters.dart';
import 'rollup_batch.dart';

DateTime receiveMinute(DateTime at) {
  final t = at.toUtc();
  return DateTime.utc(t.year, t.month, t.day, t.hour, t.minute);
}

DateTime receiveHour(DateTime at) {
  final t = at.toUtc();
  return DateTime.utc(t.year, t.month, t.day, t.hour);
}

DateTime deviceHour(DateTime at) => receiveHour(at);

String? latencyBucket(int? durationMs) {
  if (durationMs == null || durationMs < 0) return null;
  if (durationMs < 100) return 'lt100';
  if (durationMs < 300) return 'lt300';
  if (durationMs < 1000) return 'lt1000';
  if (durationMs < 3000) return 'lt3000';
  return 'gte3000';
}

String? actorHash({String? userId, String? installId}) {
  final install = installId?.trim();
  if (install != null && install.isNotEmpty) return install;
  final user = userId?.trim();
  if (user != null && user.isNotEmpty) return user;
  return null;
}

/// Stored `issue_actors.actor_hash`: install id as-is, otherwise sha256 of the user id.
String? issueActorHash({String? userId, String? installId}) {
  final install = installId?.trim();
  if (install != null && install.isNotEmpty) return install;
  final user = userId?.trim();
  if (user == null || user.isEmpty) return null;
  return sha256.convert(utf8.encode(user)).toString();
}

const _projectSums = {
  'n',
  'err',
  'crash',
  'net',
  'nets',
  'nete',
  'nc',
  'nu',
  'na',
  'ns',
  'nk',
  'sess',
};

/// Queue project/route/facet deltas for one non-heartbeat event.
void queueProjectRollups(
  RollupBatch rollups, {
  required String projectId,
  required DateTime receivedAt,
  required DateTime occurredAt,
  required String type,
  required Map<String, dynamic> payload,
  String? country,
  String? environment,
  String? appVersion,
  String? deviceName,
}) {
  final minute = receiveMinute(receivedAt);
  final hour = receiveHour(receivedAt);
  final dHour = deviceHour(occurredAt);
  final day = receivedAt.toUtc().toIso8601String().substring(0, 10);
  final err = isErrorEvent(type, payload) ? 1 : 0;
  final crash = type == 'crash' ? 1 : 0;
  final network = type == 'network' ? 1 : 0;
  final netOk = type == 'network' && isSuccessEvent(type, payload) ? 1 : 0;
  final netErr = type == 'network' && isErrorEvent(type, payload) ? 1 : 0;
  final session = type == 'session' ? 1 : 0;
  final cls = _faultClass(payload);
  final counts = {
    'pid': projectId,
    'dh': dHour,
    'country': country ?? '',
    'n': 1,
    'err': err,
    'crash': crash,
    'net': network,
    'nets': netOk,
    'nete': netErr,
    'nc': cls == 'critical' ? 1 : 0,
    'nu': cls == 'user' ? 1 : 0,
    'na': cls == 'auth' ? 1 : 0,
    'ns': cls == 'success' ? 1 : 0,
    'nk': network == 1 && (cls == null || cls == 'unknown') ? 1 : 0,
    'sess': session,
  };

  rollups.add(
    _minuteSql,
    [
      projectId,
      minute.toIso8601String(),
      dHour.toIso8601String(),
      country ?? ''
    ],
    {...counts, 'min': minute},
    sum: _projectSums,
  );
  rollups.add(
    _hourSql,
    [projectId, hour.toIso8601String(), dHour.toIso8601String(), country ?? ''],
    {...counts, 'hr': hour},
    sum: _projectSums,
  );

  if (type == 'network') {
    final route = networkHitRoute(payload);
    if (route != null) {
      final ms = _durationMs(payload);
      final bucket = latencyBucket(ms);
      final network = payload['network'];
      final method = apiEndpointMethod(
          network is Map ? network['method']?.toString() : null);
      final readable = network is Map ? network['readable'] : null;
      rollups.add(
        _routeSql,
        [
          projectId,
          hour.toIso8601String(),
          dHour.toIso8601String(),
          method,
          route
        ],
        {
          'pid': projectId,
          'hr': hour,
          'dh': dHour,
          'method': method,
          'route': route,
          'n': 1,
          'err': netErr,
          'ok': netOk,
          'exp': readable is Map && isExpectedOrNonOperationalNetwork(readable)
              ? 1
              : 0,
          'b100': bucket == 'lt100' ? 1 : 0,
          'b300': bucket == 'lt300' ? 1 : 0,
          'b1000': bucket == 'lt1000' ? 1 : 0,
          'b3000': bucket == 'lt3000' ? 1 : 0,
          'bhi': bucket == 'gte3000' ? 1 : 0,
          'sum': ms == null || ms > kBackgroundDurationMs ? 0 : ms,
          'cnt': ms == null || ms > kBackgroundDurationMs ? 0 : 1,
        },
        sum: {
          'n',
          'err',
          'ok',
          'exp',
          'b100',
          'b300',
          'b1000',
          'b3000',
          'bhi',
          'sum',
          'cnt'
        },
      );
    }
  }

  void facet(String name, String? value) {
    final v = value?.trim();
    if (v == null || v.isEmpty) return;
    rollups.add(
      '''
        INSERT INTO facet_values_day (project_id, date, facet, value)
        VALUES (@pid, @day::date, @facet, @value)
        ON CONFLICT DO NOTHING
      ''',
      [projectId, day, name, v],
      {'pid': projectId, 'day': day, 'facet': name, 'value': v},
    );
  }

  facet('environment', environment);
  facet('app_version', appVersion);
  facet('device_name', deviceName);
}

int _aggInt(Object? raw) {
  if (raw is int) return raw;
  if (raw is num) return raw.toInt();
  return int.tryParse('$raw') ?? 0;
}

void queueNetworkAggregates(
  RollupBatch rollups, {
  required String projectId,
  required DateTime receivedAt,
  required DateTime occurredAt,
  required Map<String, dynamic> payload,
}) {
  final routes = payload['routes'];
  if (routes is! List) return;
  final hour = receiveHour(receivedAt);
  final dHour = deviceHour(occurredAt);
  for (final raw in routes) {
    if (raw is! Map) continue;
    final route = normalizeRoute(raw['route']?.toString() ?? '');
    if (route.isEmpty) continue;
    final method = apiEndpointMethod(raw['method']?.toString());
    rollups.add(
      _routeSql,
      [
        projectId,
        hour.toIso8601String(),
        dHour.toIso8601String(),
        method,
        route
      ],
      {
        'pid': projectId,
        'hr': hour,
        'dh': dHour,
        'method': method,
        'route': route,
        'n': _aggInt(raw['calls']),
        'err': _aggInt(raw['errors']),
        'ok': _aggInt(raw['success']),
        'exp': _aggInt(raw['expected']),
        'b100': _aggInt(raw['latLt100']),
        'b300': _aggInt(raw['latLt300']),
        'b1000': _aggInt(raw['latLt1000']),
        'b3000': _aggInt(raw['latLt3000']),
        'bhi': _aggInt(raw['latGte3000']),
        'sum': _aggInt(raw['durationSumMs']),
        'cnt': _aggInt(raw['durationCount']),
      },
      sum: {
        'n',
        'err',
        'ok',
        'exp',
        'b100',
        'b300',
        'b1000',
        'b3000',
        'bhi',
        'sum',
        'cnt'
      },
    );
  }
}

void queueIssueRollup(
  RollupBatch rollups, {
  required String projectId,
  required String issueId,
  required DateTime receivedAt,
  required DateTime occurredAt,
  required String type,
  required Map<String, dynamic> payload,
  String? userId,
  String? installId,
}) {
  final hour = receiveHour(receivedAt);
  final dHour = deviceHour(occurredAt);
  rollups.add(
    '''
      INSERT INTO rollup_issue_hour (project_id, issue_id, receive_hour, device_hour, events, errors, crashes)
      VALUES (@pid, @iid, @hr, @dh, @n, @err, @crash)
      ON CONFLICT (issue_id, receive_hour, device_hour) DO UPDATE SET
        events = rollup_issue_hour.events + EXCLUDED.events,
        errors = rollup_issue_hour.errors + EXCLUDED.errors,
        crashes = rollup_issue_hour.crashes + EXCLUDED.crashes
    ''',
    [issueId, hour.toIso8601String(), dHour.toIso8601String()],
    {
      'pid': projectId,
      'iid': issueId,
      'hr': hour,
      'dh': dHour,
      'n': 1,
      'err': isErrorEvent(type, payload) ? 1 : 0,
      'crash': type == 'crash' ? 1 : 0,
    },
    sum: {'n', 'err', 'crash'},
  );

  final actor = issueActorHash(
      userId: userId, installId: installId ?? installIdFromPayload(payload));
  if (actor == null) return;
  rollups.add(
    '''
      INSERT INTO issue_actors (issue_id, actor_hash, first_seen_at)
      VALUES (@iid, @actor, @at)
      ON CONFLICT (issue_id, actor_hash) DO NOTHING
    ''',
    [issueId, actor],
    {'iid': issueId, 'actor': actor, 'at': receivedAt},
    first: {'at'},
  );
}

String? _faultClass(Map<String, dynamic> payload) {
  final network = payload['network'];
  if (network is! Map) return null;
  final readable = network['readable'];
  if (readable is Map && readable['faultClass'] != null)
    return readable['faultClass'].toString();
  return null;
}

int? _durationMs(Map<String, dynamic> payload) {
  final network = payload['network'];
  if (network is! Map) return null;
  final raw = network['durationMs'];
  if (raw is int) return raw;
  if (raw is num) return raw.toInt();
  return int.tryParse('$raw');
}

const _minuteSql = '''
  INSERT INTO rollup_project_minute (
    project_id, receive_minute, device_hour, country,
    events, errors, crashes, network_total, network_success, network_error,
    net_critical, net_user, net_auth, net_success, net_unknown, sessions
  ) VALUES (
    @pid, @min, @dh, @country,
    @n, @err, @crash, @net, @nets, @nete,
    @nc, @nu, @na, @ns, @nk, @sess
  )
  ON CONFLICT (project_id, receive_minute, device_hour, country) DO UPDATE SET
    events = rollup_project_minute.events + EXCLUDED.events,
    errors = rollup_project_minute.errors + EXCLUDED.errors,
    crashes = rollup_project_minute.crashes + EXCLUDED.crashes,
    network_total = rollup_project_minute.network_total + EXCLUDED.network_total,
    network_success = rollup_project_minute.network_success + EXCLUDED.network_success,
    network_error = rollup_project_minute.network_error + EXCLUDED.network_error,
    net_critical = rollup_project_minute.net_critical + EXCLUDED.net_critical,
    net_user = rollup_project_minute.net_user + EXCLUDED.net_user,
    net_auth = rollup_project_minute.net_auth + EXCLUDED.net_auth,
    net_success = rollup_project_minute.net_success + EXCLUDED.net_success,
    net_unknown = rollup_project_minute.net_unknown + EXCLUDED.net_unknown,
    sessions = rollup_project_minute.sessions + EXCLUDED.sessions
''';

const _hourSql = '''
  INSERT INTO rollup_project_hour (
    project_id, receive_hour, device_hour, country,
    events, errors, crashes, network_total, network_success, network_error,
    net_critical, net_user, net_auth, net_success, net_unknown, sessions
  ) VALUES (
    @pid, @hr, @dh, @country,
    @n, @err, @crash, @net, @nets, @nete,
    @nc, @nu, @na, @ns, @nk, @sess
  )
  ON CONFLICT (project_id, receive_hour, device_hour, country) DO UPDATE SET
    events = rollup_project_hour.events + EXCLUDED.events,
    errors = rollup_project_hour.errors + EXCLUDED.errors,
    crashes = rollup_project_hour.crashes + EXCLUDED.crashes,
    network_total = rollup_project_hour.network_total + EXCLUDED.network_total,
    network_success = rollup_project_hour.network_success + EXCLUDED.network_success,
    network_error = rollup_project_hour.network_error + EXCLUDED.network_error,
    net_critical = rollup_project_hour.net_critical + EXCLUDED.net_critical,
    net_user = rollup_project_hour.net_user + EXCLUDED.net_user,
    net_auth = rollup_project_hour.net_auth + EXCLUDED.net_auth,
    net_success = rollup_project_hour.net_success + EXCLUDED.net_success,
    net_unknown = rollup_project_hour.net_unknown + EXCLUDED.net_unknown,
    sessions = rollup_project_hour.sessions + EXCLUDED.sessions
''';

const _routeSql = '''
  INSERT INTO rollup_route_hour (
    project_id, receive_hour, device_hour, method, route,
    calls, errors, success, expected, lat_lt100, lat_lt300, lat_lt1000, lat_lt3000, lat_gte3000,
    duration_sum_ms, duration_count
  ) VALUES (
    @pid, @hr, @dh, @method, @route,
    @n, @err, @ok, @exp, @b100, @b300, @b1000, @b3000, @bhi,
    @sum, @cnt
  )
  ON CONFLICT (project_id, receive_hour, device_hour, method, route) DO UPDATE SET
    calls = rollup_route_hour.calls + EXCLUDED.calls,
    errors = rollup_route_hour.errors + EXCLUDED.errors,
    success = rollup_route_hour.success + EXCLUDED.success,
    expected = rollup_route_hour.expected + EXCLUDED.expected,
    lat_lt100 = rollup_route_hour.lat_lt100 + EXCLUDED.lat_lt100,
    lat_lt300 = rollup_route_hour.lat_lt300 + EXCLUDED.lat_lt300,
    lat_lt1000 = rollup_route_hour.lat_lt1000 + EXCLUDED.lat_lt1000,
    lat_lt3000 = rollup_route_hour.lat_lt3000 + EXCLUDED.lat_lt3000,
    lat_gte3000 = rollup_route_hour.lat_gte3000 + EXCLUDED.lat_gte3000,
    duration_sum_ms = rollup_route_hour.duration_sum_ms + EXCLUDED.duration_sum_ms,
    duration_count = rollup_route_hour.duration_count + EXCLUDED.duration_count
''';
