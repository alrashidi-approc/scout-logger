@Tags(['db'])
library;

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';
import 'package:scout_server/db/migrate_events_to_partitions.dart';
import 'package:scout_server/retention/partition_manager.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();
  final store = ScoutStore(db);
  final rollback = ScoutStore(db, eventsPartitions: false);
  var n = 0;

  Future<String> newProject() async {
    final id = 'p${n++}';
    await (await db.connect()).execute(
      Sql.named('INSERT INTO projects (id, name, slug) VALUES (@id, @id, @id)'),
      parameters: {'id': id},
    );
    return id;
  }

  Future<ResultRow> one(String sql, [Map<String, Object?> params = const {}]) async =>
      (await (await db.connect()).execute(Sql.named(sql), parameters: params)).first;

  Future<int> count(String sql, [Map<String, Object?> params = const {}]) async =>
      (await one(sql, params))[0] as int;

  Future<void> ingestLog(String pid, {String message = 'kept'}) => store.ingestBatch(
        projectId: pid,
        keyId: 'k',
        enrichment: const {},
        events: [
          IngestEvent(
            type: 'log',
            timestamp: DateTime.now().toUtc().toIso8601String(),
            payload: {'level': 'info', 'message': message},
          ),
        ],
      );

  test('migration creates events_p ranged on received_at with composite PK', () async {
    final part = await one('''
      SELECT partstrat::text FROM pg_partitioned_table t
      JOIN pg_class c ON c.oid = t.partrelid
      WHERE c.relname = 'events_p'
    ''');
    expect(part[0], 'r');
    final pk = await one('''
      SELECT pg_get_constraintdef(oid) FROM pg_constraint
      WHERE conrelid = 'events_p'::regclass AND contype = 'p'
    ''');
    expect(pk[0].toString(), contains('id'));
    expect(pk[0].toString(), contains('received_at'));
    expect(
      await count('''
        SELECT count(*)::int FROM pg_constraint
        WHERE conrelid = 'events'::regclass AND conname = 'events_issue_id_fkey'
      '''),
      0,
    );
    expect(
      await count("SELECT count(*)::int FROM pg_class WHERE relname = 'event_details_p'"),
      1,
    );
  });

  test('dashboard timed reads disable JIT so partitioned WAF scans stay cheap', () async {
    final timed = await db.timed('5s', (s) => s.execute('SHOW jit'));
    expect(timed.first[0], 'off');
  });

  test('ingest dual-writes the hot row onto events_p before the swap', () async {
    final pid = await newProject();
    await ingestLog(pid, message: 'dual');
    final id = (await one('SELECT id FROM events WHERE project_id = @pid', {'pid': pid}))[0] as String;
    expect(await count('SELECT count(*)::int FROM events_p WHERE id = @id', {'id': id}), 1);
    expect(await count('SELECT count(*)::int FROM event_details_p WHERE event_id = @id', {'id': id}), 1);
  });

  test('EVENTS_PARTITIONS=false skips the dual-write', () async {
    final pid = await newProject();
    await rollback.ingestBatch(
      projectId: pid,
      keyId: 'k',
      enrichment: const {},
      events: [
        IngestEvent(
          type: 'log',
          timestamp: DateTime.now().toUtc().toIso8601String(),
          payload: {'level': 'info', 'message': 'heap'},
        ),
      ],
    );
    final id = (await one('SELECT id FROM events WHERE project_id = @pid', {'pid': pid}))[0] as String;
    expect(await count('SELECT count(*)::int FROM events_p WHERE id = @id', {'id': id}), 0);
  });

  test('dry-run copy reports retained rows and leaves events unpartitioned', () async {
    final pid = await newProject();
    await ingestLog(pid);
    final report = await migrateEventsToPartitions(db, dryRun: true);
    expect(report.dryRun, isTrue);
    expect(report.events, greaterThan(0));
    expect(
      await count("SELECT count(*)::int FROM pg_partitioned_table t JOIN pg_class c ON c.oid = t.partrelid WHERE c.relname = 'events'"),
      0,
    );
  });

  test('swap makes events partitioned and getEvent still returns the full payload', () async {
    final pid = await newProject();
    await store.ingestBatch(
      projectId: pid,
      keyId: 'k',
      enrichment: {
        'geo': {'country': 'KW'},
      },
      events: [
        IngestEvent(
          type: 'network',
          timestamp: DateTime.now().toUtc().toIso8601String(),
          payload: {
            'level': 'error',
            'network': {
              'method': 'GET',
              'url': 'https://api.test/orders',
              'statusCode': 500,
              'response': {'body': 'full-body'},
            },
            'breadcrumbs': [
              {'message': 'crumb'},
            ],
          },
        ),
      ],
    );
    final id = (await one('SELECT id FROM events WHERE project_id = @pid', {'pid': pid}))[0] as String;
    await migrateEventsToPartitions(db, dryRun: false);
    expect(
      await count("SELECT count(*)::int FROM pg_partitioned_table t JOIN pg_class c ON c.oid = t.partrelid WHERE c.relname = 'events'"),
      1,
    );
    expect(await count("SELECT count(*)::int FROM pg_class WHERE relname = 'events_legacy'"), 1);
    final event = (await store.getEvent(pid, id))!;
    expect(((event['payload'] as Map)['network'] as Map)['response'], isA<Map>());
    expect((event['payload'] as Map)['breadcrumbs'], isA<List>());
  });

  test('partition manager creates the next 7 days', () async {
    await migrateEventsToPartitions(db, dryRun: false);
    final manager = PartitionManager(db);
    await manager.ensurePartitions();
    final today = DateTime.now().toUtc();
    for (var i = 0; i <= 7; i++) {
      final day = DateTime.utc(today.year, today.month, today.day).add(Duration(days: i));
      final name =
          'events_${day.year.toString().padLeft(4, '0')}${day.month.toString().padLeft(2, '0')}${day.day.toString().padLeft(2, '0')}';
      expect(await count("SELECT count(*)::int FROM pg_class WHERE relname = @n", {'n': name}), 1, reason: name);
    }
  });

  test('retention drops a fully expired day partition', () async {
    await migrateEventsToPartitions(db, dryRun: false);
    final pid = await newProject();
    await ingestLog(pid, message: 'old');
    final id = (await one('SELECT id FROM events WHERE project_id = @pid', {'pid': pid}))[0] as String;
    final old = DateTime.now().toUtc().subtract(const Duration(days: 100));
    final manager = PartitionManager(db);
    await manager.ensureDay(old);
    await (await db.connect()).execute(
      Sql.named('''
        UPDATE events SET received_at = @at, occurred_at = @at, created_at = @at WHERE id = @id
      '''),
      parameters: {'at': old, 'id': id},
    );
    await (await db.connect()).execute(
      Sql.named('UPDATE event_details SET received_at = @at WHERE event_id = @id'),
      parameters: {'at': old, 'id': id},
    );
    final deleted = await store.purgeExpiredEvents(
      pid,
      retention: const ProjectRetentionConfig(routineDays: 30, errorDays: 90),
    );
    expect(deleted, greaterThan(0));
    expect(await count('SELECT count(*)::int FROM events WHERE id = @id', {'id': id}), 0);
    final day = DateTime.utc(old.year, old.month, old.day);
    final name =
        'events_${day.year.toString().padLeft(4, '0')}${day.month.toString().padLeft(2, '0')}${day.day.toString().padLeft(2, '0')}';
    expect(await count("SELECT count(*)::int FROM pg_class WHERE relname = @n", {'n': name}), 0);
  });

  test('expired routine rows inside a kept day are deleted without dropping the partition', () async {
    await migrateEventsToPartitions(db, dryRun: false);
    final pid = await newProject();
    await ingestLog(pid, message: 'routine-old');
    final id = (await one('SELECT id FROM events WHERE project_id = @pid', {'pid': pid}))[0] as String;
    final old = DateTime.now().toUtc().subtract(const Duration(days: 40));
    await PartitionManager(db).ensureDay(old);
    await (await db.connect()).execute(
      Sql.named('UPDATE events SET received_at = @at, occurred_at = @at WHERE id = @id'),
      parameters: {'at': old, 'id': id},
    );
    await store.purgeExpiredEvents(pid, retention: const ProjectRetentionConfig(routineDays: 30, errorDays: 90));
    expect(await count('SELECT count(*)::int FROM events WHERE id = @id', {'id': id}), 0);
    final day = DateTime.utc(old.year, old.month, old.day);
    final name =
        'events_${day.year.toString().padLeft(4, '0')}${day.month.toString().padLeft(2, '0')}${day.day.toString().padLeft(2, '0')}';
    expect(await count("SELECT count(*)::int FROM pg_class WHERE relname = @n", {'n': name}), 1);
  });

  test('rollback swaps the heap table back', () async {
    await migrateEventsToPartitions(db, dryRun: false);
    final report = await migrateEventsToPartitions(db, dryRun: false, rollback: true);
    expect(report.rolledBack, isTrue);
    expect(
      await count("SELECT count(*)::int FROM pg_partitioned_table t JOIN pg_class c ON c.oid = t.partrelid WHERE c.relname = 'events'"),
      0,
    );
  });
}
