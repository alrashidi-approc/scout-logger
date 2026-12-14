@Tags(['db'])
library;

import 'package:postgres/postgres.dart';
import 'package:scout_server/store/analytics_store.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();
  final store = ScoutStore(db);
  final analytics = AnalyticsStore(db);
  const pid = 'signal';

  Future<void> issue(String id, {String status = 'open', String? noise, List<String> reasons = const []}) async {
    await (await db.connect()).execute(
      Sql.named('''
        INSERT INTO issues (id, project_id, fingerprint, type, title, status, first_seen_at, last_seen_at, event_count, noise_reason, priority_reasons)
        VALUES (@id, @pid, @id, 'error', @id, @status, now(), now(), 3, @noise, @reasons)
      '''),
      parameters: {'id': id, 'pid': pid, 'status': status, 'noise': noise, 'reasons': reasons},
    );
  }

  setUpAll(() async {
    await (await db.connect()).execute("INSERT INTO projects (id, name, slug, settings) VALUES ('$pid', '$pid', '$pid', '{\"sdk\":{\"networkLogScope\":\"errorsAndSlow\"}}'::jsonb)");
    await issue('real');
    await issue('noisy', noise: 'single_user');
    await issue('loop', noise: 'device_loop');
    await issue('expected', reasons: ['expected']);
    await issue('ignored', status: 'ignored');
  });

  test('Signal hides noise, device loops, expected, and ignored issues', () async {
    final titles = (await store.listIssues(pid, lite: true, hideNoise: true)).map((i) => i['title']).toSet();
    expect(titles, {'real'});
    final all = (await store.listIssues(pid, lite: true, hideNoise: false)).map((i) => i['title']).toSet();
    expect(all, containsAll(['real', 'noisy', 'loop', 'expected', 'ignored']));
  });

  test('overview signal totals and known bucket follow the same categories', () async {
    final signal = await store.projectOverview(pid, hideNoise: true);
    expect(signal['openIssues'], 1);
    expect(signal['knownIssues'], 4);
    expect(signal['networkLogScope'], 'errorsAndSlow');

    final all = await store.projectOverview(pid, hideNoise: false);
    expect(all['openIssues'], 4);

    final stats = await analytics.projectStats(pid, hideNoise: true);
    expect(stats['openIssues'], 1);
    expect(stats['knownIssues'], 4);
    expect(stats['networkLogScope'], 'errorsAndSlow');
  });
}
