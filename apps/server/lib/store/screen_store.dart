import 'dart:convert';

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';

import '../db/scout_db.dart';
import '../util/redaction.dart';

class ScreenStore {
  ScreenStore(this.db);
  final ScoutDb db;

  Future<Map<String, dynamic>> list(String projectId, {String? q}) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('''
        SELECT canonical_key, display_name, sources, first_seen, last_seen, events, sessions, alias_of, alias_confirmed
        FROM project_screens
        WHERE project_id = @pid
          AND (@q::text IS NULL OR canonical_key ILIKE @like OR display_name ILIKE @like)
        ORDER BY sessions DESC, last_seen DESC
        LIMIT 500
      '''),
      parameters: {
        'pid': projectId,
        'q': (q == null || q.trim().isEmpty) ? null : q.trim(),
        'like': (q == null || q.trim().isEmpty) ? null : '%${q.trim()}%',
      },
    );
    final screens = [
      for (final r in rows)
        if (!_unnamed('${r[0]}') && !_unnamed('${r[1] ?? ''}'))
        {
          'canonicalKey': r[0],
          'displayName': _display(r[1]?.toString() ?? ''),
          'sources': r[2] is List ? [for (final s in r[2] as List) s.toString()] : const <String>[],
          'firstSeen': (r[3] as DateTime?)?.toUtc().toIso8601String(),
          'lastSeen': (r[4] as DateTime?)?.toUtc().toIso8601String(),
          'events': r[5],
          'sessions': r[6],
          if (r[7] != null) 'aliasOf': r[7],
          'aliasConfirmed': r[8] == true,
        },
    ];
    final keys = [for (final s in screens) s['canonicalKey'] as String];
    return {
      'screens': screens,
      'suggestions': [
        for (final p in screenMergeSuggestions(keys))
          {'a': p.a, 'b': p.b, 'label': 'Looks like the same screen: ${p.a} ↔ ${p.b}, merge?'},
      ],
    };
  }

  /// Catalog labels for the Session Timeline; empty on schemas without the catalog.
  Future<List<Map<String, dynamic>>> labels(String projectId) async {
    final conn = await db.connect();
    try {
      final rows = await conn.execute(
        Sql.named('''
          SELECT canonical_key, display_name, alias_of, alias_confirmed
          FROM project_screens
          WHERE project_id = @pid
          ORDER BY sessions DESC, last_seen DESC
          LIMIT 500
        '''),
        parameters: {'pid': projectId},
      );
      return [
        for (final r in rows)
          if (!_unnamed('${r[0]}'))
            {
              'canonicalKey': r[0],
              'displayName': _display(r[1]?.toString() ?? ''),
              'aliasOf': r[2],
              'aliasConfirmed': r[3] == true,
            },
      ];
    } on ServerException catch (e) {
      if (e.code == '42P01' || e.code == '42703') return [];
      rethrow;
    }
  }

  Future<void> merge(String projectId, {required String keep, required String alias}) async {
    final keepKey = normalizeScreenKey(keep);
    final aliasKey = normalizeScreenKey(alias);
    if (keepKey.isEmpty || aliasKey.isEmpty || keepKey == aliasKey) {
      throw ArgumentError('keep and alias must be distinct catalog keys');
    }
    final conn = await db.connect();
    final existing = await conn.execute(
      Sql.named('''
        SELECT canonical_key FROM project_screens
        WHERE project_id = @pid AND canonical_key = ANY(@keys)
      '''),
      parameters: {'pid': projectId, 'keys': [keepKey, aliasKey]},
    );
    if (existing.length < 2) throw ArgumentError('both keys must exist in the catalog');
    await conn.execute(
      Sql.named('''
        UPDATE project_screens
        SET alias_of = @keep, alias_confirmed = TRUE
        WHERE project_id = @pid AND canonical_key = @alias
      '''),
      parameters: {'pid': projectId, 'keep': keepKey, 'alias': aliasKey},
    );
  }

  Future<void> unmerge(String projectId, String alias) async {
    final aliasKey = normalizeScreenKey(alias);
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        UPDATE project_screens
        SET alias_of = NULL, alias_confirmed = FALSE
        WHERE project_id = @pid AND canonical_key = @alias
      '''),
      parameters: {'pid': projectId, 'alias': aliasKey},
    );
  }

  Future<List<String>> criticalScreens(String projectId) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('SELECT settings FROM projects WHERE id = @id'),
      parameters: {'id': projectId},
    );
    final settings = rows.firstOrNull?[0] is Map ? Map<String, dynamic>.from(rows.first[0] as Map) : <String, dynamic>{};
    final patterns = settings['patterns'] is Map ? Map<String, dynamic>.from(settings['patterns'] as Map) : <String, dynamic>{};
    final raw = patterns['criticalScreens'];
    if (raw is! List) return const [];
    return [for (final s in raw) if (!_unnamed(s.toString())) normalizeScreenKey(s.toString())];
  }

  Future<List<String>> setCriticalScreens(String projectId, List<String> keys) async {
    final normalized = [for (final k in keys) normalizeScreenKey(k)];
    if (normalized.any((k) => k.isEmpty)) throw ArgumentError('critical screen keys must be catalog entries');
    if (keys.any(_unnamed)) throw ArgumentError('unnamed routes cannot be critical screens');
    final conn = await db.connect();
    if (normalized.isNotEmpty) {
      final found = await conn.execute(
        Sql.named('''
          SELECT canonical_key FROM project_screens
          WHERE project_id = @pid AND canonical_key = ANY(@keys) AND alias_of IS NULL
        '''),
        parameters: {'pid': projectId, 'keys': normalized},
      );
      final have = {for (final r in found) r[0] as String};
      for (final k in normalized) {
        if (!have.contains(k)) throw ArgumentError('unknown screen: $k');
      }
    }
    final rows = await conn.execute(
      Sql.named('SELECT settings FROM projects WHERE id = @id'),
      parameters: {'id': projectId},
    );
    final settings = rows.firstOrNull?[0] is Map ? Map<String, dynamic>.from(rows.first[0] as Map) : <String, dynamic>{};
    final patterns = settings['patterns'] is Map ? Map<String, dynamic>.from(settings['patterns'] as Map) : <String, dynamic>{};
    patterns['criticalScreens'] = normalized;
    settings['patterns'] = patterns;
    await conn.execute(
      Sql.named('UPDATE projects SET settings = @s::jsonb WHERE id = @id'),
      parameters: {'id': projectId, 's': jsonEncode(settings)},
    );
    return normalized;
  }

  bool _unnamed(String raw) => isUnnamedScreenRoute(raw) || isUnnamedScreenRoute(normalizeScreenKey(raw));

  String _display(String raw) {
    final clipped = raw.length > 120 ? raw.substring(0, 120) : raw;
    return redactText(clipped);
  }
}
