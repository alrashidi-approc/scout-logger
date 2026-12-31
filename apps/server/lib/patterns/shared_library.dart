import 'dart:convert';
import 'dart:io';

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';

import '../db/scout_db.dart';
import '../store/role_store.dart';
import '../util/issue_rules.dart';
import 'capabilities.dart';
import 'journey_evaluator.dart';
import 'journey_event.dart';
import 'pattern_catalog.dart';
import 'precision.dart';

Future<int> exportSharedPatterns(ScoutDb db, String outDir) async {
  final dir = Directory(outDir)..createSync(recursive: true);
  final conn = await db.connect();
  final rows = await conn.execute("SELECT id, shape FROM shared_patterns WHERE status = 'promoted'");
  var n = 0;
  for (final r in rows) {
    final id = r[0] as String;
    final raw = r[1];
    final shape = raw is Map
        ? Map<String, dynamic>.from(raw)
        : Map<String, dynamic>.from(jsonDecode(raw as String) as Map);
    if (validateSharedShape(shape) != null) continue;
    File('${dir.path}/$id.json').writeAsStringSync(const JsonEncoder.withIndent('  ').convert(shape));
    n++;
  }
  return n;
}

class SharedLibraryJob {
  SharedLibraryJob(this.db);
  final ScoutDb db;

  Future<void> runAll() async {
    final schema = await db.ensureSchema();
    if (!schema.patternsReady || !schema.rolesReady) return;
    final conn = await db.connect();
    final projects = [
      for (final r in await conn.execute('SELECT id FROM projects')) r[0] as String,
    ];
    for (final pid in projects) {
      try {
        await _generalizeProject(conn, pid);
      } catch (e) {
        stderr.writeln('shared library generalize $pid: $e');
      }
    }
    final shared = await conn.execute(
      "SELECT id, version, shape, status FROM shared_patterns WHERE status IN ('trial', 'promoted')",
    );
    for (final row in shared) {
      try {
        await _openTrials(conn, row, projects);
      } catch (e) {
        stderr.writeln('shared library trials ${row[0]}: $e');
      }
    }
    for (final row in shared) {
      try {
        await _scoreAndPromote(conn, row[0] as String, (row[1] as num).toInt());
      } catch (e) {
        stderr.writeln('shared library score ${row[0]}: $e');
      }
    }
  }

  Future<void> _scoreAndPromote(Session conn, String sharedId, int version) async {
    final trials = await conn.execute(
      Sql.named('SELECT project_id, eligible_at FROM shared_pattern_trials WHERE shared_id = @sid'),
      parameters: {'sid': sharedId},
    );
    final precisions = <double>[];
    var eligibleProjects = 0;
    for (final t in trials) {
      final pid = t[0] as String;
      final fb = await conn.execute(
        Sql.named('''
          SELECT
            count(*) FILTER (WHERE label = 'real')::int,
            count(*) FILTER (WHERE label = 'false_alarm')::int,
            count(*) FILTER (WHERE label = 'not_actionable')::int
          FROM (
            SELECT DISTINCT ON (problem_id) label
            FROM problem_feedback
            WHERE project_id = @pid AND pattern_id = @pat AND pattern_ver = @ver
            ORDER BY problem_id, created_at DESC
          ) latest
        '''),
        parameters: {'pid': pid, 'pat': sharedId, 'ver': version},
      );
      final useful = fb.first[0] as int;
      final notUseful = fb.first[1] as int;
      final notActionable = fb.first[2] as int;
      final labeled = useful + notUseful + notActionable;
      final precision = patternPrecision(useful: useful, notUseful: notUseful, notActionable: notActionable);
      final days = await daysOnVersion(conn, pid, sharedId, version);
      final eligible = patternEligible(precision: precision, labeled: labeled, daysOnVersion: days);
      await conn.execute(
        Sql.named('''
          UPDATE shared_pattern_trials
          SET precision = @p, labeled = @l,
              eligible_at = CASE
                WHEN @elig AND eligible_at IS NULL THEN now()
                ELSE eligible_at
              END
          WHERE shared_id = @sid AND project_id = @pid
        '''),
        parameters: {'p': labeled == 0 ? null : precision, 'l': labeled, 'elig': eligible, 'sid': sharedId, 'pid': pid},
      );
      if (eligible || t[1] != null) eligibleProjects++;
      if (labeled >= 10) precisions.add(precision);
    }
    final current = await conn.execute(
      Sql.named('SELECT status FROM shared_patterns WHERE id = @id'),
      parameters: {'id': sharedId},
    );
    if (current.isEmpty) return;
    final status = current.first[0] as String;
    if (status == 'demoted') return;
    if (sharedDemote(projectPrecisions: precisions)) {
      await conn.execute(
        Sql.named("UPDATE shared_patterns SET status = 'demoted' WHERE id = @id"),
        parameters: {'id': sharedId},
      );
      return;
    }
    if (sharedPromote(eligibleProjects: eligibleProjects) && status != 'promoted') {
      await conn.execute(
        Sql.named("UPDATE shared_patterns SET status = 'promoted' WHERE id = @id"),
        parameters: {'id': sharedId},
      );
    }
  }

