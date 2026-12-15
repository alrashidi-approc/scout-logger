import 'dart:io';

import 'package:scout_server/config/server_config.dart';
import 'package:scout_server/db/backfill_rollups.dart';
import 'package:scout_server/db/scout_db.dart';

/// Rebuild minute/hour ingest rollups from retained events.
///
///   dart run bin/backfill_rollups.dart --dry-run
///   dart run bin/backfill_rollups.dart
Future<void> main(List<String> args) async {
  final dry = args.contains('--dry-run');
  ScoutDb? db;
  try {
    final config = ServerConfig.load();
    db = ScoutDb(config.dbConfig);
    await db.ping();
    final report = await backfillRollups(
      db,
      dryRun: dry,
      payloadSplit: config.payloadSplit,
    );
    stdout.writeln(report);
  } catch (e, st) {
    stderr.writeln('Rollup backfill failed: $e');
    stderr.writeln(st);
    exitCode = 1;
  } finally {
    await db?.close();
  }
}
