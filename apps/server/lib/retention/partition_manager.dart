import 'package:postgres/postgres.dart';

import '../db/scout_db.dart';

/// Creates daily event partitions ahead of ingest and drops fully expired days.
class PartitionManager {
  PartitionManager(this.db, {this.aheadDays = 7});

  final ScoutDb db;
  final int aheadDays;

  static String dayName(DateTime day) {
    final d = DateTime.utc(day.year, day.month, day.day);
    return 'events_${d.year.toString().padLeft(4, '0')}${d.month.toString().padLeft(2, '0')}${d.day.toString().padLeft(2, '0')}';
  }

  static String detailsName(DateTime day) => dayName(day).replaceFirst('events_', 'event_details_');

  Future<String> parentEvents() async {
    final conn = await db.connect();
    final rows = await conn.execute('SELECT to_regclass(\'events_p\')::text');
    return rows.first[0] == null ? 'events' : 'events_p';
  }

  Future<String> parentDetails() async {
    final conn = await db.connect();
    final rows = await conn.execute('SELECT to_regclass(\'event_details_p\')::text');
    return rows.first[0] == null ? 'event_details' : 'event_details_p';
  }

  Future<void> ensureDay(DateTime day) async {
    final start = DateTime.utc(day.year, day.month, day.day);
    final end = start.add(const Duration(days: 1));
    final conn = await db.connect();
    await _ensureChild(
      conn,
      parent: await parentEvents(),
      child: dayName(start),
      fallback: (await parentEvents()) == 'events' ? 'events_default' : 'events_default',
      start: start,
      end: end,
      rangeCol: 'received_at',
    );
    await _ensureChild(
      conn,
      parent: await parentDetails(),
      child: detailsName(start),
      fallback: 'event_details_default',
      start: start,
      end: end,
      rangeCol: 'received_at',
    );
  }

  Future<void> _ensureChild(
    Session conn, {
    required String parent,
    required String child,
    required String fallback,
    required DateTime start,
    required DateTime end,
    required String rangeCol,
  }) async {
    final exists = await conn.execute(Sql.named("SELECT to_regclass(@n)::text"), parameters: {'n': child});
    if (exists.first[0] != null) return;
    final from = start.toIso8601String();
    final to = end.toIso8601String();
    final hasDefault = (await conn.execute(Sql.named("SELECT to_regclass(@n)::text"), parameters: {'n': fallback})).first[0] != null;
    if (hasDefault) {
      await conn.execute('ALTER TABLE $parent DETACH PARTITION $fallback');
    }
    await conn.execute('''
      CREATE TABLE IF NOT EXISTS $child PARTITION OF $parent
        FOR VALUES FROM ('$from') TO ('$to')
    ''');
    if (hasDefault) {
      await conn.execute('''
        INSERT INTO $parent
        SELECT * FROM $fallback
        WHERE $rangeCol >= '$from'::timestamptz AND $rangeCol < '$to'::timestamptz
      ''');
      await conn.execute('''
        DELETE FROM $fallback
        WHERE $rangeCol >= '$from'::timestamptz AND $rangeCol < '$to'::timestamptz
      ''');
      await conn.execute('ALTER TABLE $parent ATTACH PARTITION $fallback DEFAULT');
    }
  }

  Future<void> ensurePartitions({DateTime? now}) async {
    final today = now ?? DateTime.now().toUtc();
    final start = DateTime.utc(today.year, today.month, today.day);
    for (var i = 0; i <= aheadDays; i++) {
      await ensureDay(start.add(Duration(days: i)));
    }
  }

  Future<int> dropExpiredPartitions({required DateTime cutoff}) async {
    final conn = await db.connect();
    final parent = await parentEvents();
    final details = await parentDetails();
    final rows = await conn.execute(
      Sql.named('''
        SELECT c.relname, pg_get_expr(c.relpartbound, c.oid) AS bound
        FROM pg_inherits i
        JOIN pg_class c ON c.oid = i.inhrelid
        JOIN pg_class p ON p.oid = i.inhparent
        WHERE p.relname = @parent
      '''),
      parameters: {'parent': parent},
    );
    var dropped = 0;
    for (final row in rows) {
      final name = row[0] as String;
      final bound = row[1]?.toString() ?? '';
      if (bound.contains('DEFAULT')) continue;
      final to = RegExp(r"TO \('([^']+)'\)").firstMatch(bound)?.group(1);
      if (to == null) continue;
      final end = DateTime.parse(to).toUtc();
      if (end.isAfter(cutoff)) continue;
      await conn.execute('DROP TABLE IF EXISTS $name');
      final detailsChild = name.replaceFirst('events_', 'event_details_');
      await conn.execute('DROP TABLE IF EXISTS $detailsChild');
      dropped++;
    }
    if (details.isEmpty) return dropped;
    return dropped;
  }

  Future<void> dropLegacyIfExpired({Duration keep = const Duration(days: 7)}) async {
    final conn = await db.connect();
    final swapped = await conn.execute('SELECT swapped_at FROM events_partition_state WHERE id = 1');
    if (swapped.isEmpty || swapped.first[0] == null) return;
    final at = (swapped.first[0] as DateTime).toUtc();
    if (DateTime.now().toUtc().difference(at) < keep) return;
    await conn.execute('DROP TABLE IF EXISTS event_details_legacy');
    await conn.execute('DROP TABLE IF EXISTS events_legacy');
  }
}
