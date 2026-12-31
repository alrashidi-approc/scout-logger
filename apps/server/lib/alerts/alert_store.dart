import 'dart:convert';

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';

import '../db/scout_db.dart';
import '../util/ids.dart';

class AlertStore {
  AlertStore(this.db);

  final ScoutDb db;

  Future<ProjectAlertSettings> getSettings(String projectId) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('SELECT settings FROM projects WHERE id = @id'),
      parameters: {'id': projectId},
    );
    if (rows.isEmpty) throw ArgumentError('Project not found');
    return settingsFromProject(rows.first[0]);
  }

  Future<int> notificationMaxPerHour(String projectId) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named("SELECT settings->'notifications'->>'maxAlertsPerHour' FROM projects WHERE id = @id"),
      parameters: {'id': projectId},
    );
    return int.tryParse('${rows.firstOrNull?[0] ?? ''}') ?? kDefaultMaxAlertsPerHour;
  }

  Future<ProjectAlertSettings> updateSettings(
    String projectId,
    Map<String, dynamic> patch,
  ) async {
    final current = await getSettings(projectId);
    final merged = ProjectAlertSettings.fromJson({
      ...current.toJson(),
      ...patch,
      if (patch['quietHours'] is Map)
        'quietHours': {
          ...current.quietHours.toJson(),
          ...Map<String, dynamic>.from(patch['quietHours'] as Map),
        },
      if (patch['patternOverrides'] is Map)
        'patternOverrides': {
          ...current.patternOverrides,
          ...Map<String, dynamic>.from(patch['patternOverrides'] as Map),
        },
    });
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        UPDATE projects SET settings = jsonb_set(
          COALESCE(settings, '{}'::jsonb),
          '{alerts}',
          @alerts::jsonb,
          true
        )
        WHERE id = @id
      '''),
      parameters: {'id': projectId, 'alerts': jsonEncode(merged.toJson())},
    );
    return merged;
  }

  Future<Map<String, dynamic>?> openIncident(String projectId, String fingerprint) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('''
        SELECT id, project_id, fingerprint, status, severity, title, opened_at, last_seen_at,
               resolved_at, last_alert_severity, last_alert_at, alert_count, payload
        FROM alert_incidents
        WHERE project_id = @pid AND fingerprint = @fp AND status = 'open'
        LIMIT 1
      '''),
      parameters: {'pid': projectId, 'fp': fingerprint},
    );
    return rows.isEmpty ? null : _incident(rows.first);
  }

  Future<List<Map<String, dynamic>>> openIncidents(String projectId) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('''
        SELECT id, project_id, fingerprint, status, severity, title, opened_at, last_seen_at,
               resolved_at, last_alert_severity, last_alert_at, alert_count, payload
        FROM alert_incidents
        WHERE project_id = @pid AND status = 'open'
      '''),
      parameters: {'pid': projectId},
    );
    return [for (final r in rows) _incident(r)];
  }

  Future<Map<String, dynamic>> upsertIncident({
    required String projectId,
    required String fingerprint,
    required String severity,
    required String title,
    required Map<String, dynamic> payload,
    DateTime? now,
  }) async {
    final existing = await openIncident(projectId, fingerprint);
    final conn = await db.connect();
    final at = (now ?? DateTime.now()).toUtc();
    if (existing != null) {
      await conn.execute(
        Sql.named('''
          UPDATE alert_incidents
          SET severity = @sev, title = @title, last_seen_at = @at, payload = @payload::jsonb
          WHERE id = @id
        '''),
        parameters: {
          'id': existing['id'],
          'sev': severity,
          'title': title,
          'at': at,
          'payload': jsonEncode(payload),
        },
      );
      return {...existing, 'severity': severity, 'title': title, 'payload': payload};
    }
    final id = newId();
    await conn.execute(
      Sql.named('''
        INSERT INTO alert_incidents (
          id, project_id, fingerprint, status, severity, title, opened_at, last_seen_at, payload
        ) VALUES (
          @id, @pid, @fp, 'open', @sev, @title, @at, @at, @payload::jsonb
        )
      '''),
      parameters: {
        'id': id,
        'pid': projectId,
        'fp': fingerprint,
        'sev': severity,
        'title': title,
        'at': at,
        'payload': jsonEncode(payload),
      },
    );
    return {
      'id': id,
      'projectId': projectId,
      'fingerprint': fingerprint,
      'status': 'open',
      'severity': severity,
      'title': title,
      'alertCount': 0,
      'payload': payload,
    };
  }

  Future<void> markAlerted({
    required String incidentId,
    required String severity,
    DateTime? now,
  }) async {
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        UPDATE alert_incidents
        SET last_alert_severity = @sev, last_alert_at = @at, alert_count = alert_count + 1
        WHERE id = @id
      '''),
      parameters: {
        'id': incidentId,
        'sev': severity,
        'at': (now ?? DateTime.now()).toUtc(),
      },
    );
  }

  Future<void> resolveIncident(String incidentId, {DateTime? now}) async {
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        UPDATE alert_incidents
        SET status = 'resolved', resolved_at = @at, last_seen_at = @at
        WHERE id = @id AND status = 'open'
      '''),
      parameters: {'id': incidentId, 'at': (now ?? DateTime.now()).toUtc()},
    );
  }

  Future<String> insertEvent({
    required String projectId,
    String? incidentId,
    String? problemId,
    String? patternId,
    int? patternVer,
    required String kind,
    required String decision,
    String? suppressReason,
    String? severity,
    required Map<String, dynamic> payload,
    DateTime? now,
  }) async {
    final conn = await db.connect();
    final id = newId();
    await conn.execute(
      Sql.named('''
        INSERT INTO alert_events (
          id, project_id, incident_id, problem_id, pattern_id, pattern_ver,
          kind, decision, suppress_reason, severity, payload, created_at
        ) VALUES (
          @id, @pid, @iid, @prob, @pat, @ver, @kind, @dec, @reason, @sev, @payload::jsonb, @at
        )
      '''),
      parameters: {
        'id': id,
        'pid': projectId,
        'iid': incidentId,
        'prob': problemId,
        'pat': patternId,
        'ver': patternVer,
        'kind': kind,
        'dec': decision,
        'reason': suppressReason,
        'sev': severity,
        'payload': jsonEncode(payload),
        'at': (now ?? DateTime.now()).toUtc(),
      },
    );
    return id;
  }

  Future<void> logDelivery({
    required String eventId,
    required String channel,
    required String status,
    String? errorMessage,
  }) async {
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        INSERT INTO alert_deliveries (alert_event_id, channel, status, error_message)
        VALUES (@id, @ch, @st, @err)
      '''),
      parameters: {'id': eventId, 'ch': channel, 'st': status, 'err': errorMessage},
    );
  }

  Future<int> sentCountSince(String projectId, {int minutes = 60}) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('''
        SELECT COUNT(*)::int FROM alert_events
        WHERE project_id = @pid
          AND decision = 'sent'
          AND kind <> 'test'
          AND created_at >= now() - (@mins::text || ' minutes')::interval
      '''),
      parameters: {'pid': projectId, 'mins': minutes},
    );
    return (rows.first[0] as int?) ?? 0;
  }

  Future<List<Map<String, dynamic>>> history(
    String projectId, {
    DateTime? from,
    DateTime? to,
    String? decision,
    int limit = 200,
  }) async {
    return db.timed('5s', (conn) async {
      final rows = await conn.execute(
        Sql.named('''
          SELECT e.id, e.incident_id, e.problem_id, e.pattern_id, e.pattern_ver, e.kind,
                 e.decision, e.suppress_reason, e.severity, e.payload, e.created_at,
                 i.title, i.fingerprint, i.status
          FROM alert_events e
          LEFT JOIN alert_incidents i ON i.id = e.incident_id
          WHERE e.project_id = @pid
            AND (@from::timestamptz IS NULL OR e.created_at >= @from)
            AND (@to::timestamptz IS NULL OR e.created_at < @to)
            AND (@dec::text IS NULL OR e.decision = @dec)
          ORDER BY e.created_at DESC
          LIMIT @lim
        '''),
        parameters: {
          'pid': projectId,
          'from': from,
          'to': to,
          'dec': decision,
          'lim': limit.clamp(1, 500),
        },
      );
      final events = [for (final r in rows) _event(r)];
      if (events.isEmpty) return events;
      final ids = [for (final e in events) e['id'] as String];
      final deliveries = await conn.execute(
        Sql.named('''
          SELECT alert_event_id, channel, status, error_message, created_at
          FROM alert_deliveries
          WHERE alert_event_id = ANY(@ids)
          ORDER BY created_at
        '''),
        parameters: {'ids': ids},
      );
      final byEvent = <String, List<Map<String, dynamic>>>{};
      for (final d in deliveries) {
        byEvent.putIfAbsent(d[0] as String, () => []).add({
          'channel': d[1],
          'status': d[2],
          if (d[3] != null) 'errorMessage': d[3],
          'createdAt': (d[4] as DateTime).toUtc().toIso8601String(),
        });
      }
      return [
        for (final e in events) {...e, 'deliveries': byEvent[e['id']] ?? const []},
      ];
    });
  }

  Future<List<Map<String, dynamic>>> heldEvents(String projectId) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('''
        SELECT id, incident_id, problem_id, pattern_id, pattern_ver, kind,
               decision, suppress_reason, severity, payload, created_at
        FROM alert_events
        WHERE project_id = @pid
          AND (
            suppress_reason IN ('quiet_hours', 'rate_limit')
            OR (severity = 'low' AND kind IN ('opened', 'escalated'))
          )
          AND created_at >= now() - interval '24 hours'
        ORDER BY created_at DESC
        LIMIT 100
      '''),
      parameters: {'pid': projectId},
    );
    return [for (final r in rows) _event(r)];
  }

  Future<bool> digestSentToday(String projectId, DateTime localDay) async {
    final conn = await db.connect();
    final start = DateTime.utc(localDay.year, localDay.month, localDay.day)
        .subtract(const Duration(hours: 14));
    final rows = await conn.execute(
      Sql.named('''
        SELECT 1 FROM alert_events
        WHERE project_id = @pid AND kind = 'digest' AND created_at >= @from
        LIMIT 1
      '''),
      parameters: {'pid': projectId, 'from': start},
    );
    return rows.isNotEmpty;
  }
}

