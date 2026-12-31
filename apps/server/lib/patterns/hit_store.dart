import 'dart:convert';

import 'package:postgres/postgres.dart';

import '../db/scout_db.dart';
import 'journey_matcher.dart';

class HitStore {
  HitStore(this.db);
  final ScoutDb db;

  Future<void> upsertHits({
    required String projectId,
    required String sessionId,
    required List<JourneyHit> hits,
    List<String> patternIds = const [],
    DateTime? receivedAt,
    Session? session,
  }) async {
    final pats = {
      ...patternIds,
      for (final hit in hits) hit.patternId,
    }.toList();
    if (pats.isEmpty) return;
    final conn = session ?? await db.connect();
    final received = (receivedAt ?? DateTime.now()).toUtc();
    final keep = [for (final hit in hits) '${hit.patternId}\t${hit.hitKey}'];
    await conn.execute(
      Sql.named('''
        DELETE FROM pattern_session_hits
        WHERE project_id = @pid AND session_id = @sid
          AND pattern_id = ANY(@pats)
          AND NOT ((pattern_id || E'\t' || hit_key) = ANY(@keep))
      '''),
      parameters: {
        'pid': projectId,
        'sid': sessionId,
        'pats': pats,
        'keep': keep,
      },
    );
    for (final hit in hits) {
      await conn.execute(
        Sql.named('''
          INSERT INTO pattern_session_hits (
            project_id, pattern_id, session_id, hit_key, occurred_at, received_at, payload
          ) VALUES (
            @pid, @pat, @sid, @key, @at, @recv, @payload::jsonb
          )
          ON CONFLICT (project_id, pattern_id, session_id, hit_key) DO UPDATE SET
            payload = EXCLUDED.payload
        '''),
        parameters: {
          'pid': projectId,
          'pat': hit.patternId,
          'sid': sessionId,
          'key': hit.hitKey,
          'at': hit.at.toUtc(),
          'recv': received,
          'payload': jsonEncode({
            'scope': hit.scope,
            if (hit.exampleIds.isNotEmpty) 'examples': hit.exampleIds,
          }),
        },
      );
    }
  }
}
