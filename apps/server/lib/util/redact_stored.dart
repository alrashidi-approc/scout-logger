import 'dart:convert';
import 'dart:io';

import 'package:postgres/postgres.dart';

import '../db/scout_db.dart';
import 'redaction.dart';

/// Column targets discovered / known for secret purge.
class RedactColumnTarget {
  const RedactColumnTarget({
    required this.table,
    required this.column,
    required this.idColumn,
    required this.kind, // jsonb | text
    this.projectColumn = 'project_id',
  });

  final String table;
  final String column;
  final String idColumn;
  final String kind;
  final String projectColumn;
}

const kKnownRedactTargets = <RedactColumnTarget>[
  RedactColumnTarget(table: 'event_details', column: 'payload', idColumn: 'event_id', kind: 'jsonb'),
  RedactColumnTarget(table: 'event_details', column: 'enrichment', idColumn: 'event_id', kind: 'jsonb'),
  RedactColumnTarget(table: 'events', column: 'search_text', idColumn: 'id', kind: 'text'),
  RedactColumnTarget(table: 'events', column: 'route', idColumn: 'id', kind: 'text'),
  RedactColumnTarget(table: 'events', column: 'payload', idColumn: 'id', kind: 'jsonb'),
  RedactColumnTarget(table: 'events', column: 'message', idColumn: 'id', kind: 'text'),
  RedactColumnTarget(table: 'issues', column: 'title', idColumn: 'id', kind: 'text'),
  RedactColumnTarget(table: 'issues', column: 'culprit', idColumn: 'id', kind: 'text'),
  RedactColumnTarget(table: 'issues', column: 'summary', idColumn: 'id', kind: 'text'),
  RedactColumnTarget(table: 'issues', column: 'likely_cause', idColumn: 'id', kind: 'text'),
  RedactColumnTarget(table: 'issues', column: 'suspects', idColumn: 'id', kind: 'jsonb'),
  RedactColumnTarget(table: 'issue_notes', column: 'body', idColumn: 'id', kind: 'text'),
  RedactColumnTarget(table: 'user_stats', column: 'last_route', idColumn: 'id', kind: 'text'),
  RedactColumnTarget(table: 'detected_problems', column: 'evidence', idColumn: 'id', kind: 'jsonb'),
  RedactColumnTarget(table: 'dashboard_logs', column: 'message', idColumn: 'id', kind: 'text'),
];

/// Discover text/jsonb columns that exist for [projectId]'s schema.
Future<List<RedactColumnTarget>> discoverRedactTargets(Session conn) async {
  final rows = await conn.execute('''
    SELECT table_name, column_name, data_type
    FROM information_schema.columns
    WHERE table_schema = 'public'
      AND data_type IN ('text', 'jsonb', 'character varying')
    ORDER BY table_name, column_name
  ''');
  final existing = {
    for (final r in rows) '${r[0]}.${r[1]}': r[2] as String,
  };
  final out = <RedactColumnTarget>[];
  for (final t in kKnownRedactTargets) {
    final key = '${t.table}.${t.column}';
    if (!existing.containsKey(key)) continue;
    // Need an id column too.
    if (!existing.containsKey('${t.table}.${t.idColumn}') && t.idColumn != 'event_id') {
      // event_details uses event_id; check separately
    }
    final idKey = '${t.table}.${t.idColumn}';
    if (!existing.containsKey(idKey) && t.table != 'event_details') continue;
    if (t.table == 'event_details' && !existing.containsKey('event_details.event_id')) continue;
    out.add(t);
  }
  return out;
}

class RedactColumnStats {
  RedactColumnStats(this.target);
  final RedactColumnTarget target;
  int scanned = 0;
  int wouldChange = 0;
  int changed = 0;
  int skippedRedacted = 0;
  final Set<String> keysFound = {};
}

