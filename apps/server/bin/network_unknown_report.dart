import 'dart:io';

import 'package:postgres/postgres.dart';
import 'package:scout_server/config/server_config.dart';
import 'package:scout_server/db/scout_db.dart';
import 'package:scout_server/util/ids.dart';

/// Read-only aggregate of unclassified network failures (counts only).
///
/// `dart run bin/network_unknown_report.dart [--project <id>] [--days 30]`
Future<void> main(List<String> args) async {
  String? projectId;
  var days = 30;
  for (var i = 0; i < args.length; i++) {
    if (args[i] == '--project' && i + 1 < args.length) projectId = args[++i];
    if (args[i].startsWith('--project=')) projectId = args[i].substring('--project='.length);
    if (args[i] == '--days' && i + 1 < args.length) days = int.tryParse(args[++i]) ?? 30;
  }

  try {
    final config = ServerConfig.load();
    final db = ScoutDb(config.dbConfig);
    await db.ping();
    final conn = await db.connect();
    final since = DateTime.now().toUtc().subtract(Duration(days: days));
    final rows = await conn.execute(
      Sql.named('''
        SELECT e.project_id,
               COALESCE(e.payload->'network'->>'errorType', '') AS error_type,
               COALESCE(e.payload->'network'->>'error', e.message, '') AS error_text,
               COALESCE(e.country, '') AS country,
               COUNT(*)::int AS n
        FROM events e
        WHERE e.type = 'network'
          AND e.occurred_at >= @since
          AND (@pid::text IS NULL OR e.project_id = @pid)
          AND (
            e.payload->'network'->'failure'->>'kind' IS NULL
            OR e.payload->'network'->'failure'->>'kind' = 'unknown'
          )
        GROUP BY 1, 2, 3, 4
        ORDER BY n DESC
        LIMIT 200
      '''),
      parameters: {'since': since, 'pid': projectId},
    );

    stdout.writeln('network_unknown_report days=$days project=${projectId ?? 'ALL'}');
    stdout.writeln('project | errorType | normalized | country | count');
    final byProject = <String, List<(String, String, String, int)>>{};
    for (final r in rows) {
      final pid = r[0] as String;
      final type = (r[1] as String?) ?? '';
      final text = (r[2] as String?) ?? '';
      final country = (r[3] as String?) ?? '';
      final n = r[4] as int;
      final normalized = normalizeMessage('$type $text');
      byProject.putIfAbsent(pid, () => []).add((type, normalized, country, n));
    }
    for (final e in byProject.entries) {
      final top = e.value.take(30);
      for (final row in top) {
        stdout.writeln('${e.key} | ${row.$1} | ${row.$2} | ${row.$3} | ${row.$4}');
      }
    }
    await db.close();
  } catch (e, st) {
    stderr.writeln('network_unknown_report failed: $e');
    stderr.writeln(st);
    exitCode = 1;
  }
}
