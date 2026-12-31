@Tags(['db'])
library;

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';
import 'package:scout_server/patterns/hit_store.dart';
import 'package:scout_server/patterns/journey_matcher.dart';
import 'package:scout_server/store/analytics_store.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();
  final store = ScoutStore(db);
  final now = DateTime.now().toUtc();

  IngestEvent event(String sessionId, String type, int secondsAgo,
          Map<String, dynamic> payload) =>
      IngestEvent(
        type: type,
        timestamp:
            now.subtract(Duration(seconds: secondsAgo)).toIso8601String(),
        payload: {
          'environment': 'production',
          'sessionId': sessionId,
          'user': {'sessionId': sessionId},
          'screen': {'currentRoute': '/pay'},
          ...payload,
        },
      );

  Future<String> project(String id) async {
    await (await db.connect()).execute(
      Sql.named('INSERT INTO projects (id, name, slug) VALUES (@id, @id, @id)'),
      parameters: {'id': id},
    );
    return id;
  }

  Future<int> hits(String pid, String pattern) async {
    final rows = await (await db.connect()).execute(
      Sql.named(
          'SELECT count(*)::int FROM pattern_session_hits WHERE project_id = @pid AND pattern_id = @p'),
      parameters: {'pid': pid, 'p': pattern},
    );
    return rows.first[0] as int;
  }

  List<IngestEvent> failingPay(String sessionId) => [
        event(sessionId, 'session', 40, {'action': 'start'}),
        for (final s in [30, 20, 10])
          event(sessionId, 'network', s, {
            'network': {
              'method': 'POST',
              'url': 'https://api.test/pay',
              'hasResponse': false,
              'errorType': 'receiveTimeout',
            },
          }),
        event(sessionId, 'session', 5, {'action': 'end'}),
      ];

  test('flag off writes zero hits', () async {
    final pid = await project('ph-off');
    await store.ingestBatch(
        projectId: pid,
        keyId: 'k',
        enrichment: const {},
        events: failingPay('s-off'));
    await AnalyticsStore(db).backfillSessionFriction();
    await AnalyticsStore(db).backfillJourneyHits();
    expect(await hits(pid, 'retry_loop'), 0);
  });

  test('re-evaluating the same session does not double-count hits', () async {
    final pid = await project('ph-idemp');
    await store.ingestBatch(
        projectId: pid,
        keyId: 'k',
        enrichment: const {},
        events: failingPay('s-idemp'));
    final analytics = AnalyticsStore(db, patternsEnabled: true);
    await analytics.backfillSessionFriction();
    await analytics.backfillJourneyHits();
    await (await db.connect()).execute(
      Sql.named(
          'UPDATE app_sessions SET friction_stale = TRUE WHERE project_id = @pid'),
      parameters: {'pid': pid},
    );
    await analytics.backfillSessionFriction();
    await analytics.backfillJourneyHits();
    expect(await hits(pid, 'retry_loop'), 1);
  });

  test(
      'one session with 3 failing calls + end writes retry_loop and failure_then_exit',
      () async {
    final pid = await project('ph-both');
    await store.ingestBatch(
        projectId: pid,
        keyId: 'k',
        enrichment: const {},
        events: failingPay('s-both'));
    final analytics = AnalyticsStore(db, patternsEnabled: true);
    await analytics.backfillSessionFriction();
    await analytics.backfillJourneyHits();
    expect(await hits(pid, 'retry_loop'), 1);
    expect(await hits(pid, 'failure_then_exit'), 1);
  });

  test('re-evaluating a session deletes hits that no longer fire', () async {
    final pid = await project('ph-stale');
    await HitStore(db).upsertHits(
      projectId: pid,
      sessionId: 's-stale',
      patternIds: const ['repeat_request'],
      hits: [
        JourneyHit(
          patternId: 'repeat_request',
          hitKey: 'repeat_request|POST|/empCardImageM',
          at: now,
          scope: const {
            'network.method': 'POST',
            'network.route': '/empCardImageM'
          },
        ),
      ],
    );
    expect(await hits(pid, 'repeat_request'), 1);
    await HitStore(db).upsertHits(
      projectId: pid,
      sessionId: 's-stale',
      patternIds: const ['repeat_request'],
      hits: const [],
    );
    expect(await hits(pid, 'repeat_request'), 0);
  });
}
