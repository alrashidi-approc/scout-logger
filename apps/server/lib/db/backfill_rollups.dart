import 'dart:convert';

import 'package:postgres/postgres.dart';

import '../util/ingest_rollups.dart';
import '../util/rollup_batch.dart';
import '../util/user_identity.dart';
import 'scout_db.dart';

class RollupBackfillReport {
  const RollupBackfillReport({required this.events, required this.dryRun});

  final int events;
  final bool dryRun;

  @override
  String toString() =>
      '${dryRun ? 'dry-run' : 'apply'}: $events retained non-heartbeat event(s) → ingest rollups';
}

/// Rebuild S2-5 rollup tables from retained raw events. `--dry-run` counts only.
Future<RollupBackfillReport> backfillRollups(ScoutDb db, {required bool dryRun}) async {
  final conn = await db.connect();
  final events = (await conn.execute('''
    SELECT count(*)::int FROM events WHERE NOT is_heartbeat
  ''')).first[0] as int;
  if (dryRun) return RollupBackfillReport(events: events, dryRun: true);

  await conn.execute('''
    TRUNCATE rollup_project_minute, rollup_project_hour, rollup_issue_hour,
             rollup_route_hour, facet_values_day, issue_actors
  ''');

  const batch = 2000;
  String? after;
  while (true) {
    final rollups = RollupBatch();
    final rows = await conn.execute(
      Sql.named('''
        SELECT id, project_id, issue_id, type, occurred_at, received_at,
               user_id, install_id, environment, app_version, country, payload
        FROM events
        WHERE NOT is_heartbeat AND (@after::text IS NULL OR id > @after)
        ORDER BY id
        LIMIT @lim
      '''),
      parameters: {'after': after, 'lim': batch},
    );
    if (rows.isEmpty) break;
    for (final r in rows) {
      after = r[0] as String;
      final payload = _payload(r[11]);
      final type = r[3] as String;
      final occurredAt = (r[4] as DateTime).toUtc();
      final receivedAt = (r[5] as DateTime?)?.toUtc() ?? occurredAt;
      queueProjectRollups(
        rollups,
        projectId: r[1] as String,
        receivedAt: receivedAt,
        occurredAt: occurredAt,
        type: type,
        payload: payload,
        country: r[10] as String?,
        environment: r[8] as String?,
        appVersion: r[9] as String?,
        deviceName: _deviceName(payload),
      );
      final issueId = r[2] as String?;
      if (issueId != null) {
        queueIssueRollup(
          rollups,
          projectId: r[1] as String,
          issueId: issueId,
          receivedAt: receivedAt,
          occurredAt: occurredAt,
          type: type,
          payload: payload,
          userId: r[6] as String?,
          installId: r[7] as String? ?? installIdFromPayload(payload),
        );
      }
    }
    await rollups.apply(conn);
  }
  return RollupBackfillReport(events: events, dryRun: false);
}

Map<String, dynamic> _payload(Object? raw) {
  if (raw is Map) return Map<String, dynamic>.from(raw);
  if (raw is String) return Map<String, dynamic>.from(jsonDecode(raw) as Map);
  return <String, dynamic>{};
}

String? _deviceName(Map<String, dynamic> payload) {
  final device = payload['device'];
  if (device is! Map) return null;
  for (final key in ['deviceName', 'deviceModel', 'model']) {
    final v = device[key]?.toString().trim();
    if (v != null && v.isNotEmpty) return v;
  }
  return null;
}
