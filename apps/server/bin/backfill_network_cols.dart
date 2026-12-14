import 'dart:convert';
import 'dart:io';

import 'package:postgres/postgres.dart';
import 'package:scout_server/config/server_config.dart';
import 'package:scout_server/db/scout_db.dart';
import 'package:scout_server/util/event_filters.dart';

/// Fill promoted network columns for retained rows. `--dry-run` prints counts only.
Future<void> main(List<String> args) async {
  const batch = 5000;
  final dry = args.contains('--dry-run');
  try {
    final config = ServerConfig.load();
    final db = ScoutDb(config.dbConfig);
    await db.ping();
    if (!(await db.ensureSchema()).networkColsReady) {
      stderr.writeln('events.status_code/content_type/route missing — apply migration 045 first');
      exitCode = 1;
      return;
    }
    final conn = await db.connect();
    final pending = (await conn.execute('''
      SELECT count(*)::int FROM events
      WHERE type = 'network' AND status_code IS NULL AND content_type IS NULL AND route IS NULL
    ''')).first[0] as int;
    stdout.writeln('$pending network event(s) missing promoted columns');
    if (dry) return;

    var total = 0;
    while (true) {
      final rows = await conn.execute(
        Sql.named('''
          SELECT id, payload FROM events
          WHERE type = 'network' AND status_code IS NULL AND content_type IS NULL AND route IS NULL
          LIMIT @lim
        '''),
        parameters: {'lim': batch},
      );
      if (rows.isEmpty) break;
      for (final r in rows) {
        final raw = r[1];
        final payload = raw is Map
            ? Map<String, dynamic>.from(raw)
            : raw is String
                ? Map<String, dynamic>.from(jsonDecode(raw) as Map)
                : <String, dynamic>{};
        await conn.execute(
          Sql.named('''
            UPDATE events SET status_code = @scode, content_type = @ctype, route = @route
            WHERE id = @id
          '''),
          parameters: {
            'id': r[0],
            'scode': networkStatusCode(payload),
            'ctype': networkContentType(payload),
            'route': networkHitRoute(payload),
          },
        );
      }
      total += rows.length;
      stdout.writeln('Backfilled $total / $pending');
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    await db.close();
    stdout.writeln('Done — $total network event(s) updated.');
  } catch (e, st) {
    stderr.writeln('Backfill failed: $e');
    stderr.writeln(st);
    exitCode = 1;
  }
}
