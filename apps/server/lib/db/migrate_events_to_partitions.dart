import 'dart:convert';

import 'package:postgres/postgres.dart';

import '../retention/partition_manager.dart';
import 'scout_db.dart';

class PartitionMigrateReport {
  const PartitionMigrateReport({
    required this.events,
    required this.dryRun,
    this.copied = 0,
    this.swapped = false,
    this.rolledBack = false,
  });

  final int events;
  final bool dryRun;
  final int copied;
  final bool swapped;
  final bool rolledBack;

  @override
  String toString() {
    if (rolledBack) return 'rollback: swapped heap events back';
    if (dryRun) return 'dry-run: $events retained event(s) → events_p';
    return 'apply: copied $copied / $events event(s); swapped=$swapped';
  }
}

const _eventCols = '''
  id, project_id, issue_id, type, occurred_at, user_id, session_id, release, environment,
  platform, app_version, country, region, city, message, payload, enrichment, created_at,
  install_id, search_text, status_code, content_type, route, received_at, level, category,
  failure_kind, is_error, is_success, is_heartbeat
''';

Future<bool> _partitioned(Session conn, String table) async {
  final rows = await conn.execute(
    Sql.named('''
      SELECT 1 FROM pg_partitioned_table t
      JOIN pg_class c ON c.oid = t.partrelid
      WHERE c.relname = @t
    '''),
    parameters: {'t': table},
  );
  return rows.isNotEmpty;
}

Future<void> _swap(ScoutDb db, {required bool rollback}) async {
  for (var attempt = 1;; attempt++) {
    try {
      await db.pool.runTx((tx) async {
        await tx.execute("SET LOCAL lock_timeout = '2s'");
        if (rollback) {
          await tx.execute('ALTER TABLE events RENAME TO events_p');
          await tx.execute('ALTER TABLE events_legacy RENAME TO events');
          await tx.execute('ALTER TABLE event_details RENAME TO event_details_p');
          await tx.execute('ALTER TABLE event_details_legacy RENAME TO event_details');
          await tx.execute('UPDATE events_partition_state SET swapped_at = NULL WHERE id = 1');
        } else {
          await tx.execute('ALTER TABLE events RENAME TO events_legacy');
          await tx.execute('ALTER TABLE events_p RENAME TO events');
          await tx.execute('ALTER TABLE event_details RENAME TO event_details_legacy');
          await tx.execute('ALTER TABLE event_details_p RENAME TO event_details');
          await tx.execute('UPDATE events_partition_state SET swapped_at = now() WHERE id = 1');
        }
      });
      return;
    } on ServerException catch (e) {
      if (e.code != '55P03' || attempt == 5) rethrow;
      await Future<void>.delayed(Duration(milliseconds: 200 * attempt));
    }
  }
}

/// Copy retained rows onto daily partitions, then swap names.
/// `--dry-run` counts only. `--rollback` swaps the heap table back.
Future<PartitionMigrateReport> migrateEventsToPartitions(
  ScoutDb db, {
  required bool dryRun,
  bool rollback = false,
}) async {
  final conn = await db.connect();
  final events = (await conn.execute('SELECT count(*)::int FROM events')).first[0] as int;
  if (dryRun) return PartitionMigrateReport(events: events, dryRun: true);

  if (rollback) {
    if (!await _partitioned(conn, 'events')) {
      return PartitionMigrateReport(events: events, dryRun: false, rolledBack: true);
    }
    await _swap(db, rollback: true);
    return PartitionMigrateReport(events: events, dryRun: false, rolledBack: true);
  }

  if (await _partitioned(conn, 'events')) {
    return PartitionMigrateReport(events: events, dryRun: false, copied: events, swapped: true);
  }

  final manager = PartitionManager(db);
  final bounds = await conn.execute('SELECT min(received_at), max(received_at) FROM events');
  final minAt = bounds.first[0] as DateTime?;
  final maxAt = bounds.first[1] as DateTime?;
  if (minAt != null && maxAt != null) {
    var day = DateTime.utc(minAt.toUtc().year, minAt.toUtc().month, minAt.toUtc().day);
    final last = DateTime.utc(maxAt.toUtc().year, maxAt.toUtc().month, maxAt.toUtc().day);
    while (!day.isAfter(last)) {
      await manager.ensureDay(day);
      day = day.add(const Duration(days: 1));
    }
  }
  await manager.ensurePartitions();

  const batch = 5000;
  var copied = 0;
  DateTime? afterAt;
  String? afterId;
  while (true) {
    final rows = await conn.execute(
      Sql.named('''
        SELECT $_eventCols FROM events
        WHERE (@afterAt::timestamptz IS NULL)
           OR (received_at, id) > (@afterAt::timestamptz, @afterId)
        ORDER BY received_at, id
        LIMIT @limit
      '''),
      parameters: {'afterAt': afterAt, 'afterId': afterId, 'limit': batch},
    );
    if (rows.isEmpty) break;
    for (final row in rows) {
      await conn.execute(
        Sql.named('''
          INSERT INTO events_p ($_eventCols)
          VALUES (
            @id, @pid, @iid, @type, @at, @uid, @sid, @rel, @env,
            @plat, @aver, @country, @region, @city, @msg, @payload::jsonb, @enrich::jsonb, @created,
            @inst, @search, @scode, @ctype, @route, @recv, @lvl, @cat,
            @fk, @ierr, @isucc, @ihb
          )
          ON CONFLICT (id, received_at) DO NOTHING
        '''),
        parameters: {
          'id': row[0],
          'pid': row[1],
          'iid': row[2],
          'type': row[3],
          'at': row[4],
          'uid': row[5],
          'sid': row[6],
          'rel': row[7],
          'env': row[8],
          'plat': row[9],
          'aver': row[10],
          'country': row[11],
          'region': row[12],
          'city': row[13],
          'msg': row[14],
          'payload': row[15] is String ? row[15] : jsonEncode(row[15]),
          'enrich': row[16] is String ? row[16] : jsonEncode(row[16]),
          'created': row[17],
          'inst': row[18],
          'search': row[19],
          'scode': row[20],
          'ctype': row[21],
          'route': row[22],
          'recv': row[23],
          'lvl': row[24],
          'cat': row[25],
          'fk': row[26],
          'ierr': row[27],
          'isucc': row[28],
          'ihb': row[29],
        },
      );
      copied++;
    }
    afterAt = rows.last[23] as DateTime;
    afterId = rows.last[0] as String;
    if (rows.length < batch) break;
  }

  await conn.execute('''
    INSERT INTO event_details_p (event_id, received_at, payload, enrichment)
    SELECT event_id, received_at, payload, enrichment FROM event_details
    ON CONFLICT (event_id, received_at) DO NOTHING
  ''');

  final guard = await conn.execute("SELECT to_regclass('event_ids_recent')::text");
  if (guard.first[0] == null) {
    throw StateError(
      'Refuse partition swap: event_ids_recent missing — apply migration 065 first '
      '(dedupe guard for retry-safe ingest)',
    );
  }

  await _swap(db, rollback: false);
  return PartitionMigrateReport(events: events, dryRun: false, copied: copied, swapped: true);
}