/// Apply redaction to a stored cell. Returns null if unchanged / skip.
({dynamic value, Set<String> keys, int count})? redactStoredValue(
  dynamic raw, {
  required String kind,
  Set<String> extraKeys = const {},
}) {
  if (raw == null) return null;

  if (kind == 'jsonb' || raw is Map) {
    Map<String, dynamic> map;
    if (raw is Map) {
      map = Map<String, dynamic>.from(raw);
    } else if (raw is String) {
      try {
        final d = jsonDecode(raw);
        if (d is! Map) return null;
        map = Map<String, dynamic>.from(d);
      } catch (_) {
        return null;
      }
    } else {
      return null;
    }
    final v = map['redaction'];
    if (v is Map && (v['v'] is int ? v['v'] as int : int.tryParse('${v['v']}') ?? 0) >= 1) {
      return null; // already redacted
    }
    final counter = RedactCounter();
    final result = redactPayload(map, extraKeys: extraKeys);
    // Also walk non-payload-shaped maps (issue suspects, enrichment).
    if (result.count == 0 && map.isNotEmpty) {
      final walked = redactJsonBody(map, extraKeys: extraKeys, counter: counter);
      if (counter.count == 0) return null;
      if (walked is Map<String, dynamic>) {
        walked['redaction'] = {'v': 1, 'n': counter.count};
        return (value: walked, keys: {...counter.keys}, count: counter.count);
      }
    }
    if (result.count == 0) return null;
    return (value: result.payload, keys: {...result.keys}, count: result.count);
  }

  // text
  final text = raw.toString();
  if (text.isEmpty) return null;
  final counter = RedactCounter();
  final next = redactText(text, extraKeys: extraKeys, counter: counter);
  if (next == text && !text.contains('?')) {
    // Still try URL path redaction
    final urlNext = redactUrl(text, extraKeys: extraKeys, counter: counter);
    if (urlNext == text) return null;
    return (value: urlNext, keys: {...counter.keys}, count: counter.count);
  }
  if (next == text) return null;
  return (value: next, keys: {...counter.keys}, count: counter.count);
}

