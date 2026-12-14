import 'dart:io';

import 'package:scout_server/config/server_config.dart';
import 'package:scout_server/db/migrate_events_to_partitions.dart';
import 'package:scout_server/db/scout_db.dart';

/// Copy retained events onto daily partitions and swap names.
///
///   dart run bin/migrate_events_to_partitions.dart --dry-run
///   dart run bin/migrate_events_to_partitions.dart
///   dart run bin/migrate_events_to_partitions.dart --rollback
Future<void> main(List<String> args) async {
  final dry = args.contains('--dry-run');
  final rollback = args.contains('--rollback');
  ScoutDb? db;
  try {
    final config = ServerConfig.load();
    db = ScoutDb(config.dbConfig);
    await db.ping();
    final report = await migrateEventsToPartitions(db, dryRun: dry, rollback: rollback);
    stdout.writeln(report);
  } catch (e, st) {
    stderr.writeln('Partition migrate failed: $e');
    stderr.writeln(st);
    exitCode = 1;
  } finally {
    await db?.close();
  }
}
