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
    DateTime? receivedAt,
    Session? session,
  }) async {
    if (hits.isEmpty) return;
    final conn = session ?? await db.connect();
    final received = (receivedAt ?? DateTime.now()).toUtc();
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
