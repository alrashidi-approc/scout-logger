import 'dart:convert';
import 'dart:io';

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';

import '../db/scout_db.dart';
import '../patterns/journey_event.dart';
import '../patterns/pattern_catalog.dart';
import '../util/ids.dart';
import '../util/redaction.dart';

const problemLabels = {'real', 'false_alarm', 'duplicate', 'not_actionable'};

const _problemSelect = '''
        SELECT id, project_id, detector, fingerprint, title, severity, status, label, shadow,
               window_start, window_end, payload, detected_at, updated_at,
               first_detected_at, last_detected_at, resolved_at, pattern_ver, runs, pattern_id
''';

class ProblemStore {
  ProblemStore(this.db);

  final ScoutDb db;

  Future<String> upsert({
    required String projectId,
    required String detector,
    required String fingerprint,
    required String title,
    String severity = 'medium',
    String status = 'open',
    Map<String, dynamic> payload = const {},
    DateTime? windowStart,
    DateTime? windowEnd,
  }) async {
    final conn = await db.connect();
    final id = newId();
    final rows = await conn.execute(
      Sql.named('''
        INSERT INTO detected_problems (
          id, project_id, detector, fingerprint, title, severity, status, shadow,
          window_start, window_end, payload
        ) VALUES (
          @id, @pid, @det, @fp, @title, @sev, @status, TRUE, @ws, @we, @payload::jsonb
        )
        ON CONFLICT (project_id, detector, fingerprint) DO UPDATE SET
          title = EXCLUDED.title,
          severity = EXCLUDED.severity,
          status = EXCLUDED.status,
          window_start = EXCLUDED.window_start,
          window_end = EXCLUDED.window_end,
          payload = EXCLUDED.payload,
          updated_at = now()
        RETURNING id
      '''),
      parameters: {
        'id': id,
        'pid': projectId,
        'det': detector,
        'fp': fingerprint,
        'title': title,
        'sev': severity,
        'status': status,
        'ws': windowStart,
        'we': windowEnd,
        'payload': jsonEncode(payload),
      },
    );
    return rows.first[0] as String;
  }

  Future<List<Map<String, dynamic>>> list(
    String projectId, {
    String? label,
    String? status,
    bool includeResolved = false,
    bool includeStale = false,
    bool currentVersionOnly = true,
    bool includeExpected = false,
    int limit = 200,
  }) async {
    final conn = await db.connect();
    final effectiveStatus = includeResolved ? status : (status ?? 'open');
    final rows = await conn.execute(
      Sql.named('''
        $_problemSelect
        FROM detected_problems
        WHERE project_id = @pid
          AND (@label::text IS NULL OR label = @label)
          AND (@status::text IS NULL OR status = @status)
          AND COALESCE(learning, FALSE) = FALSE
          AND suppressed_by IS NULL
        ORDER BY detected_at DESC
        LIMIT @lim
      '''),
      parameters: {
        'pid': projectId,
        'label': label,
        'status': effectiveStatus,
        'lim': limit.clamp(1, 1000),
      },
    );
    final settingsRows = await conn.execute(
      Sql.named('SELECT settings FROM projects WHERE id = @id'),
      parameters: {'id': projectId},
    );
    final settings = settingsRows.firstOrNull?[0] is Map
        ? Map<String, dynamic>.from(settingsRows.first[0] as Map)
        : <String, dynamic>{};
    final versions = {
      for (final p in await loadEffectivePatterns(db, projectId))
        p.id: p.version,
    };
    final now = DateTime.now().toUtc();
    return [
      for (final r in rows)
        if (_row(r,
                versions: versions,
                now: now,
                currentVersionOnly: currentVersionOnly)
            case final row
            when !_hiddenScope(row) &&
                (includeResolved || '${row['status']}' == 'open') &&
                (includeStale || row['stale'] != true) &&
                (includeResolved ||
                    includeExpected ||
                    !findingHiddenByCurrentSettings(
                      row['payload'] is Map
                          ? Map<String, dynamic>.from(row['payload'] as Map)
                          : const {},
                      settings,
                    )))
          row,
    ];
  }

  bool _hiddenScope(Map<String, dynamic> row) {
    final payload = row['payload'] is Map
        ? Map<String, dynamic>.from(row['payload'] as Map)
        : const <String, dynamic>{};
    final scope = payload['scope'] is Map
        ? Map<String, dynamic>.from(payload['scope'] as Map)
        : const <String, dynamic>{};
    final screen = '${scope['screen'] ?? ''}';
    return screen.isNotEmpty && isUnnamedScreenRoute(screen);
  }

