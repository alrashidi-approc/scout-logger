import 'dart:io';

import 'package:scout_server/config/server_config.dart';
import 'package:scout_server/db/scout_db.dart';
import 'package:scout_server/util/regroup_issues.dart';

/// `dart run bin/regroup_issues.dart --project X --dry-run|--apply`
Future<void> main(List<String> args) async {
  final dry = args.contains('--dry-run');
  final apply = args.contains('--apply');
  final i = args.indexOf('--project');
  if (i < 0 || i + 1 >= args.length || dry == apply) {
    stderr.writeln('Usage: regroup_issues --project <id> --dry-run|--apply');
    exitCode = 1;
    return;
  }
  try {
    final config = ServerConfig.load();
    final db = ScoutDb(config.dbConfig);
    await db.ping();
    final report = await regroupIssues(
      db,
      projectId: args[i + 1],
      apply: apply,
      payloadSplit: config.payloadSplit,
    );
    stdout.writeln(report.text);
    await db.close();
  } catch (e, st) {
    stderr.writeln('regroup_issues failed: $e');
    stderr.writeln(st);
    exitCode = 1;
  }
}
