import 'dart:io';

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';

import '../db/scout_db.dart';
import '../store/role_store.dart';
import '../util/issue_rules.dart';
import 'capabilities.dart';
import 'hit_store.dart';
import 'journey_evaluator.dart';
import 'journey_event.dart';
import 'pattern_catalog.dart';

class JourneyRunner {
  JourneyRunner(this.db, {HitStore? hits, List<PatternDef>? patterns})
      : hits = hits ?? HitStore(db),
        patterns = patterns ?? loadStarterPatterns(),
        _patternsOverridden = patterns != null;

  final ScoutDb db;
  final HitStore hits;
  final List<PatternDef> patterns;
  final bool _patternsOverridden;

  Future<void> runBatch({
    required String projectId,
    required Map<String, List<Map<String, dynamic>>> eventsById,
    required Map<String, String?> endedById,
    required int slowThresholdMs,
  }) async {
    if (!(await db.ensureSchema()).patternsReady) return;
    try {
      await db.timed('5s', (session) async {
        final ctx = await _context(session, projectId, slowThresholdMs);
        final caps = await _caps(session, projectId);
        final loaded = _patternsOverridden ? patterns : await loadEffectivePatterns(db, projectId);
        final active = [
          for (final p in loaded)
            if (p.status != 'disabled' && p.status != 'candidate' && patternRunnable(p, caps)) p,
        ];
        final screens = <String, ({String display, int events})>{};
        for (final entry in eventsById.entries) {
          final journey = buildJourney(events: entry.value, ctx: ctx, endedAt: endedById[entry.key]);
          final hitsForSession = evaluateJourneys(patterns: active, events: journey, ctx: ctx);
          DateTime? received;
          for (final e in entry.value) {
            final t = DateTime.tryParse('${e['receivedAt'] ?? e['occurredAt'] ?? ''}')?.toUtc();
            if (t != null && (received == null || t.isAfter(received))) received = t;
          }
          await hits.upsertHits(
            projectId: projectId,
            sessionId: entry.key,
            hits: hitsForSession,
            patternIds: [for (final p in active) p.id],
            receivedAt: received,
            session: session,
          );
          _collectScreens(entry.value, screens);
        }
        await _upsertScreens(session, projectId, screens);
        await _upsertRouteTrails(session, projectId, eventsById.keys.toList());
      });
    } catch (e, st) {
      stderr.writeln('journey runner: $e\n$st');
    }
  }

  Future<JourneyContext> _context(Session conn, String projectId, int slowThresholdMs) async {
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
    var flows = const <LearnedFlow>[];
    try {
      final flowRows = await conn.execute(
        Sql.named('SELECT flow_id, path, completion_screens, support FROM project_flows WHERE project_id = @pid'),
        parameters: {'pid': projectId},
      );
      flows = [
        for (final r in flowRows)
          LearnedFlow(
            flowId: r[0] as String,
            path: [for (final s in (r[1] as List? ?? const [])) s.toString()],
            completionScreens: [for (final s in (r[2] as List? ?? const [])) s.toString()],
            support: (r[3] as num?)?.toDouble() ?? 0,
          ),
      ];
    } catch (_) {}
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
      slowThresholdMs: slowThresholdMs,
      flows: flows,
      roleScreens: roles.screens,
      roleEndpoints: roles.endpoints,
      ignoredEndpoints: ignores.endpoints,
      ignoredStatusCodes: ignores.statusCodes,
    );
  }

  Future<Map<String, bool>> _caps(Session conn, String projectId) async {
    try {
      final rows = await conn.execute(
        Sql.named('SELECT caps FROM project_capabilities WHERE project_id = @pid'),
        parameters: {'pid': projectId},
      );
      if (rows.isEmpty) return const {};
      final raw = rows.first[0];
      if (raw is! Map) return const {};
      return {for (final e in raw.entries) e.key.toString(): e.value == true};
    } catch (_) {
      return const {};
    }
  }

  void _collectScreens(List<Map<String, dynamic>> events, Map<String, ({String display, int events})> screens) {
    void add(String? raw) {
      if (raw == null || isUnnamedScreenRoute(raw)) return;
      final key = normalizeScreenKey(raw);
      if (isUnnamedScreenRoute(key)) return;
      final prev = screens[key];
      screens[key] = (display: raw.trim(), events: (prev?.events ?? 0) + 1);
    }

    for (final e in events) {
      final p = e['payload'] is Map ? Map<String, dynamic>.from(e['payload'] as Map) : <String, dynamic>{};
      final screen = p['screen'];
      if (screen is Map) add(screen['currentRoute']?.toString());
      final trail = p['screenTrail'];
      if (trail is List) {
        for (final step in trail) {
          if (step is Map) add(step['route']?.toString());
        }
      }
    }
  }

  Future<void> _upsertScreens(Session conn, String projectId, Map<String, ({String display, int events})> screens) async {
    if (screens.isEmpty) return;
    for (final e in screens.entries) {
      final display = e.value.display.length > 120 ? e.value.display.substring(0, 120) : e.value.display;
      await conn.execute(
        Sql.named('''
          INSERT INTO project_screens (project_id, canonical_key, display_name, sources, events, sessions)
          VALUES (@pid, @key, @name, ARRAY['ingest'], @n, 1)
          ON CONFLICT (project_id, canonical_key) DO UPDATE SET
            last_seen = now(),
            events = project_screens.events + EXCLUDED.events,
            sessions = project_screens.sessions + 1
        '''),
        parameters: {'pid': projectId, 'key': e.key, 'name': display, 'n': e.value.events},
      );
    }
  }

  Future<void> _upsertRouteTrails(Session conn, String projectId, List<String> ids) async {
    if (ids.isEmpty) return;
    final rows = await conn.execute(
      Sql.named('SELECT route_trail FROM app_sessions WHERE project_id = @pid AND id = ANY(@ids)'),
      parameters: {'pid': projectId, 'ids': ids},
    );
    final screens = <String, ({String display, int events})>{};
    for (final r in rows) {
      final trail = r[0];
      if (trail is! List) continue;
      for (final raw in trail) {
        final key = normalizeScreenKey(raw.toString());
        if (isUnnamedScreenRoute(raw.toString()) || isUnnamedScreenRoute(key)) continue;
        screens[key] = (display: raw.toString(), events: (screens[key]?.events ?? 0) + 1);
      }
    }
    await _upsertScreens(conn, projectId, screens);
  }
}