  Future<void> _generalizeProject(Session conn, String projectId) async {
    final patterns = await loadEffectivePatterns(db, projectId);
    final confirmed = await _confirmedRoleMap(conn, projectId);
    for (final pattern in patterns) {
      if (pattern.status != 'eligible' && pattern.status != 'shadow') continue;
      final eligible = await _eligible(conn, projectId, pattern.id, pattern.version);
      if (!eligible) continue;
      final shape = generalizePattern(definition: pattern.raw, confirmedRoles: confirmed);
      if (shape == null) continue;
      final id = shape['id'] as String;
      final existing = await conn.execute(
        Sql.named('SELECT status, origin_project_count FROM shared_patterns WHERE id = @id'),
        parameters: {'id': id},
      );
      if (existing.isEmpty) {
        await conn.execute(
          Sql.named('''
            INSERT INTO shared_patterns (id, version, shape, origin_project_count, status)
            VALUES (@id, @ver, @shape::jsonb, 1, 'trial')
          '''),
          parameters: {'id': id, 'ver': shape['version'] ?? 1, 'shape': jsonEncode(shape)},
        );
      } else {
        final status = existing.first[0] as String;
        final count = (existing.first[1] as int) + 1;
        await conn.execute(
          Sql.named('''
            UPDATE shared_patterns
            SET origin_project_count = @n,
                shape = CASE WHEN status = 'promoted' THEN shape ELSE @shape::jsonb END
            WHERE id = @id
          '''),
          parameters: {'id': id, 'n': count, 'shape': jsonEncode(shape)},
        );
        if (status == 'demoted') continue;
      }
    }
  }

  Future<void> _openTrials(Session conn, ResultRow row, List<String> projects) async {
    final sharedId = row[0] as String;
    final raw = row[2];
    final shape = raw is Map
        ? Map<String, dynamic>.from(raw)
        : Map<String, dynamic>.from(jsonDecode(raw as String) as Map);
    if (validateSharedShape(shape) != null) return;
    PatternDef pattern;
    try {
      pattern = parsePattern(shape);
    } catch (_) {
      return;
    }
    final needed = _neededRoles(shape);
    for (final pid in projects) {
      final roles = await loadConfirmedRoles(conn, pid);
      if (!_hasRoles(needed, roles)) continue;
      final caps = await _caps(conn, pid);
      if (!patternRunnable(pattern, caps)) continue;
      await conn.execute(
        Sql.named('''
          INSERT INTO shared_pattern_trials (shared_id, project_id, status)
          VALUES (@sid, @pid, 'trial')
          ON CONFLICT (shared_id, project_id) DO NOTHING
        '''),
        parameters: {'sid': sharedId, 'pid': pid},
      );
      await _backtest(pid, pattern);
    }
  }

  Future<void> _backtest(String projectId, PatternDef pattern) async {
    try {
      await db.timed('5s', (session) async {
        final ctx = await _context(session, projectId);
        final sessions = await session.execute(
          Sql.named('''
            SELECT session_id
            FROM events
            WHERE project_id = @pid
              AND session_id IS NOT NULL
              AND received_at >= now() - interval '14 days'
            GROUP BY session_id
            ORDER BY MAX(received_at) DESC
            LIMIT 500
          '''),
          parameters: {'pid': projectId},
        );
        var hits = 0;
        for (final s in sessions) {
          final sid = s[0] as String;
          final ev = await session.execute(
            Sql.named('''
              SELECT id, type, occurred_at, received_at, payload, issue_id, release, platform, country
              FROM events
              WHERE project_id = @pid AND session_id = @sid
              ORDER BY occurred_at ASC
            '''),
            parameters: {'pid': projectId, 'sid': sid},
          );
          final events = [
            for (final r in ev)
              {
                'id': r[0],
                'type': r[1],
                'occurredAt': (r[2] as DateTime?)?.toUtc().toIso8601String(),
                'receivedAt': (r[3] as DateTime?)?.toUtc().toIso8601String(),
                'payload': r[4] is Map ? Map<String, dynamic>.from(r[4] as Map) : <String, dynamic>{},
                'issueId': r[5],
                'release': r[6],
                'platform': r[7],
                'country': r[8],
              },
          ];
          final journey = buildJourney(events: events, ctx: ctx);
          hits += evaluateJourneys(patterns: [pattern], events: journey, ctx: ctx).length;
        }
        await session.execute(
          Sql.named('''
            UPDATE shared_pattern_trials
            SET stats = @stats::jsonb
            WHERE shared_id = @sid AND project_id = @pid
          '''),
          parameters: {
            'sid': pattern.id,
            'pid': projectId,
            'stats': jsonEncode({'hits': hits, 'sessions': sessions.length}),
          },
        );
      });
    } on PeriodTimeoutException {
      stderr.writeln('shared library backtest timeout $projectId ${pattern.id}');
    }
  }

