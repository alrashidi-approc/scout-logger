import 'package:postgres/postgres.dart';

import 'precision.dart';
import 'shared_library.dart';

class PatternEligibility {
  const PatternEligibility({
    required this.patternId,
    required this.version,
    required this.useful,
    required this.notUseful,
    required this.notActionable,
    required this.duplicate,
    required this.daysOnVersion,
  });

  final String patternId;
  final int version;
  final int useful;
  final int notUseful;
  final int notActionable;
  final int duplicate;
  final int daysOnVersion;

  int get labeled => useful + notUseful + notActionable;

  double get precision => patternPrecision(
        useful: useful,
        notUseful: notUseful,
        notActionable: notActionable,
        duplicate: duplicate,
      );

  bool get eligible => patternEligible(
        precision: precision,
        labeled: labeled,
        daysOnVersion: daysOnVersion,
      );
}

/// Latest label per current, open, non-stale finding — same gate as GET /patterns.
Future<PatternEligibility> projectPatternEligibility(
  Session conn,
  String projectId,
  String patternId,
  int version,
) async {
  final feedback = await conn.execute(
    Sql.named('''
      SELECT label, count(*)::int
      FROM (
        SELECT DISTINCT ON (f.problem_id) f.label
        FROM problem_feedback f
        JOIN detected_problems p ON p.id = f.problem_id
        WHERE f.project_id = @pid
          AND f.pattern_id = @pat
          AND f.pattern_ver = @ver
          AND p.status = 'open'
          AND COALESCE(p.last_detected_at, p.detected_at) >= now() - interval '7 days'
          AND COALESCE(p.payload->>'resolvedReason', '') NOT IN ('stale_detector_logic', 'expected_by_settings')
        ORDER BY f.problem_id, f.created_at DESC
      ) latest
      GROUP BY 1
    '''),
    parameters: {'pid': projectId, 'pat': patternId, 'ver': version},
  );
  final counts = {for (final r in feedback) r[0] as String: r[1] as int};
  return PatternEligibility(
    patternId: patternId,
    version: version,
    useful: counts['real'] ?? 0,
    notUseful: counts['false_alarm'] ?? 0,
    notActionable: counts['not_actionable'] ?? 0,
    duplicate: counts['duplicate'] ?? 0,
    daysOnVersion: await daysOnVersion(conn, projectId, patternId, version),
  );
}