ProjectAlertSettings settingsFromProject(Object? settings) {
  final map = settings is Map ? Map<String, dynamic>.from(settings) : <String, dynamic>{};
  return ProjectAlertSettings.fromJson(
    map['alerts'] is Map ? Map<String, dynamic>.from(map['alerts'] as Map) : null,
  );
}

Map<String, dynamic> _incident(ResultRow r) {
  String? iso(Object? v) => v is DateTime ? v.toUtc().toIso8601String() : v?.toString();
  final payload = r[12];
  return {
    'id': r[0],
    'projectId': r[1],
    'fingerprint': r[2],
    'status': r[3],
    'severity': r[4],
    'title': r[5],
    'openedAt': iso(r[6]),
    'lastSeenAt': iso(r[7]),
    if (r[8] != null) 'resolvedAt': iso(r[8]),
    if (r[9] != null) 'lastAlertSeverity': r[9],
    if (r[10] != null) 'lastAlertAt': iso(r[10]),
    'alertCount': r[11],
    'payload': payload is Map ? Map<String, dynamic>.from(payload) : <String, dynamic>{},
  };
}

Map<String, dynamic> _event(ResultRow r) {
  String? iso(Object? v) => v is DateTime ? v.toUtc().toIso8601String() : v?.toString();
  final payload = r[9];
  return {
    'id': r[0],
    'incidentId': r[1],
    'problemId': r[2],
    'patternId': r[3],
    'patternVer': r[4],
    'kind': r[5],
    'decision': r[6],
    if (r[7] != null) 'suppressReason': r[7],
    if (r[8] != null) 'severity': r[8],
    'payload': payload is Map ? Map<String, dynamic>.from(payload) : <String, dynamic>{},
    'createdAt': iso(r[10]),
    if (r.length > 11 && r[11] != null) 'title': r[11],
    if (r.length > 12 && r[12] != null) 'fingerprint': r[12],
    if (r.length > 13 && r[13] != null) 'incidentStatus': r[13],
  };
}
