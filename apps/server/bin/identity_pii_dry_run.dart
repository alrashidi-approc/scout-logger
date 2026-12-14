import 'dart:io';

import 'package:scout_server/config/server_config.dart';
import 'package:scout_server/db/scout_db.dart';
import 'package:scout_server/util/identity_mode.dart';

/// `dart run bin/identity_pii_dry_run.dart --dry-run|--apply`
Future<void> main(List<String> args) async {
  final dry = args.contains('--dry-run');
  final apply = args.contains('--apply');
  if (dry == apply) {
    stderr.writeln('Usage: identity_pii_dry_run --dry-run|--apply');
    exitCode = 1;
    return;
  }
  try {
    final config = ServerConfig.load();
    final db = ScoutDb(config.dbConfig);
    await db.ping();
    stdout.writeln(await identityPiiDryRun(db));
    if (apply) {
      final rows = await db.pool.execute('''
        SELECT id FROM projects
        WHERE COALESCE(settings->>'identityMode', 'hashed') <> 'full'
      ''');
      var n = 0;
      for (final row in rows) {
        n += await db.pool.runTx((conn) => applyIdentityPiiNull(conn, row[0] as String));
      }
      stdout.writeln('identity PII apply: nulled $n rows');
    }
    await db.close();
  } catch (e, st) {
    stderr.writeln('identity_pii_dry_run failed: $e');
    stderr.writeln(st);
    exitCode = 1;
  }
}
