import 'dart:convert';

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';

import '../db/scout_db.dart';
import '../detectors/detector.dart';
import '../util/ids.dart';
import 'journey_event.dart';

class EpisodeStore {
  EpisodeStore(this.db);
  final ScoutDb db;

  Future<void> apply({
    required String projectId,
    required PatternDef pattern,
    required Detection detection,
    required DateTime now,
  }) async {
    final conn = await db.connect();
    final dedupe = detection.fingerprint;
    final open = await conn.execute(
      Sql.named('''
        SELECT id FROM detected_problems
        WHERE project_id = @pid AND pattern_id = @pat AND dedupe_key = @dk
          AND status = 'open' AND resolved_at IS NULL
        LIMIT 1
      '''),
      parameters: {'pid': projectId, 'pat': pattern.id, 'dk': dedupe},
    );
    if (open.isNotEmpty) {
      await conn.execute(
        Sql.named('''
          UPDATE detected_problems SET
            title = @title,
            severity = @sev,
            window_start = @ws,
            window_end = @we,
            payload = @payload::jsonb,
            runs = runs + 1,
            clear_runs = 0,
            last_detected_at = @now,
            learning = @learn,
            updated_at = now()
          WHERE id = @id
        '''),
        parameters: {
          'id': open.first[0],
          'title': detection.title,
          'sev': detection.severity,
          'ws': detection.windowStart,
          'we': detection.windowEnd,
          'payload': jsonEncode(detection.payload),
          'now': now,
          'learn': detection.payload['learning'] == true,
        },
      );
      return;
    }

    final cooldown = _cooldown(pattern);
    final recent = await conn.execute(
      Sql.named('''
        SELECT id, resolved_at FROM detected_problems
        WHERE project_id = @pid AND pattern_id = @pat AND dedupe_key = @dk
        ORDER BY COALESCE(resolved_at, last_detected_at, detected_at) DESC
        LIMIT 1
      '''),
      parameters: {'pid': projectId, 'pat': pattern.id, 'dk': dedupe},
    );
    if (recent.isNotEmpty) {
      final resolvedAt = recent.first[1] is DateTime ? (recent.first[1] as DateTime).toUtc() : null;
      if (resolvedAt != null && cooldown > Duration.zero && now.difference(resolvedAt) < cooldown) return;
      await conn.execute(
        Sql.named('''
          UPDATE detected_problems SET
            title = @title,
            severity = @sev,
            status = 'open',
            window_start = @ws,
            window_end = @we,
            payload = @payload::jsonb,
            runs = 1,
            clear_runs = 0,
            first_detected_at = @now,
            last_detected_at = @now,
            resolved_at = NULL,
            learning = @learn,
            suppressed_by = NULL,
            updated_at = now()
          WHERE id = @id
        '''),
        parameters: {
          'id': recent.first[0],
          'title': detection.title,
          'sev': detection.severity,
          'ws': detection.windowStart,
          'we': detection.windowEnd,
          'payload': jsonEncode(detection.payload),
          'now': now,
          'learn': detection.payload['learning'] == true,
        },
      );
      return;
    }

    await conn.execute(
      Sql.named('''
        INSERT INTO detected_problems (
          id, project_id, detector, fingerprint, title, severity, status, shadow,
          window_start, window_end, payload, pattern_id, pattern_ver, def_hash, origin,
          dedupe_key, first_detected_at, last_detected_at, runs, clear_runs, learning
        ) VALUES (
          @id, @pid, @det, @fp, @title, @sev, 'open', TRUE,
          @ws, @we, @payload::jsonb, @pat, @ver, @hash, @origin,
          @dk, @now, @now, 1, 0, @learn
        )
      '''),
      parameters: {
        'id': newId(),
        'pid': projectId,
        'det': pattern.id,
        'fp': dedupe,
        'title': detection.title,
        'sev': detection.severity,
        'ws': detection.windowStart,
        'we': detection.windowEnd,
        'payload': jsonEncode(detection.payload),
        'pat': pattern.id,
        'ver': pattern.version,
        'hash': detection.payload['defHash']?.toString() ?? '',
        'origin': pattern.origin,
        'dk': dedupe,
        'now': now,
        'learn': detection.payload['learning'] == true,
      },
    );
  }

  Future<void> markClears({
    required String projectId,
    required PatternDef pattern,
    required Set<String> firingKeys,
    required DateTime now,
  }) async {
    final conn = await db.connect();
    final resolveAfter = pattern.dedupe['resolveAfterClearRuns'] is num
        ? (pattern.dedupe['resolveAfterClearRuns'] as num).toInt()
        : 3;
    final open = await conn.execute(
      Sql.named('''
        SELECT id, dedupe_key, clear_runs FROM detected_problems
        WHERE project_id = @pid AND pattern_id = @pat AND status = 'open' AND resolved_at IS NULL
      '''),
      parameters: {'pid': projectId, 'pat': pattern.id},
    );
    for (final row in open) {
      final key = row[1]?.toString() ?? '';
      if (firingKeys.contains(key)) continue;
      final clear = (row[2] as int? ?? 0) + 1;
      if (clear >= resolveAfter) {
        await conn.execute(
          Sql.named('''
            UPDATE detected_problems SET
              status = 'resolved', resolved_at = @now, clear_runs = @c, updated_at = now()
            WHERE id = @id
          '''),
          parameters: {'id': row[0], 'now': now, 'c': clear},
        );
      } else {
        await conn.execute(
          Sql.named('UPDATE detected_problems SET clear_runs = @c, updated_at = now() WHERE id = @id'),
          parameters: {'id': row[0], 'c': clear},
        );
      }
    }
  }

