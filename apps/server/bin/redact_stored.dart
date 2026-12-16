import 'dart:io';

import 'package:scout_server/config/server_config.dart';
import 'package:scout_server/db/scout_db.dart';
import 'package:scout_server/util/redact_stored.dart';
import 'package:scout_server/util/redaction.dart';

/// One-off purge of secrets already stored in Postgres.
///
/// Default is dry-run (prints counts + key names only — never values).
///
/// ```
/// dart run bin/redact_stored.dart --project <id>
/// dart run bin/redact_stored.dart --project <id> --apply \
///   --confirm-backup=/path/to/today.dump
/// ```
///
/// Apply also requires env `REDACT_APPLY=1`.
Future<void> main(List<String> args) async {
  final parsed = parseRedactStoredArgs(args);
  if (parsed.projectId == null || parsed.projectId!.isEmpty) {
    stderr.writeln(
      'Usage: dart run bin/redact_stored.dart --project <id> [--apply --confirm-backup=<dump>]\n'
      'Default is dry-run. Apply requires REDACT_APPLY=1 and a dump file modified today.',
    );
    exitCode = 1;
    return;
  }

  if (parsed.apply) {
    if (Platform.environment['REDACT_APPLY'] != '1') {
      stderr.writeln('Refusing --apply: set REDACT_APPLY=1');
      exitCode = 1;
      return;
    }
    final backup = parsed.confirmBackup;
    if (backup == null || backup.isEmpty) {
      stderr.writeln('Refusing --apply: pass --confirm-backup=<path to today\'s dump>');
      exitCode = 1;
      return;
    }
    if (!backupLooksToday(backup)) {
      stderr.writeln(
        'Refusing --apply: backup "$backup" missing or not modified today (local date).',
      );
      exitCode = 1;
      return;
    }
  }

  try {
    final config = ServerConfig.load();
    final db = ScoutDb(config.dbConfig);
    await db.ping();
    final mode = parsed.apply ? 'APPLY' : 'DRY-RUN';
    stdout.writeln('redact_stored $mode project=${parsed.projectId}');
    await runRedactStored(
      db,
      projectId: parsed.projectId!,
      apply: parsed.apply,
      sleepMs: parsed.sleepMs,
      extraKeys: mergeExtraKeys(),
    );
    await db.close();
  } catch (e, st) {
    stderr.writeln('redact_stored failed: $e');
    stderr.writeln(st);
    exitCode = 1;
  }
}