  Future<Map<String, dynamic>?> get(String projectId, String id) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('''
        $_problemSelect
        FROM detected_problems
        WHERE project_id = @pid AND id = @id
      '''),
      parameters: {'pid': projectId, 'id': id},
    );
    if (rows.isEmpty) return null;
    final versions = {
      for (final p in await loadEffectivePatterns(db, projectId))
        p.id: p.version,
    };
    return _row(rows.first,
        versions: versions,
        now: DateTime.now().toUtc(),
        currentVersionOnly: false);
  }

  Future<Map<String, dynamic>?> label(String projectId, String id, String label,
      {String? reason}) async {
    if (!problemLabels.contains(label)) {
      throw ArgumentError(
          'label must be real, false_alarm, duplicate, or not_actionable');
    }
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('''
        UPDATE detected_problems
        SET label = @label, updated_at = now()
        WHERE project_id = @pid AND id = @id
        RETURNING id, project_id, detector, fingerprint, title, severity, status, label, shadow,
                  window_start, window_end, payload, detected_at, updated_at, pattern_id, pattern_ver
      '''),
      parameters: {'pid': projectId, 'id': id, 'label': label},
    );
    if (rows.isEmpty) return null;
    var clipped = reason?.trim();
    if (clipped != null && clipped.isEmpty) clipped = null;
    if (clipped != null && clipped.length > 200)
      clipped = clipped.substring(0, 200);
    if (clipped != null) clipped = redactText(clipped);
    final patternId = (rows.first[14] ?? rows.first[2]).toString();
    final patternVer = rows.first[15] is int ? rows.first[15] as int : 1;
    try {
      await conn.execute(
        Sql.named('''
          INSERT INTO problem_feedback (id, project_id, problem_id, pattern_id, pattern_ver, label, reason)
          VALUES (@id, @pid, @prob, @pat, @ver, @label, @reason)
        '''),
        parameters: {
          'id': newId(),
          'pid': projectId,
          'prob': id,
          'pat': patternId,
          'ver': patternVer,
          'label': label,
          'reason': clipped,
        },
      );
    } catch (e, st) {
      stderr.writeln('problem_feedback insert failed: $e\n$st');
      rethrow;
    }
    return get(projectId, id);
  }

  Future<List<Map<String, dynamic>>> labelMany(
    String projectId,
    List<String> ids,
    String label, {
    String? reason,
  }) async {
    final out = <Map<String, dynamic>>[];
    for (final id in ids) {
      final row = await this.label(projectId, id, label, reason: reason);
      if (row != null) out.add(row);
    }
    return out;
  }

  Map<String, dynamic> _row(
    ResultRow r, {
    Map<String, int> versions = const {},
    DateTime? now,
    bool currentVersionOnly = true,
  }) {
    String? iso(Object? v) =>
        v is DateTime ? v.toUtc().toIso8601String() : v?.toString();
    final payload = r[11];
    final payloadMap = payload is Map
        ? Map<String, dynamic>.from(payload)
        : <String, dynamic>{};
    final patternId =
        (r.length > 19 ? r[19] : null)?.toString() ?? r[2].toString();
    final patternVer = r.length > 17 && r[17] is int
        ? r[17] as int
        : (payloadMap['patternVer'] is num
            ? (payloadMap['patternVer'] as num).toInt()
            : null);
    final last = r.length > 15 ? r[15] : null;
    final first = r.length > 14 ? r[14] : null;
    final resolvedAt = r.length > 16 ? r[16] : null;
    final status = '${r[6]}';
    final reason = '${payloadMap['resolvedReason'] ?? ''}';
    final lastAt = last is DateTime
        ? last.toUtc()
        : DateTime.tryParse('${r[12] ?? ''}')?.toUtc();
    final clock = now ?? DateTime.now().toUtc();
    final currentVer = versions[patternId] ?? versions[r[2].toString()];
    final stale = status == 'resolved' ||
        reason == 'stale_detector_logic' ||
        reason == 'expected_by_settings' ||
        (currentVersionOnly &&
            currentVer != null &&
            patternVer != null &&
            patternVer < currentVer) ||
        (lastAt != null && clock.difference(lastAt) > const Duration(days: 7));
    return {
      'id': r[0],
      'projectId': r[1],
      'detector': r[2],
      'fingerprint': r[3],
      'title': r[4],
      'severity': r[5],
      'status': r[6],
      if (r[7] != null) 'label': r[7],
      'shadow': r[8] == true,
      if (r[9] != null) 'windowStart': iso(r[9]),
      if (r[10] != null) 'windowEnd': iso(r[10]),
      'payload': payloadMap,
      'detectedAt': iso(r[12]),
      'updatedAt': iso(r[13]),
      if (first != null) 'firstDetectedAt': iso(first),
      if (last != null) 'lastDetectedAt': iso(last),
      if (resolvedAt != null) 'resolvedAt': iso(resolvedAt),
      if (patternVer != null) 'patternVer': patternVer,
      if (r.length > 18 && r[18] != null) 'runs': r[18],
      'stale': stale,
    };
  }
}