  Future<void> applySupersedes({
    required String projectId,
    required List<PatternDef> patterns,
  }) async {
    final conn = await db.connect();
    for (final pattern in patterns) {
      final supersedes = pattern.dedupe['supersedes'];
      if (supersedes is! List || supersedes.isEmpty) continue;
      final open = await conn.execute(
        Sql.named('''
          SELECT dedupe_key FROM detected_problems
          WHERE project_id = @pid AND pattern_id = @pat AND status = 'open' AND resolved_at IS NULL
        '''),
        parameters: {'pid': projectId, 'pat': pattern.id},
      );
      if (open.isEmpty) continue;
      for (final hidden in supersedes) {
        await conn.execute(
          Sql.named('''
            UPDATE detected_problems SET suppressed_by = @by, updated_at = now()
            WHERE project_id = @pid AND pattern_id = @hid AND status = 'open' AND resolved_at IS NULL
          '''),
          parameters: {'pid': projectId, 'hid': hidden.toString(), 'by': pattern.id},
        );
      }
    }
  }

  Future<void> resolveExpected({
    required String projectId,
    required DateTime now,
  }) async {
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        UPDATE detected_problems SET
          status = 'resolved',
          resolved_at = @now,
          payload = payload || '{"resolvedReason":"expected_by_settings"}'::jsonb,
          updated_at = now()
        WHERE project_id = @pid
          AND pattern_id IS NOT NULL
          AND status = 'open'
          AND resolved_at IS NULL
          AND COALESCE((payload->>'expectedExplained')::boolean, FALSE)
      '''),
      parameters: {'pid': projectId, 'now': now},
    );
    final settingsRows = await conn.execute(
      Sql.named('SELECT settings FROM projects WHERE id = @id'),
      parameters: {'id': projectId},
    );
    final settings = settingsRows.firstOrNull?[0] is Map
        ? Map<String, dynamic>.from(settingsRows.first[0] as Map)
        : <String, dynamic>{};
    final sdk = ProjectSdkConfig.fromJson(settings['sdk'] is Map ? Map<String, dynamic>.from(settings['sdk'] as Map) : null);
    final ignores = journeyIgnoresFromSettings(settings);
    final open = await conn.execute(
      Sql.named('''
        SELECT id, payload FROM detected_problems
        WHERE project_id = @pid AND pattern_id IS NOT NULL
          AND status = 'open' AND resolved_at IS NULL
      '''),
      parameters: {'pid': projectId},
    );
    for (final row in open) {
      final payload = row[1] is Map ? Map<String, dynamic>.from(row[1] as Map) : <String, dynamic>{};
      final scope = payload['scope'] is Map ? Map<String, dynamic>.from(payload['scope'] as Map) : <String, dynamic>{};
      final screen = '${scope['screen'] ?? ''}';
      final method = '${scope['method'] ?? scope['network.method'] ?? ''}';
      final route = '${scope['route'] ?? scope['network.route'] ?? ''}';
      final unnamed = screen.isNotEmpty && isUnnamedScreenRoute(screen);
      final status = int.tryParse('${scope['status'] ?? scope['network.status'] ?? ''}');
      final expectedRoute = route.isNotEmpty &&
          (isExpectedByProject(
                rules: sdk.expectedNetworkRules,
                ignoredEndpoints: ignores.endpoints,
                ignoredStatusCodes: ignores.statusCodes,
                faultOverrides: sdk.networkFaultOverrides,
                method: method.isEmpty ? null : method,
                url: route,
                storedRoute: route,
                status: status,
                hasResponse: status != null,
              ) ||
              routeCoveredByExpectedRules(
                rules: sdk.expectedNetworkRules,
                method: method.isEmpty ? null : method,
                route: route,
              ));
      if (!unnamed && !expectedRoute) continue;
      await conn.execute(
        Sql.named('''
          UPDATE detected_problems SET
            status = 'resolved',
            resolved_at = @now,
            payload = payload || '{"resolvedReason":"expected_by_settings"}'::jsonb,
            updated_at = now()
          WHERE id = @id
        '''),
        parameters: {'id': row[0], 'now': now},
      );
    }
  }

  Duration _cooldown(PatternDef pattern) {
    final raw = pattern.dedupe['cooldown']?.toString() ?? '';
    if (raw.endsWith('h')) return Duration(hours: int.tryParse(raw.substring(0, raw.length - 1)) ?? 0);
    if (raw.endsWith('m')) return Duration(minutes: int.tryParse(raw.substring(0, raw.length - 1)) ?? 0);
    if (raw.endsWith('d')) return Duration(days: int.tryParse(raw.substring(0, raw.length - 1)) ?? 0);
    return Duration.zero;
  }
}
