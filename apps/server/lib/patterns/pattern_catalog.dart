import 'dart:convert';
import 'dart:io';

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';

import '../db/scout_db.dart';

List<PatternDef> loadStarterPatterns({Directory? dir}) {
  dir ??= _patternsDir();
  if (dir == null || !dir.existsSync()) return const [];
  final out = <PatternDef>[];
  final files = dir.listSync().whereType<File>().where((f) => f.path.endsWith('.json')).toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  for (final file in files) {
    final name = file.uri.pathSegments.last;
    try {
      final raw = jsonDecode(file.readAsStringSync());
      if (raw is! Map) {
        stderr.writeln('pattern skip $name: not an object');
        continue;
      }
      out.add(parsePattern(Map<String, dynamic>.from(raw)));
    } catch (e) {
      stderr.writeln('pattern skip $name: $e');
    }
  }
  return out;
}

Future<List<PatternDef>> loadEffectivePatterns(ScoutDb db, String projectId) async {
  final out = [...loadStarterPatterns()];
  try {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('''
        SELECT definition, status FROM project_patterns
        WHERE project_id = @pid AND status IN ('shadow', 'eligible')
      '''),
      parameters: {'pid': projectId},
    );
    for (final r in rows) {
      try {
        final raw = r[0];
        if (raw is! Map) continue;
        final parsed = parsePattern(Map<String, dynamic>.from(raw));
        out.removeWhere((p) => p.id == parsed.id);
        out.add(parsed);
      } catch (e) {
        stderr.writeln('pattern skip project $projectId: $e');
      }
    }
    await _loadShared(conn, projectId, out);
  } catch (e) {
    stderr.writeln('project patterns: $e');
  }
  return out;
}

Future<void> _loadShared(Session conn, String projectId, List<PatternDef> out) async {
  try {
    final rows = await conn.execute(
      Sql.named('''
        SELECT sp.id, sp.shape, sp.status, t.status
        FROM shared_patterns sp
        LEFT JOIN shared_pattern_trials t
          ON t.shared_id = sp.id AND t.project_id = @pid
        WHERE sp.status = 'promoted'
           OR (sp.status = 'trial' AND t.project_id = @pid AND t.status = 'trial')
      '''),
      parameters: {'pid': projectId},
    );
    for (final r in rows) {
      try {
        final raw = r[1];
        final map = raw is Map
            ? Map<String, dynamic>.from(raw)
            : raw is String
                ? Map<String, dynamic>.from(jsonDecode(raw) as Map)
                : null;
        if (map == null) continue;
        if (validateSharedShape(map) != null) continue;
        final parsed = parsePattern(map);
        final sharedStatus = r[2] as String;
        if (sharedStatus == 'promoted') {
          out.removeWhere((p) => p.id == parsed.id);
          out.add(parsed);
        } else if (!out.any((p) => p.id == parsed.id)) {
          out.add(parsed);
        }
      } catch (e) {
        stderr.writeln('pattern skip shared ${r[0]}: $e');
      }
    }
  } catch (_) {}
}

Directory? _patternsDir() {
  final env = Platform.environment['PATTERNS_DIR'];
  for (final path in [if (env != null && env.isNotEmpty) env, 'patterns', '/app/patterns']) {
    final dir = Directory(path);
    if (dir.existsSync()) return dir;
  }
  return null;
}