Future<Map<String, RedactColumnStats>> runRedactStored(
  ScoutDb db, {
  required String projectId,
  required bool apply,
  int batchSize = 2000,
  int sleepMs = 50,
  Set<String> extraKeys = const {},
  void Function(String line)? log,
}) async {
  final say = log ?? stdout.writeln;
  final conn = await db.connect();
  await conn.execute("SET statement_timeout = '30s'");
  final targets = await discoverRedactTargets(conn);
  say('Discovered ${targets.length} column target(s) for project $projectId');
  for (final t in targets) {
    say('  - ${t.table}.${t.column} (${t.kind})');
  }

  final stats = <String, RedactColumnStats>{
    for (final t in targets) '${t.table}.${t.column}': RedactColumnStats(t),
  };

  for (final t in targets) {
    final st = stats['${t.table}.${t.column}']!;
    final hasProject = await _tableHasColumn(conn, t.table, t.projectColumn);
    if (!hasProject && t.table != 'event_details') {
      say('  skip ${t.table}.${t.column} (no ${t.projectColumn})');
      continue;
    }
    String? afterId;
    while (true) {
      final Result rows;
      if (t.table == 'event_details') {
        rows = await conn.execute(
          Sql.named('''
            SELECT d.event_id, d.${t.column}
            FROM event_details d
            INNER JOIN events e ON e.id = d.event_id
            WHERE e.project_id = @pid
              AND d.${t.column} IS NOT NULL
              AND (${afterId == null ? 'TRUE' : 'd.event_id > @after'})
            ORDER BY d.event_id
            LIMIT @lim
          '''),
          parameters: {
            'pid': projectId,
            'lim': batchSize,
            if (afterId != null) 'after': afterId,
          },
        );
      } else {
        rows = await conn.execute(
          Sql.named('''
            SELECT ${t.idColumn}, ${t.column}
            FROM ${t.table}
            WHERE ${t.projectColumn} = @pid
              AND ${t.column} IS NOT NULL
              AND (${afterId == null ? 'TRUE' : '${t.idColumn} > @after'})
            ORDER BY ${t.idColumn}
            LIMIT @lim
          '''),
          parameters: {
            'pid': projectId,
            'lim': batchSize,
            if (afterId != null) 'after': afterId,
          },
        );
      }
      if (rows.isEmpty) break;

      Future<void> handleBatch(Session session) async {
        for (final r in rows) {
          final id = r[0].toString();
          afterId = id;
          st.scanned++;
          final raw = r[1];
          if (raw is Map) {
            final v = raw['redaction'];
            if (v is Map && (int.tryParse('${v['v']}') ?? 0) >= 1) {
              st.skippedRedacted++;
              continue;
            }
          }
          final redacted = redactStoredValue(raw, kind: t.kind, extraKeys: extraKeys);
          if (redacted == null) continue;
          st.keysFound.addAll(redacted.keys);
          st.wouldChange++;
          if (!apply) continue;
          await session.execute(
            Sql.named('''
              UPDATE ${t.table}
              SET ${t.column} = @val${t.kind == 'jsonb' ? '::jsonb' : ''}
              WHERE ${t.idColumn} = @id
            '''),
            parameters: {
              'id': id,
              'val': redacted.value is Map || redacted.value is List
                  ? jsonEncode(redacted.value)
                  : redacted.value,
            },
          );
          st.changed++;
        }
      }

      if (apply) {
        await db.pool.runTx(handleBatch);
      } else {
        await handleBatch(conn);
      }

      if (rows.length < batchSize) break;
      if (sleepMs > 0) await Future<void>.delayed(Duration(milliseconds: sleepMs));
    }
  }

  if (apply) {
    final changedTables = {
      for (final s in stats.values)
        if (s.changed > 0) s.target.table,
    };
    for (final table in changedTables) {
      say('VACUUM (ANALYZE) $table …');
      await conn.execute('VACUUM (ANALYZE) $table');
    }
  }

  say('');
  say('table.column | scanned | would_change | changed | skipped | keys');
  for (final s in stats.values) {
    say(
      '${s.target.table}.${s.target.column} | ${s.scanned} | ${s.wouldChange} | ${s.changed} | ${s.skippedRedacted} | ${s.keysFound.isEmpty ? '-' : (s.keysFound.toList()..sort()).join(',')}',
    );
  }
  say('');
  say(
    'WARNING: daily pg_dump / pre-deploy backups and WAL still hold pre-redaction values. '
    'Rotate or delete old dumps, and rotate any leaked credentials (e.g. EPA securityPassword) on the upstream backend. '
    'User/security ids in stored text are also PII.',
  );
  return stats;
}

Future<bool> _tableHasColumn(Session conn, String table, String column) async {
  final rows = await conn.execute(
    Sql.named('''
      SELECT 1 FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = @t AND column_name = @c
      LIMIT 1
    '''),
    parameters: {'t': table, 'c': column},
  );
  return rows.isNotEmpty;
}

/// Parse CLI flags for redact_stored.
({
  String? projectId,
  bool apply,
  String? confirmBackup,
  int sleepMs,
}) parseRedactStoredArgs(List<String> args) {
  String? projectId;
  String? confirmBackup;
  var sleepMs = 50;
  final apply = args.contains('--apply');
  for (var i = 0; i < args.length; i++) {
    final a = args[i];
    if (a == '--project' && i + 1 < args.length) {
      projectId = args[++i];
    } else if (a.startsWith('--project=')) {
      projectId = a.substring('--project='.length);
    } else if (a.startsWith('--confirm-backup=')) {
      confirmBackup = a.substring('--confirm-backup='.length);
    } else if (a == '--confirm-backup' && i + 1 < args.length) {
      confirmBackup = args[++i];
    } else if (a.startsWith('--sleep-ms=')) {
      sleepMs = int.tryParse(a.substring('--sleep-ms='.length)) ?? 50;
    }
  }
  return (projectId: projectId, apply: apply, confirmBackup: confirmBackup, sleepMs: sleepMs);
}

bool backupLooksToday(String path) {
  final f = File(path);
  if (!f.existsSync()) return false;
  final m = f.lastModifiedSync().toLocal();
  final now = DateTime.now();
  return m.year == now.year && m.month == now.month && m.day == now.day;
}
