@Tags(['db'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';
import 'package:scout_server/db/scout_db.dart';
import 'package:scout_server/store/analytics_store.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:scout_server/util/dates.dart';
import 'package:scout_server/util/event_filters.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();
  final store = ScoutStore(db);
  final analytics = AnalyticsStore(db);

  // Golden captured from the pre-trigram per-field ILIKE queries on these fixtures.
  test(
      'search matches the pre-trigram ILIKE results, except the documented differences',
      () async {
    await (await db.connect()).execute(
        "INSERT INTO projects (id, name, slug) VALUES ('s', 's', 's')");
    final now = DateTime.now().toUtc();
    var i = 0;
    IngestEvent ev(String type, Map<String, dynamic> payload) => IngestEvent(
        type: type,
        timestamp: now.subtract(Duration(minutes: ++i)).toIso8601String(),
        payload: payload);
    await store
        .ingestBatch(projectId: 's', keyId: 'k', enrichment: const {}, events: [
      ev('error', {
        'message': 'boom at checkout',
        'level': 'error',
        'user': {
          'id': 'user-42',
          'email': 'alice@example.com',
          'name': 'Alice Smith'
        },
        'device': {'deviceName': 'Pixel 7', 'installId': 'inst-7'},
        'stack': 'StackFrame#0 main.dart\n${'x' * 2100} deepframe',
      }),
      ev('log', {
        'message': 'user tapped pay',
        'level': 'info',
        'sessionId': 'sess-9',
        'user': {'id': 'user-43'}
      }),
      ev('network', {
        'message': 'POST /api/pay',
        'level': 'error',
        'network': {
          'url': 'https://x.test/api/pay',
          'statusCode': 500,
          'method': 'POST',
          'traceId': 'trace-abc'
        },
        'device': {'deviceModel': 'iPhone 14', 'installId': 'inst-8'},
        'user': {'id': 'user-44', 'email': 'bob@example.com'},
      }),
      ev('error', {
        'message': 'other failure',
        'level': 'error',
        'stackTrace': 'TraceOnly frame',
        'user': {'id': 'user-45', 'name': 'Carol'}
      }),
    ]);

    final out = <String, Object?>{};
    for (final q in [
      'boom',
      'user-42',
      'sess-9',
      'inst-7',
      '/api/pay',
      'trace-abc',
      'pixel',
      'alice@',
      'Alice Smith',
      'StackFrame',
      'deepframe',
      'TraceOnly',
      'Carol',
      'example',
      'zzznomatch'
    ]) {
      final events =
          await store.listEvents('s', q: q, window: TimeWindow.lastDays(7));
      final issues =
          await store.listIssues('s', q: q, window: TimeWindow.lastDays(7));
      final users =
          await analytics.listUsers('s', q: q, window: TimeWindow.lastDays(7));
      final devices = await analytics.listDevices('s',
          q: q, window: TimeWindow.lastDays(7));
      out[q] = {
        'events': [
          for (final e in events['events'] as List) (e as Map)['message']
        ],
        'issues': [for (final e in issues) e['title']],
        'users': [for (final e in users) e['userId']],
        'devices': [for (final e in devices) e['installId']],
      };
    }
    final expected = jsonDecode(
            File('test/db/fixtures/search_snapshot.json').readAsStringSync())
        as Map<String, dynamic>;
    void differs(String q, String list, List<String> now) =>
        (expected[q] as Map)[list] = now;
    // Event/issue search now reads the narrow search_text document:
    // message, ids, and route. Bodies, PII, device, stack, and trace id drop out.
    // Hashed identity (the default) also keeps email/name out of user_stats.
    differs('inst-7', 'events', ['boom at checkout']);
    differs('inst-7', 'issues', ['main.dart: boom at checkout']);
    differs('pixel', 'events', []);
    differs('pixel', 'issues', []);
    differs('alice@', 'events', []);
    differs('alice@', 'issues', []);
    differs('alice@', 'users', []);
    differs('alice@', 'devices', []);
    differs('Alice Smith', 'events', []);
    differs('Alice Smith', 'issues', []);
    differs('Alice Smith', 'users', []);
    differs('Alice Smith', 'devices', []);
    differs('Carol', 'events', []);
    differs('Carol', 'issues', []);
    differs('Carol', 'users', []);
    differs('example', 'events', []);
    differs('example', 'issues', []);
    differs('example', 'users', []);
    differs('example', 'devices', []);
    differs('trace-abc', 'events', []);
    differs('trace-abc', 'issues', []);
    differs('StackFrame', 'events', []);
    differs('StackFrame', 'issues', []);
    differs('TraceOnly', 'events', []);
    differs('TraceOnly', 'issues', []);
    differs('deepframe', 'events', []);
    differs('deepframe', 'issues', []);
    expect(jsonDecode(jsonEncode(out)), expected);

    for (final (table, index) in [
      ('events', 'events_search_text_trgm'),
      ('issues', 'issues_title_trgm'),
      ('user_stats', 'user_stats_search_trgm'),
      ('device_stats', 'device_stats_search_trgm'),
    ]) {
      final text = switch (table) {
        'events' => sqlEventSearchText(),
        'issues' => 'title',
        'user_stats' => sqlUserStatsSearchText(table),
        _ => sqlDeviceStatsSearchText(table),
      };
      final plan = await db.pool.runTx((tx) async {
        await tx.execute('SET LOCAL enable_seqscan = off');
        final rows = await tx.execute(
          Sql.named(
              'EXPLAIN SELECT 1 FROM $table WHERE ${sqlSearchMatch(text)}'),
          parameters: {'q': 'zzznomatch'},
        );
        return rows.map((r) => r[0]).join('\n');
      });
      expect(plan, contains(index), reason: '$table search must use $index');
    }
  });

  test(
      'search queries run under a statement timeout that maps to SearchTimeoutException',
      () async {
    expect(
        await db.search('abc',
            (s) async => (await s.execute('SHOW statement_timeout')).first[0]),
        '5s');
    await expectLater(
      db.search('abc', (s) async {
        await s.execute("SET LOCAL statement_timeout = '50ms'");
        return s.execute('SELECT pg_sleep(1)');
      }),
      throwsA(isA<SearchTimeoutException>()),
    );
  });

  test('session id prefix search uses app_sessions and stays project scoped',
      () async {
    final conn = await db.connect();
    await conn.execute(
        "INSERT INTO projects (id, name, slug) VALUES ('sp', 'sp', 'sp'), ('other', 'other', 'other')");
    final now = DateTime.now().toUtc();
    const sid = 'a1b2c3d4-bbbb-4ccc-8ddd-eeeeeeeeeee1';
    await conn.execute(
      Sql.named('''
        INSERT INTO app_sessions (id, project_id, started_at, last_seen_at)
        VALUES (@id, 'sp', @at, @at), ('bbbbbbbb-bbbb-4ccc-8ddd-eeeeeeeeeee2', 'other', @at, @at)
      '''),
      parameters: {'id': sid, 'at': now.subtract(const Duration(hours: 2))},
    );
    await store.ingestBatch(
        projectId: 'sp',
        keyId: 'k',
        enrichment: const {},
        events: [
          IngestEvent(type: 'log', timestamp: now.toIso8601String(), payload: {
            'sessionId': sid,
            'message': 'session scoped',
            'level': 'info',
          }),
        ]);
    await store.ingestBatch(
        projectId: 'other',
        keyId: 'k',
        enrichment: const {},
        events: [
          IngestEvent(type: 'log', timestamp: now.toIso8601String(), payload: {
            'sessionId': 'bbbbbbbb-bbbb-4ccc-8ddd-eeeeeeeeeee2',
            'message': 'other project',
            'level': 'info',
          }),
        ]);

    final prefix = await store.listEvents('sp',
        q: sid.substring(0, 8), window: TimeWindow.lastDays(1), view: 'all');
    expect((prefix['events'] as List).map((e) => (e as Map)['message']),
        contains('session scoped'));

    final full = await store.listEvents('sp',
        q: sid, window: TimeWindow.lastDays(1), view: 'all');
    expect((full['events'] as List), isNotEmpty);

    final isolated = await store.listEvents('sp',
        q: 'bbbbbbbb', window: TimeWindow.lastDays(1), view: 'all');
    expect(
        (isolated['events'] as List)
            .where((e) => (e as Map)['message'] == 'other project'),
        isEmpty);

    final unknown = await store.listEvents('sp',
        q: 'ffff1111', window: TimeWindow.lastDays(1), view: 'all');
    expect(unknown['events'], isA<List>());

    final text = await store.listEvents('sp',
        q: 'session scoped', window: TimeWindow.lastDays(1), view: 'all');
    expect((text['events'] as List).map((e) => (e as Map)['message']),
        contains('session scoped'));
  });
}
