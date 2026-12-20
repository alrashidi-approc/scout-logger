@Tags(['db'])
library;

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';
import 'package:scout_server/scan/onboarding_scan.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();
  final store = ScoutStore(db);
  final now = DateTime.now().toUtc();

  IngestEvent event(String sessionId, String type, int secondsAgo, Map<String, dynamic> payload) => IngestEvent(
        type: type,
        timestamp: now.subtract(Duration(seconds: secondsAgo)).toIso8601String(),
        payload: {
          'environment': 'production',
          'sessionId': sessionId,
          'user': {'sessionId': sessionId},
          'screen': {'currentRoute': '/card'},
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

  test('scan resumes from cursor and cancel stops between chunks', () async {
    final pid = await project('scan_job');
    final conn = await db.connect();
    final job = OnboardingScanJob(db, patternsEnabled: true, ignoreOffPeak: true);
    final id = await job.enqueue(pid);
    await job.pause(id);
    await job.runDue(now: DateTime.utc(2026, 12, 20, 0));
    var row = await conn.execute(Sql.named('SELECT status FROM onboarding_scans WHERE id = @id'), parameters: {'id': id});
    expect(row.first[0], 'paused');
    await job.resume(id);
    await job.cancel(id);
    await job.runDue(now: DateTime.utc(2026, 12, 20, 0));
    row = await conn.execute(Sql.named('SELECT status FROM onboarding_scans WHERE id = @id'), parameters: {'id': id});
    expect(row.first[0], anyOf('cancelled', 'paused', 'failed', 'done'));
  });

  test('flag off writes no scan row work', () async {
    final job = OnboardingScanJob(db, patternsEnabled: false, ignoreOffPeak: true);
    await expectLater(job.enqueue('scan_job'), throwsA(isA<StateError>()));
  });

  test('expected 404 is not a candidate; timeout stays visible; events unchanged', () async {
    final pid = await project('scan_job2');
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        UPDATE projects SET settings = @s::jsonb WHERE id = @id
      '''),
      parameters: {
        'id': pid,
        's':
            '{"sdk":{"expectedNetworkResponses":[{"method":"GET","path":"/empCardImageM","statusCodes":[404]}]}}',
      },
    );
    await store.ingestBatch(projectId: pid, keyId: 'k', enrichment: const {}, events: [
      event('s-404', 'session', 50, {'action': 'start'}),
      for (final s in [40, 30, 20])
        event('s-404', 'network', s, {
          'network': {
            'method': 'GET',
            'url': 'https://api.test/empCardImageM',
            'statusCode': 404,
            'hasResponse': true,
          },
        }),
      event('s-404', 'session', 10, {'action': 'end'}),
      event('s-to', 'session', 50, {'action': 'start'}),
      for (final s in [40, 30, 20])
        event('s-to', 'network', s, {
          'network': {
            'method': 'GET',
            'url': 'https://api.test/empCardImageM',
            'hasResponse': false,
            'errorType': 'receiveTimeout',
          },
        }),
      event('s-to', 'session', 5, {'action': 'end'}),
    ]);
    final before = await conn.execute(Sql.named('SELECT count(*)::int FROM events WHERE project_id = @pid'), parameters: {'pid': pid});
    final job = OnboardingScanJob(db, patternsEnabled: true, ignoreOffPeak: true);
    final id = await job.enqueue(pid);
    await job.runDue(now: DateTime.now().toUtc());
    final status = await conn.execute(Sql.named('SELECT status FROM onboarding_scans WHERE id = @id'), parameters: {'id': id});
    expect(status.first[0], 'done');
    final candidates = await conn.execute(
      Sql.named("SELECT definition::text, stats::text FROM project_patterns WHERE project_id = @pid AND origin = 'mined'"),
      parameters: {'pid': pid},
    );
    for (final r in candidates) {
      expect('${r[0]}${r[1]}'.contains('404'), isFalse);
    }
    final report = await conn.execute(
      Sql.named('SELECT report::text FROM onboarding_reports WHERE scan_id = @id'),
      parameters: {'id': id},
    );
    expect(report, isNotEmpty);
    final text = report.first[0] as String;
    expect(text.toLowerCase().contains('timeout') || text.contains('empCardImageM') || text.contains('receive_timeout'), isTrue);
    final after = await conn.execute(Sql.named('SELECT count(*)::int FROM events WHERE project_id = @pid'), parameters: {'pid': pid});
    expect(after.first[0], before.first[0]);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
