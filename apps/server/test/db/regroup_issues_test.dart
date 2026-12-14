@Tags(['db'])
library;

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:scout_server/util/ids.dart';
import 'package:scout_server/util/regroup_issues.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();
  final store = ScoutStore(db);

  Future<String> project(String id) async {
    await (await db.connect()).execute(
      Sql.named('INSERT INTO projects (id, name, slug) VALUES (@id, @id, @id)'),
      parameters: {'id': id},
    );
    return id;
  }

  Future<void> seedSplit(String pid) async {
    final now = DateTime.now().toUtc();
    final conn = await db.connect();
    for (var i = 0; i < 3; i++) {
      final issueId = '$pid-i$i';
      final at = now.subtract(Duration(minutes: 3 - i));
      final payload = {
        'message': 'TimeoutException after 0:01:00.000000: Future not completed',
        'level': 'error',
        'environment': 'production',
        'stack': '#0 Api.get (package:consulate/src/api.dart:${10 + i}:1)\n#1 main (package:consulate/main.dart:1:1)',
      };
      await conn.execute(
        Sql.named('''
          INSERT INTO issues (id, project_id, fingerprint, type, title, first_seen_at, last_seen_at, event_count, status)
          VALUES (@id, @pid, @fp, 'error', @title, @at, @at, 1, 'open')
        '''),
        parameters: {
          'id': issueId,
          'pid': pid,
          'fp': 'legacy-$i',
          'title': payload['message'],
          'at': at,
        },
      );
      await conn.execute(
        Sql.named('''
          INSERT INTO events (id, project_id, issue_id, type, occurred_at, message, payload)
          VALUES (@id, @pid, @iid, 'error', @at, @msg, @payload::jsonb)
        '''),
        parameters: {
          'id': '$pid-e$i',
          'pid': pid,
          'iid': issueId,
          'at': at,
          'msg': payload['message'],
          'payload': payload,
        },
      );
    }
  }

  test('dry-run prints network kind split counts', () async {
    final pid = await project('rg-split');
    final now = DateTime.now().toUtc();
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        INSERT INTO issues (id, project_id, fingerprint, type, title, first_seen_at, last_seen_at, event_count, status)
        VALUES (@id, @pid, 'legacy-net', 'network', 'POST empCardImageM', @at, @at, 3, 'open')
      '''),
      parameters: {'id': '$pid-i', 'pid': pid, 'at': now},
    );
    Future<void> ev(String id, Map network) => conn.execute(
          Sql.named('''
            INSERT INTO events (id, project_id, issue_id, type, occurred_at, message, payload)
            VALUES (@id, @pid, @iid, 'network', @at, 'net', @payload::jsonb)
          '''),
          parameters: {
            'id': id,
            'pid': pid,
            'iid': '$pid-i',
            'at': now,
            'payload': {'level': 'error', 'network': network},
          },
        );
    await ev('$pid-e1', {
      'method': 'POST',
      'url': '/EPAMobileAppServices/resources/empCardImageM',
      'statusCode': 404,
      'hasResponse': true,
    });
    await ev('$pid-e2', {
      'method': 'POST',
      'url': '/EPAMobileAppServices/resources/empCardImageM',
      'hasResponse': false,
      'errorType': 'receiveTimeout',
      'error': 'Receive timeout',
    });
    await ev('$pid-e3', {
      'method': 'POST',
      'url': '/EPAMobileAppServices/resources/empCardImageM',
      'hasResponse': false,
      'errorType': 'receiveTimeout',
      'error': 'timeout',
    });
    final report = await regroupIssues(db, projectId: pid, apply: false);
    expect(report.written, isFalse);
    expect(report.text, contains('404'));
    expect(report.text, contains('receive_timeout'));
    expect(report.groups, greaterThan(1));
  });

  test('dry-run reports groups and writes nothing', () async {
    final pid = await project('rg-dry');
    await seedSplit(pid);
    final conn = await db.connect();
    Future<List<List<Object?>>> snap() async => [
          for (final r in await conn.execute(
            Sql.named('SELECT id, fingerprint, event_count, status FROM issues WHERE project_id = @pid ORDER BY id'),
            parameters: {'pid': pid},
          ))
            r.toList(),
        ];
    final before = await snap();
    final eventCount = (await conn.execute(
      Sql.named('SELECT count(*)::int FROM events WHERE project_id = @pid'),
      parameters: {'pid': pid},
    ))
        .first[0] as int;
    final report = await regroupIssues(db, projectId: pid, apply: false);
    expect(report.issues, greaterThan(1));
    expect(report.groups, 1);
    expect(report.written, isFalse);
    expect(await snap(), before);
    expect(
      (await conn.execute(Sql.named('SELECT count(*)::int FROM events WHERE project_id = @pid'), parameters: {'pid': pid}))
          .first[0],
      eventCount,
    );
    final aliases = await conn.execute("SELECT count(*)::int FROM issue_aliases WHERE project_id = 'rg-dry'");
    expect(aliases.first[0], 0);
  });

  test('apply merges without deleting events, aliases old fingerprints, open wins', () async {
    final pid = await project('rg-apply');
    await seedSplit(pid);
    final conn = await db.connect();
    final issues = await conn.execute(
      Sql.named('SELECT id FROM issues WHERE project_id = @pid ORDER BY first_seen_at, id'),
      parameters: {'pid': pid},
    );
    expect(issues.length, greaterThan(1));
    await conn.execute(
      Sql.named("UPDATE issues SET status = 'resolved' WHERE id = @id"),
      parameters: {'id': issues.first[0]},
    );
    await conn.execute(
      Sql.named("UPDATE issues SET status = 'open' WHERE id = @id"),
      parameters: {'id': issues.last[0]},
    );
    final eventsBefore = (await conn.execute(
      Sql.named('SELECT count(*)::int FROM events WHERE project_id = @pid'),
      parameters: {'pid': pid},
    ))
        .first[0] as int;

    final report = await regroupIssues(db, projectId: pid, apply: true);
    expect(report.written, isTrue);
    expect(report.groups, 1);

    final eventsAfter = (await conn.execute(
      Sql.named('SELECT count(*)::int FROM events WHERE project_id = @pid'),
      parameters: {'pid': pid},
    ))
        .first[0] as int;
    expect(eventsAfter, eventsBefore);

    final keeper = (await conn.execute(
      Sql.named('''
        SELECT id, fingerprint, status, event_count FROM issues
        WHERE project_id = @pid AND fingerprint LIKE 'v3:%'
      '''),
      parameters: {'pid': pid},
    )).first;
    expect(keeper[0], issues.first[0]);
    expect(keeper[2], 'open');
    expect(keeper[3], eventsBefore);
    expect(
      (await conn.execute(
        Sql.named('SELECT count(*)::int FROM events WHERE project_id = @pid AND issue_id = @id'),
        parameters: {'pid': pid, 'id': keeper[0]},
      ))
          .first[0],
      eventsBefore,
    );
    final aliases = await conn.execute(
      Sql.named('SELECT old_fingerprint, issue_id FROM issue_aliases WHERE project_id = @pid'),
      parameters: {'pid': pid},
    );
    expect(aliases, isNotEmpty);
    expect({for (final a in aliases) a[1]}, {keeper[0]});

    final again = await regroupIssues(db, projectId: pid, apply: true);
    expect(again.groups, 1);
    expect(
      (await conn.execute(Sql.named('SELECT count(*)::int FROM events WHERE project_id = @pid'), parameters: {'pid': pid}))
          .first[0],
      eventsBefore,
    );
    expect(
      (await conn.execute(
        Sql.named("SELECT count(*)::int FROM issues WHERE project_id = @pid AND fingerprint LIKE 'v3:%' AND status <> 'ignored'"),
        parameters: {'pid': pid},
      ))
          .first[0],
      1,
    );
  });

  test('ingest resolves aliases onto the kept issue', () async {
    final pid = await project('rg-alias');
    await seedSplit(pid);
    await regroupIssues(db, projectId: pid, apply: true);
    final conn = await db.connect();
    final keeper = (await conn.execute(
      Sql.named("SELECT id FROM issues WHERE project_id = @pid AND fingerprint LIKE 'v3:%' AND status <> 'ignored'"),
      parameters: {'pid': pid},
    ))
        .first[0] as String;
    final oldFp = (await conn.execute(
      Sql.named('SELECT old_fingerprint FROM issue_aliases WHERE project_id = @pid LIMIT 1'),
      parameters: {'pid': pid},
    ))
        .first[0] as String;

    // A later event whose current fingerprint is the kept v3 hash lands on the keeper.
    final payload = {
      'message': 'TimeoutException after 0:02:00.000000: Future not completed',
      'level': 'error',
      'environment': 'production',
      'stack': '#0 Api.get (package:consulate/src/api.dart:99:1)\n#1 main (package:consulate/main.dart:1:1)',
    };
    await store.ingestBatch(
      projectId: pid,
      keyId: 'k',
      enrichment: const {},
      events: [IngestEvent(type: 'error', timestamp: DateTime.now().toUtc().toIso8601String(), payload: payload)],
    );
    final issueId = (await conn.execute(
      Sql.named('SELECT issue_id FROM events WHERE project_id = @pid ORDER BY occurred_at DESC LIMIT 1'),
      parameters: {'pid': pid},
    ))
        .first[0];
    expect(issueId, keeper);
    expect(eventFingerprint('error', payload), startsWith('v3:'));
    expect(oldFp, isNot(eventFingerprint('error', payload)));
  });
}
