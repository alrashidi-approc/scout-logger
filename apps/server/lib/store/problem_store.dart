import 'dart:convert';
import 'dart:io';

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';

import '../db/scout_db.dart';
import '../util/ids.dart';
import '../util/redaction.dart';

const problemLabels = {'real', 'false_alarm', 'duplicate', 'not_actionable'};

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

  Future<List<Map<String, dynamic>>> list(String projectId, {String? label, String? status}) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('''
        SELECT id, project_id, detector, fingerprint, title, severity, status, label, shadow,
               window_start, window_end, payload, detected_at, updated_at
        FROM detected_problems
        WHERE project_id = @pid
          AND (@label::text IS NULL OR label = @label)
          AND (@status::text IS NULL OR status = @status)
          AND COALESCE(learning, FALSE) = FALSE
          AND suppressed_by IS NULL
        ORDER BY detected_at DESC
        LIMIT 200
      '''),
      parameters: {'pid': projectId, 'label': label, 'status': status},
    );
    return [
      for (final r in rows)
        if (_row(r) case final row when !_hiddenScope(row)) row,
    ];
  }

  bool _hiddenScope(Map<String, dynamic> row) {
    final payload = row['payload'] is Map ? Map<String, dynamic>.from(row['payload'] as Map) : const <String, dynamic>{};
    final scope = payload['scope'] is Map ? Map<String, dynamic>.from(payload['scope'] as Map) : const <String, dynamic>{};
    final screen = '${scope['screen'] ?? ''}';
    return screen.isNotEmpty && isUnnamedScreenRoute(screen);
  }

  Future<Map<String, dynamic>?> get(String projectId, String id) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('''
        SELECT id, project_id, detector, fingerprint, title, severity, status, label, shadow,
               window_start, window_end, payload, detected_at, updated_at
        FROM detected_problems
        WHERE project_id = @pid AND id = @id
      '''),
      parameters: {'pid': projectId, 'id': id},
    );
    return rows.isEmpty ? null : _row(rows.first);
  }

  Future<Map<String, dynamic>?> label(String projectId, String id, String label, {String? reason}) async {
    if (!problemLabels.contains(label)) {
      throw ArgumentError('label must be real, false_alarm, duplicate, or not_actionable');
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
    if (clipped != null && clipped.length > 200) clipped = clipped.substring(0, 200);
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
    return _row(rows.first);
  }

  Map<String, dynamic> _row(ResultRow r) {
    String? iso(Object? v) => v is DateTime ? v.toUtc().toIso8601String() : v?.toString();
    final payload = r[11];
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
      'payload': payload is Map ? Map<String, dynamic>.from(payload) : <String, dynamic>{},
      'detectedAt': iso(r[12]),
      'updatedAt': iso(r[13]),
    };
  }
}
