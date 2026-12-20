import 'dart:convert';

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';

import '../db/scout_db.dart';

const capabilityNeeds = {
  'sessions': 'Needs: session ids on events (existing SDK session tracking)',
  'screens': 'Needs: screen.currentRoute on events (existing navigator observers)',
  'actions': 'Needs: enable trackAction in the app\'s existing SDK config',
  'network_all': 'Needs: enable networkLogScope all in the existing SDK config',
  'slow_calls': 'Needs: enable slow-call logging in the existing SDK config',
  'success_body': 'Needs: response size in network logs (enable capture success bodies in project SDK settings)',
  'content_length': 'Needs: response size in network logs (content-length header or capture success bodies)',
  'screen_trail': 'Needs: screenTrail on events (existing navigator observers)',
  'route_trail': 'Needs: session route trail',
  'lifecycle_crumbs': 'Needs: lifecycle breadcrumbs on later events',
  'failure_kind_v11': 'Needs: network.failure.kind from the existing SDK',
};

Map<String, bool> computeCapabilities({
  required List<Map<String, dynamic>> events,
  bool routeTrail = false,
}) {
  if (events.isEmpty) {
    return {for (final k in capabilityNeeds.keys) k: false, 'route_trail': routeTrail};
  }
  var withSession = 0;
  var withScreen = 0;
  var withAction = 0;
  var healthyNetwork = 0;
  var slowSuccess = 0;
  var successBody = 0;
  var contentLength = 0;
  var screenTrail = 0;
  var lifecycle = 0;
  var failureKind = 0;
  var network = 0;
  for (final e in events) {
    final payload = e['payload'] is Map ? Map<String, dynamic>.from(e['payload'] as Map) : e;
    final sid = e['session_id'] ?? e['sessionId'] ?? (payload['sessionId'] ?? (payload['user'] is Map ? (payload['user'] as Map)['sessionId'] : null));
    if (sid != null && sid.toString().isNotEmpty) withSession++;
    final screen = payload['screen'];
    if (screen is Map && (screen['currentRoute']?.toString().isNotEmpty ?? false)) withScreen++;
    final action = payload['action'];
    if (action is Map && (action['name']?.toString().isNotEmpty ?? false)) withAction++;
    if (payload['screenTrail'] is List && (payload['screenTrail'] as List).isNotEmpty) screenTrail++;
    final crumbs = payload['breadcrumbs'];
    if (crumbs is List && crumbs.any((c) => c is Map && c['type'] == 'lifecycle')) lifecycle++;
    final net = payload['network'];
    if (net is Map) {
      network++;
      final status = net['statusCode'];
      final hasResponse = net['hasResponse'] == true || status != null;
      final isError = e['is_error'] == true || net['error'] != null || (status is num && status >= 400);
      if (hasResponse && !isError) healthyNetwork++;
      final slow = net['slow'] == true;
      if (hasResponse && !isError && slow) slowSuccess++;
      final response = net['response'];
      if (response is Map && response['body'] != null) successBody++;
      final headers = response is Map ? response['headers'] : net['headers'];
      if (headers is Map && headers.keys.any((k) => k.toString().toLowerCase() == 'content-length')) {
        contentLength++;
      }
      final failure = net['failure'];
      if (failure is Map && failure['kind'] != null) failureKind++;
      if (e['failure_kind'] != null) failureKind++;
    }
  }
  final n = events.length;
  bool pct(int count, [double min = 0.8]) => count / n >= min;
  return {
    'sessions': pct(withSession),
    'screens': pct(withScreen, 0.2),
    'actions': withAction > 0,
    'network_all': healthyNetwork > 0,
    'slow_calls': slowSuccess > 0,
    'success_body': successBody > 0,
    'content_length': contentLength > 0,
    'screen_trail': screenTrail > 0,
    'route_trail': routeTrail,
    'lifecycle_crumbs': lifecycle > 0,
    'failure_kind_v11': failureKind > 0 || network == 0,
  };
}

bool patternRunnable(PatternDef pattern, Map<String, bool> caps) {
  if (caps.isEmpty) return true;
  return pattern.requires.every((r) => caps[r] == true);
}

String? patternNeeds(PatternDef pattern, Map<String, bool> caps) {
  if (caps.isEmpty) return null;
  for (final r in pattern.requires) {
    if (caps[r] != true) {
      if ((r == 'success_body' || r == 'content_length') && (caps['success_body'] == true || caps['content_length'] == true)) {
        continue;
      }
      return capabilityNeeds[r] ?? 'Needs: $r';
    }
  }
  return null;
}

class CapabilitiesJob {
  CapabilitiesJob(this.db);
  final ScoutDb db;

  Future<int> runAll() async {
    if (!(await db.ensureSchema()).patternsReady) return 0;
    final conn = await db.connect();
    var n = 0;
    for (final row in await conn.execute('SELECT id FROM projects')) {
      await runProject(row[0] as String);
      n++;
    }
    return n;
  }

  Future<Map<String, bool>> runProject(String projectId) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('''
        SELECT session_id, is_error, failure_kind, payload
        FROM events
        WHERE project_id = @pid
          AND NOT is_heartbeat
          AND received_at >= now() - interval '24 hours'
        ORDER BY received_at DESC
        LIMIT 200
      '''),
      parameters: {'pid': projectId},
    );
    final trail = await conn.execute(
      Sql.named('''
        SELECT 1 FROM app_sessions
        WHERE project_id = @pid AND route_trail IS NOT NULL AND cardinality(route_trail) > 0
        LIMIT 1
      '''),
      parameters: {'pid': projectId},
    );
    final events = [
      for (final r in rows)
        {
          'session_id': r[0],
          'is_error': r[1],
          'failure_kind': r[2],
          'payload': r[3] is Map ? Map<String, dynamic>.from(r[3] as Map) : <String, dynamic>{},
        },
    ];
    final caps = computeCapabilities(events: events, routeTrail: trail.isNotEmpty);
    await conn.execute(
      Sql.named('''
        INSERT INTO project_capabilities (project_id, caps, computed_at)
        VALUES (@pid, @caps::jsonb, now())
        ON CONFLICT (project_id) DO UPDATE SET caps = EXCLUDED.caps, computed_at = now()
      '''),
      parameters: {'pid': projectId, 'caps': jsonEncode(caps)},
    );
    return caps;
  }
}
