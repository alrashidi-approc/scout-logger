import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';

import '../db/scout_db.dart';
import '../util/redaction.dart';

class RoleStore {
  RoleStore(this.db);
  final ScoutDb db;

  Future<List<Map<String, dynamic>>> list(String projectId) async {
    final conn = await db.connect();
    final screens = await conn.execute(
      Sql.named('''
        SELECT canonical_key, display_name, first_seen
        FROM project_screens
        WHERE project_id = @pid AND alias_of IS NULL
        ORDER BY first_seen ASC
      '''),
      parameters: {'pid': projectId},
    );
    final routes = await conn.execute(
      Sql.named('''
        SELECT DISTINCT route FROM rollup_route_hour
        WHERE project_id = @pid
        ORDER BY route
        LIMIT 500
      '''),
      parameters: {'pid': projectId},
    );
    final existing = await conn.execute(
      Sql.named('''
        SELECT kind, key, role, source, confidence, confirmed
        FROM project_roles WHERE project_id = @pid
      '''),
      parameters: {'pid': projectId},
    );
    final byKey = <String, List<dynamic>>{
      for (final r in existing) '${r[0]}:${r[1]}': r,
    };

    String? firstScreen;
    if (screens.isNotEmpty) firstScreen = screens.first[0] as String;

    Future<void> suggest(String kind, String key, {required bool firstAfterLaunch}) async {
      final id = '$kind:$key';
      final row = byKey[id];
      if (row != null && (row[5] == true || row[3] == 'owner')) return;
      final guess = guessRole(key, firstAfterLaunch: firstAfterLaunch);
      if (guess == null) return;
      await conn.execute(
        Sql.named('''
          INSERT INTO project_roles (project_id, kind, key, role, source, confidence, confirmed, updated_at)
          VALUES (@pid, @kind, @key, @role, 'heuristic', @conf, FALSE, now())
          ON CONFLICT (project_id, kind, key) DO UPDATE SET
            role = EXCLUDED.role,
            source = 'heuristic',
            confidence = EXCLUDED.confidence,
            updated_at = now()
          WHERE project_roles.confirmed = FALSE AND project_roles.source <> 'owner'
        '''),
        parameters: {
          'pid': projectId,
          'kind': kind,
          'key': key,
          'role': guess.role,
          'conf': guess.confidence,
        },
      );
      byKey[id] = [kind, key, guess.role, 'heuristic', guess.confidence, false];
    }

    final display = <String, String>{};
    for (final r in screens) {
      final key = r[0] as String;
      display['screen:$key'] = _display(r[1]?.toString() ?? key);
      await suggest('screen', key, firstAfterLaunch: key == firstScreen);
    }
    for (final r in routes) {
      final key = r[0] as String;
      await suggest('endpoint', key, firstAfterLaunch: false);
    }

    final rows = await conn.execute(
      Sql.named('''
        SELECT kind, key, role, source, confidence, confirmed
        FROM project_roles WHERE project_id = @pid
        ORDER BY kind, key
      '''),
      parameters: {'pid': projectId},
    );
    final canonicalScreens = {for (final r in screens) r[0] as String};
    final routeKeys = {for (final r in routes) r[0] as String};
    return [
      for (final r in rows)
        if ((r[0] == 'screen' && canonicalScreens.contains(r[1])) ||
            (r[0] == 'endpoint' && routeKeys.contains(r[1])))
          {
            'kind': r[0],
            'key': r[1],
            if (r[0] == 'screen') 'displayName': display['screen:${r[1]}'] ?? r[1],
            'role': r[2],
            'source': r[3],
            'confidence': (r[4] as num).toDouble(),
            'confirmed': r[5] == true,
          },
    ];
  }

  Future<void> confirm(String projectId, List<Map<String, dynamic>> items) async {
    final conn = await db.connect();
    for (final item in items) {
      final kind = item['kind']?.toString() ?? '';
      final key = item['key']?.toString() ?? '';
      final role = item['role']?.toString() ?? '';
      if (kind != 'screen' && kind != 'endpoint') throw ArgumentError('kind must be screen or endpoint');
      if (!semanticRoles.contains(role)) throw ArgumentError('unknown role');
      if (kind == 'screen') {
        final canonical = normalizeScreenKey(key);
        final found = await conn.execute(
          Sql.named('''
            SELECT canonical_key, alias_of FROM project_screens
            WHERE project_id = @pid AND canonical_key = @key
          '''),
          parameters: {'pid': projectId, 'key': canonical},
        );
        if (found.isEmpty || found.first[1] != null) throw ArgumentError('unknown screen key');
        await _upsertOwner(conn, projectId, 'screen', canonical, role);
      } else {
        final found = await conn.execute(
          Sql.named('''
            SELECT 1 FROM rollup_route_hour
            WHERE project_id = @pid AND route = @key LIMIT 1
          '''),
          parameters: {'pid': projectId, 'key': key},
        );
        if (found.isEmpty) throw ArgumentError('unknown endpoint key');
        await _upsertOwner(conn, projectId, 'endpoint', key, role);
      }
    }
  }

  Future<void> _upsertOwner(Session conn, String projectId, String kind, String key, String role) async {
    await conn.execute(
      Sql.named('''
        INSERT INTO project_roles (project_id, kind, key, role, source, confidence, confirmed, updated_at)
        VALUES (@pid, @kind, @key, @role, 'owner', 1, TRUE, now())
        ON CONFLICT (project_id, kind, key) DO UPDATE SET
          role = EXCLUDED.role,
          source = 'owner',
          confidence = 1,
          confirmed = TRUE,
          updated_at = now()
      '''),
      parameters: {'pid': projectId, 'kind': kind, 'key': key, 'role': role},
    );
  }

  String _display(String raw) {
    final clipped = raw.length > 120 ? raw.substring(0, 120) : raw;
    return redactText(clipped);
  }
}

Future<({Map<String, Set<String>> screens, Map<String, Set<String>> endpoints})> loadConfirmedRoles(
  Session conn,
  String projectId,
) async {
  final screens = <String, Set<String>>{};
  final endpoints = <String, Set<String>>{};
  try {
    final rows = await conn.execute(
      Sql.named('''
        SELECT r.kind, r.key, r.role, s.alias_of, s.alias_confirmed
        FROM project_roles r
        LEFT JOIN project_screens s
          ON s.project_id = r.project_id AND s.canonical_key = r.key
        WHERE r.project_id = @pid AND r.confirmed = TRUE
      '''),
      parameters: {'pid': projectId},
    );
    for (final r in rows) {
      final kind = r[0] as String;
      var key = r[1] as String;
      final role = r[2] as String;
      if (kind == 'screen') {
        if (r[4] == true && r[3] != null) key = r[3] as String;
        screens.putIfAbsent(role, () => {}).add(normalizeScreenKey(key));
      } else if (kind == 'endpoint') {
        endpoints.putIfAbsent(role, () => {}).add(key);
      }
    }
  } catch (_) {}
  return (screens: screens, endpoints: endpoints);
}
