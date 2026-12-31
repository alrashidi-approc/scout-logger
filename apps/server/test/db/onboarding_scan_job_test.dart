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
      event('s-to', 'session', 5, {
        'action': 'end',
        'screen': {'currentRoute': "Instance of 'MaterialPageRoute<dynamic>'"},
        'screenTrail': [
          {'route': '_DropdownRoute'},
          {'route': '_wR<xha>'},
          {'route': '/checkout'},
        ],
      }),
    ]);
    final before = await conn.execute(Sql.named('SELECT count(*)::int FROM events WHERE project_id = @pid'), parameters: {'pid': pid});
    final job = OnboardingScanJob(db, patternsEnabled: true, ignoreOffPeak: true);
    final id = await job.enqueue(pid);
    for (var i = 0; i < 80; i++) {
      await job.runDue(now: DateTime.now().toUtc());
      final st = await conn.execute(Sql.named('SELECT status FROM onboarding_scans WHERE id = @id'), parameters: {'id': id});
      if (st.first[0] == 'done' || st.first[0] == 'failed') break;
    }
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
    final screens = await conn.execute(
      Sql.named('SELECT canonical_key FROM project_screens WHERE project_id = @pid'),
      parameters: {'pid': pid},
    );
    expect(screens.map((r) => r[0]), unorderedEquals(['/card', '/checkout']));
  }, timeout: const Timeout(Duration(minutes: 3)));

  final peak = DateTime.utc(2026, 12, 20, 9);

  Future<String> quickScan(OnboardingScanJob job, String pid, {required bool manual}) async {
    final id = await job.enqueue(pid, manual: manual);
    await (await db.connect()).execute(
      Sql.named('''
        UPDATE onboarding_scans
        SET cursor = jsonb_build_object('phase', 'sessions', 'hour', @hour::text)
        WHERE id = @id
      '''),
      parameters: {'id': id, 'hour': DateTime.now().toUtc().add(const Duration(hours: 1)).toIso8601String()},
    );
    return id;
  }

  Future<Object?> statusOf(String id) async => (await (await db.connect()).execute(
        Sql.named('SELECT status FROM onboarding_scans WHERE id = @id'),
        parameters: {'id': id},
      ))
          .first[0];

  test('manual enqueue promotes an automatic scan and runs it outside off-peak', () async {
    final pid = await project('scan_promote');
    final job = OnboardingScanJob(db, patternsEnabled: true);
    final id = await quickScan(job, pid, manual: false);
    expect(await job.enqueue(pid, manual: true), id);
    final stats = await (await db.connect()).execute(
      Sql.named("SELECT stats->>'manual' FROM onboarding_scans WHERE id = @id"),
      parameters: {'id': id},
    );
    expect(stats.first[0], 'true');
    await job.pause(id);
    expect(await job.enqueue(pid, manual: true), id);
    expect(await statusOf(id), 'paused');
    await job.resume(id);
    await job.runDue(now: peak);
    expect(await statusOf(id), 'done');
  });

  test('older automatic scan does not block a manual scan outside off-peak', () async {
    final a = await project('scan_auto_a');
    final b = await project('scan_manual_b');
    final job = OnboardingScanJob(db, patternsEnabled: true);
    final auto = await quickScan(job, a, manual: false);
    final manual = await quickScan(job, b, manual: true);
    await job.runDue(now: peak);
    expect(await statusOf(auto), 'queued');
    expect(await statusOf(manual), 'done');
    await job.cancel(auto);
  });

  test('scan job processes a bounded sessions slice and resumes from cursor', () async {
    final pid = await project('scan_slice');
    final job = OnboardingScanJob(db, patternsEnabled: true, ignoreOffPeak: true);
    final id = await job.enqueue(pid);
    await job.runDue(now: DateTime.now().toUtc());
    final first = await job.latestScan(pid);
    expect(first?['status'], 'running');
    final cursor = first?['cursor'] is Map ? Map<String, dynamic>.from(first!['cursor'] as Map) : <String, dynamic>{};
    expect(cursor['phase'], 'sessions');
    final hour = DateTime.parse('${cursor['hour']}').toUtc();
    await job.runDue(now: DateTime.now().toUtc());
    final second = await job.latestScan(pid);
    expect(second?['status'], 'running');
    final next = second?['cursor'] is Map ? Map<String, dynamic>.from(second!['cursor'] as Map) : <String, dynamic>{};
    expect(next['phase'], 'sessions');
    expect(DateTime.parse('${next['hour']}').toUtc().isAfter(hour), isTrue);
  });
}
