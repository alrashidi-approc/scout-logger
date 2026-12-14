import 'dart:io';

import 'package:scout_server/config/server_config.dart';
import 'package:scout_server/db/scout_db.dart';
import 'package:scout_server/detectors/backtest.dart';

Future<void> main(List<String> args) async {
  String? projectId;
  var seed = false;
  for (var i = 0; i < args.length; i++) {
    if (args[i] == '--project' && i + 1 < args.length) projectId = args[++i];
    if (args[i] == '--seed') seed = true;
  }
  if (projectId == null || projectId.isEmpty) {
    stderr.writeln('usage: dart run bin/backtest.dart --project <id> [--seed]');
    exitCode = 64;
    return;
  }

  final config = ServerConfig.load();
  final db = ScoutDb(config.dbConfig);
  await runMigrations(db);
  if (seed) await seedProdIncidentLabels(db, projectId);
  final hours = await loadRollupHours(db, projectId);
  final labels = await loadIncidentLabels(db, projectId);
  final detections = replayRollupWindows(hours);
  final report = scoreDetections(detections: detections, labels: labels);
  await recordDetectionRun(db, projectId: projectId, report: report);
  stdout.writeln(report.toText());
  stdout.writeln('hours ${hours.length} labels ${labels.length} detections ${detections.length}');
  await db.close();
}
