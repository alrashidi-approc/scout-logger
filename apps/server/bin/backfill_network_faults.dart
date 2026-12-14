import 'dart:convert';
import 'dart:io';

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';
import 'package:scout_server/config/server_config.dart';
import 'package:scout_server/db/scout_db.dart';
import 'package:scout_server/util/event_filters.dart';
import 'package:scout_server/util/event_search_text.dart';

/// One-shot: compute `network.readable.fault` for historical network events
/// that were ingested before fault enrichment existed. Respects per-project
/// status-code overrides. Safe to re-run — only touches rows missing a fault.
Future<void> main(List<String> args) async {
  const batch = 500;
  try {
    final config = ServerConfig.load();
    final db = ScoutDb(config.dbConfig);
    await db.ping();
    final conn = await db.connect();
    final payload = sqlFullPayload(details: config.payloadSplit);
    final detailsConflict = (await conn.execute(
          "SELECT 1 FROM pg_partitioned_table t JOIN pg_class c ON c.oid = t.partrelid WHERE c.relname = 'event_details'",
        ))
            .isNotEmpty
        ? '(event_id, received_at)'
        : '(event_id)';

    final overridesByProject = await _loadOverrides(conn);
    stdout.writeln('Loaded fault overrides for ${overridesByProject.length} project(s).');

    var total = 0;
    while (true) {
      final rows = await conn.execute(
        Sql.named('''
          SELECT id, project_id, $payload FROM events
          WHERE type = 'network'
            AND $payload->'network' IS NOT NULL
            AND ($payload->'network'->'readable'->'fault') IS NULL
          LIMIT @lim
        '''),
        parameters: {'lim': batch},
      );
      if (rows.isEmpty) break;

      for (final r in rows) {
        final id = r[0] as String;
        final pid = r[1] as String;
        final next = Map<String, dynamic>.from(r[2] as Map);
        final network = Map<String, dynamic>.from(next['network'] as Map);
        network['readable'] = networkReadableFrom(network, faultOverrides: overridesByProject[pid]);
        next['network'] = network;
        if (config.payloadSplit) {
          await conn.execute(
            Sql.named('''
              INSERT INTO event_details (event_id, received_at, payload, enrichment)
              VALUES (@id, now(), @p::jsonb, NULL)
              ON CONFLICT $detailsConflict DO UPDATE SET payload = EXCLUDED.payload
            '''),
            parameters: {'id': id, 'p': jsonEncode(next)},
          );
          await conn.execute(
            Sql.named('UPDATE events SET payload = @hot::jsonb, search_text = @t WHERE id = @id'),
            parameters: {'hot': jsonEncode(eventSummary(next)), 't': eventSearchText(next), 'id': id},
          );
        } else {
          await conn.execute(
            Sql.named('UPDATE events SET payload = @p::jsonb, search_text = @t WHERE id = @id'),
            parameters: {'p': jsonEncode(next), 't': eventSearchText(next), 'id': id},
          );
        }
      }
      total += rows.length;
      stdout.writeln('Backfilled $total events...');
    }

    await db.close();
    stdout.writeln('Done — $total network event(s) updated.');
  } catch (e, st) {
    stderr.writeln('Backfill failed: $e');
    stderr.writeln(st);
    exitCode = 1;
  }
}

Future<Map<String, Map<int, NetworkFaultClass>>> _loadOverrides(Session conn) async {
  final rows = await conn.execute('SELECT id, settings FROM projects');
  final out = <String, Map<int, NetworkFaultClass>>{};
  for (final r in rows) {
    final settings = r[1] is Map ? Map<String, dynamic>.from(r[1] as Map) : <String, dynamic>{};
    final sdkJson = settings['sdk'];
    final sdk = ProjectSdkConfig.fromJson(sdkJson is Map ? Map<String, dynamic>.from(sdkJson) : null);
    final overrides = sdk.networkFaultOverrides;
    if (overrides.isNotEmpty) out[r[0] as String] = overrides;
  }
  return out;
}