  Future<bool> _eligible(Session conn, String projectId, String patternId, int version) async {
    final fb = await conn.execute(
      Sql.named('''
        SELECT
          count(*) FILTER (WHERE label = 'real')::int AS useful,
          count(*) FILTER (WHERE label = 'false_alarm')::int AS not_useful,
          count(*) FILTER (WHERE label = 'not_actionable')::int AS not_actionable
        FROM (
          SELECT DISTINCT ON (problem_id) label
          FROM problem_feedback
          WHERE project_id = @pid AND pattern_id = @pat AND pattern_ver = @ver
          ORDER BY problem_id, created_at DESC
        ) latest
      '''),
      parameters: {'pid': projectId, 'pat': patternId, 'ver': version},
    );
    final useful = fb.first[0] as int;
    final notUseful = fb.first[1] as int;
    final notActionable = fb.first[2] as int;
    final labeled = useful + notUseful + notActionable;
    final precision = patternPrecision(useful: useful, notUseful: notUseful, notActionable: notActionable);
    final days = await daysOnVersion(conn, projectId, patternId, version);
    return patternEligible(precision: precision, labeled: labeled, daysOnVersion: days);
  }

  Future<Map<String, String>> _confirmedRoleMap(Session conn, String projectId) async {
    final rows = await conn.execute(
      Sql.named('''
        SELECT kind, key, role FROM project_roles
        WHERE project_id = @pid AND confirmed = TRUE
      '''),
      parameters: {'pid': projectId},
    );
    return {for (final r in rows) '${r[0]}:${r[1]}': r[2] as String};
  }

  Future<Map<String, bool>> _caps(Session conn, String projectId) async {
    try {
      final rows = await conn.execute(
        Sql.named('SELECT caps FROM project_capabilities WHERE project_id = @pid'),
        parameters: {'pid': projectId},
      );
      if (rows.isEmpty || rows.first[0] is! Map) return const {};
      return {
        for (final e in (rows.first[0] as Map).entries) e.key.toString(): e.value == true,
      };
    } catch (_) {
      return const {};
    }
  }

  Future<JourneyContext> _context(Session conn, String projectId) async {
    final rows = await conn.execute(
      Sql.named('SELECT settings FROM projects WHERE id = @id'),
      parameters: {'id': projectId},
    );
    final settings = rows.firstOrNull?[0] is Map ? Map<String, dynamic>.from(rows.first[0] as Map) : <String, dynamic>{};
    final sdk = ProjectSdkConfig.fromJson(settings['sdk'] is Map ? Map<String, dynamic>.from(settings['sdk'] as Map) : null);
    final patterns = settings['patterns'] is Map ? Map<String, dynamic>.from(settings['patterns'] as Map) : <String, dynamic>{};
    final ignored = await conn.execute(
      Sql.named("SELECT id FROM issues WHERE project_id = @pid AND status = 'ignored'"),
      parameters: {'pid': projectId},
    );
    final roles = await loadConfirmedRoles(conn, projectId);
    final ignores = journeyIgnoresFromSettings(settings);
    return JourneyContext(
      expected: sdk.expectedNetworkRules,
      faultOverrides: sdk.networkFaultOverrides,
      issueRules: IssueRules.fromSettings(settings),
      ignoredIssueIds: {for (final r in ignored) r[0] as String},
      criticalScreens: [
        for (final s in (patterns['criticalScreens'] is List ? patterns['criticalScreens'] as List : const []))
          normalizeScreenKey(s.toString()),
      ],
      slowThresholdMs: 3000,
      roleScreens: roles.screens,
      roleEndpoints: roles.endpoints,
      ignoredEndpoints: ignores.endpoints,
      ignoredStatusCodes: ignores.statusCodes,
    );
  }
}

Future<int> daysOnVersion(Session conn, String projectId, String patternId, int version) async {
  final rows = await conn.execute(
    Sql.named('''
      SELECT MIN(first_detected_at)
      FROM detected_problems
      WHERE project_id = @pid AND pattern_id = @pat AND pattern_ver = @ver
    '''),
    parameters: {'pid': projectId, 'pat': patternId, 'ver': version},
  );
  final min = rows.firstOrNull?[0];
  if (min is! DateTime) return 0;
  return DateTime.now().toUtc().difference(min.toUtc()).inDays;
}

Set<String> _neededRoles(dynamic node) {
  final out = <String>{};
  void walk(dynamic n) {
    final role = roleToken(n);
    if (role != null) out.add(role);
    if (n is Map) {
      for (final v in n.values) {
        walk(v);
      }
    } else if (n is List) {
      for (final v in n) {
        walk(v);
      }
    }
  }

  walk(node);
  return out;
}

bool _hasRoles(
  Set<String> needed,
  ({Map<String, Set<String>> screens, Map<String, Set<String>> endpoints}) roles,
) {
  for (final role in needed) {
    final hasScreen = roles.screens[role]?.isNotEmpty == true;
    final hasEndpoint = roles.endpoints[role]?.isNotEmpty == true;
    if (!hasScreen && !hasEndpoint) return false;
  }
  return true;
}
