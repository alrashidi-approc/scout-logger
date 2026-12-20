import 'dart:io';

import 'package:scout_server/config/server_config.dart';
import 'package:scout_server/db/scout_db.dart';
import 'package:scout_server/patterns/shared_library.dart';

Future<void> main(List<String> args) async {
  String? out;
  for (var i = 0; i < args.length; i++) {
    if (args[i] == '--out' && i + 1 < args.length) out = args[++i];
  }
  if (out == null || out.isEmpty) {
    stderr.writeln('usage: dart run bin/export_shared_patterns.dart --out <dir>');
    exitCode = 64;
    return;
  }
  final config = ServerConfig.load();
  final db = ScoutDb(config.dbConfig);
  await runMigrations(db);
  final n = await exportSharedPatterns(db, out);
  stdout.writeln('exported $n');
  await db.close();
}
