@Tags(['db'])
library;

import 'package:postgres/postgres.dart';
import 'package:scout_server/patterns/journey_runner.dart';
import 'package:scout_server/store/analytics_store.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:scout_server/store/screen_store.dart';
import 'package:test/test.dart';

import 'test_db.dart';

List<String> _copied(dynamic raw) =>
    raw is List ? [for (final v in raw) v.toString()] : const <String>[];

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();
  final store = ScoutStore(db);
  final analytics = AnalyticsStore(db);
  final screens = ScreenStore(db);
  const pid = 'pg-compat';

  setUpAll(() async {
    final conn = await db.connect();
    await conn.execute(
      "INSERT INTO projects (id, name, slug) VALUES ('$pid', '$pid', '$pid')",
    );
    await conn.execute(Sql.named('''
      INSERT INTO app_sessions (id, project_id, started_at, last_seen_at, route_trail, friction_kinds, friction_stale, friction_threshold_ms, friction_detector_version)
      VALUES
        ('populated', @pid, now(), now(), ARRAY['/login', '/home'], ARRAY['nav_loop'], false, 3000, 4),
        ('empty', @pid, now(), now(), ARRAY[]::text[], ARRAY[]::text[], false, 3000, 4),
        ('sql-null', @pid, now(), now(), NULL, ARRAY[]::text[], false, 3000, 4),
        ('with-null', @pid, now(), now(), ARRAY['/login', NULL]::text[], ARRAY['nav_loop', NULL]::text[], false, 3000, 4)
    '''), parameters: {'pid': pid});
    await conn.execute(Sql.named('''
      INSERT INTO issues (id, project_id, fingerprint, type, title, first_seen_at, last_seen_at, event_count, priority_reasons)
      VALUES
        ('iss-pop', @pid, 'iss-pop', 'error', 'populated', now(), now(), 1, ARRAY['spike', 'users']),
        ('iss-empty', @pid, 'iss-empty', 'error', 'empty', now(), now(), 1, ARRAY[]::text[])
    '''), parameters: {'pid': pid});
    await conn.execute(Sql.named('''
      INSERT INTO project_screens (project_id, canonical_key, display_name, sources)
      VALUES
        (@pid, '/login', 'Login', ARRAY['route', 'nav']),
        (@pid, '/empty', 'Empty', ARRAY[]::text[])
    '''), parameters: {'pid': pid});
    await conn.execute(Sql.named('''
      INSERT INTO project_flows (project_id, flow_id, path, support, sessions, completion_screens)
      VALUES
        (@pid, 'onboard', ARRAY['/login', '/home'], 0.8, 4, ARRAY['/home']),
        (@pid, 'empty', ARRAY[]::text[], 0.1, 1, ARRAY[]::text[])
    '''), parameters: {'pid': pid});
  });

  test('raw TEXT[] reads cover populated, empty, SQL NULL, and NULL elements', () async {
    final rows = await (await db.connect()).execute(
      Sql.named('SELECT id, route_trail, friction_kinds FROM app_sessions WHERE project_id = @pid ORDER BY id'),
      parameters: {'pid': pid},
    );
    final byId = {for (final r in rows) r[0] as String: r};
    expect(_copied(byId['populated']![1]), ['/login', '/home']);
    expect(_copied(byId['empty']![1]), isEmpty);
    expect(byId['sql-null']![1], isNull);
    expect(byId['with-null']![1], isA<List>());
    expect(_copied(byId['with-null']![1]), ['/login', 'null']);
    expect(_copied(byId['populated']![2]), ['nav_loop']);
    expect(_copied(byId['with-null']![2]), ['nav_loop', 'null']);
  });

  test('session, screen, issue, and flow stores copy array columns', () async {
    final funnel = await analytics.funnel(pid, ['/login', '/home']);
    expect(funnel['totalSessions'], greaterThanOrEqualTo(1));
    expect((funnel['steps'] as List).first['sessions'], greaterThanOrEqualTo(1));

    final listed = await screens.list(pid);
    final catalog = {
      for (final s in listed['screens'] as List) s['canonicalKey'] as String: s,
    };
    expect(catalog['/login']!['sources'], ['route', 'nav']);
    expect(catalog['/empty']!['sources'], isEmpty);

    final issues = {
      for (final i in await store.listIssues(pid, lite: true)) i['id'] as String: i,
    };
    expect(issues['iss-pop']!['priorityReasons'], ['spike', 'users']);
    expect(issues['iss-empty']!['priorityReasons'], isEmpty);

    final summary = await analytics.frictionSummary(pid);
    final kinds = {
      for (final s in summary['sessions'] as List) s['id'] as String: s['kinds'],
    };
    expect(kinds['populated'], contains('nav_loop'));

    await JourneyRunner(db, patterns: const []).runBatch(
      projectId: pid,
      eventsById: {
        'populated': [
          {
            'type': 'log',
            'occurredAt': DateTime.now().toUtc().toIso8601String(),
            'payload': {
              'message': 'nav',
              'screen': {'currentRoute': '/home'},
            },
          },
        ],
      },
      endedById: const {'populated': null},
      slowThresholdMs: 3000,
    );
    final after = await screens.list(pid);
    expect(
      [for (final s in after['screens'] as List) s['canonicalKey']],
      contains('/home'),
    );

    final flows = await (await db.connect()).execute(
      Sql.named('SELECT flow_id, path, completion_screens FROM project_flows WHERE project_id = @pid ORDER BY flow_id'),
      parameters: {'pid': pid},
    );
    expect(_copied(flows.firstWhere((r) => r[0] == 'onboard')[1]), ['/login', '/home']);
    expect(_copied(flows.firstWhere((r) => r[0] == 'onboard')[2]), ['/home']);
    expect(_copied(flows.firstWhere((r) => r[0] == 'empty')[1]), isEmpty);
  });
}
