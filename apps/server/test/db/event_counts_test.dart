@Tags(['db'])
library;

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';
import 'package:scout_server/store/analytics_store.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:scout_server/util/dates.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();
  final store = ScoutStore(db);
  final analytics = AnalyticsStore(db);
  final now = DateTime.now().toUtc();
  const day = Duration(days: 1);

  IngestEvent at(String type, Duration ago, Map<String, dynamic> payload) => IngestEvent(
        type: type,
        timestamp: now.subtract(ago).toIso8601String(),
        payload: {'environment': 'production', ...payload},
      );

  var seq = 0;
  Future<String> project() async {
    final p = await store.createProject(name: 'counts-${now.microsecondsSinceEpoch}-${seq++}', publicUrl: 'http://localhost:8080');
    final id = p['id'] as String;
    await store.updateProjectSettings(id, {
      'retention': {'enabled': true, 'routineDays': 14, 'errorDays': 45},
    });
    return id;
  }

  test('14d/45d retention keeps project list and overview totals equal for the same window', () async {
    final pid = await project();
    await store.ingestBatch(projectId: pid, keyId: 'k', enrichment: const {}, events: [
      at('error', Duration.zero, {'message': 'today', 'level': 'error'}),
      at('log', day * 10, {'level': 'info', 'message': 'routine kept'}),
      at('log', day * 20, {'level': 'info', 'message': 'routine expired'}),
      at('error', day * 20, {'message': 'error kept', 'level': 'error'}),
      at('error', day * 50, {'message': 'error expired', 'level': 'error'}),
    ]);
    await store.purgeExpiredEvents(pid, retention: const ProjectRetentionConfig(routineDays: 14, errorDays: 45));

    final stored = (await (await db.connect()).execute(
      Sql.named('SELECT count(*)::int FROM events WHERE project_id = @pid AND NOT is_heartbeat'),
      parameters: {'pid': pid},
    ))
        .first[0] as int;
    final w30 = TimeWindow.lastDays(30);
    final overview = await store.projectOverview(pid, window: w30);
    final listed = (await store.listProjects(admin: true, window: w30)).firstWhere((p) => p['id'] == pid);
    final row = await store.fetchProjectById(pid);

    expect(listed['eventCount'], overview['eventsToday']);
    expect(row!['eventCount'], isNot(stored), reason: 'received totals keep purged days in daily_stats');
    // storedEventCount is estimated from daily_stats + retention (no events COUNT(*)).
    expect(row['storedEventCount'], stored);
    expect(listed['storedEventCount'], stored);
    expect(row['retentionRoutineDays'], 14);
    expect(row['retentionErrorDays'], 45);

    final stats = await analytics.projectStats(pid, window: w30);
    expect(stats['events'], overview['eventsToday']);
  });

  test('30 day insights expose peak hour from hourly rollups', () async {
    final pid = await project();
    await store.ingestBatch(projectId: pid, keyId: 'k', enrichment: const {}, events: [
      at('error', const Duration(hours: 2), {'message': 'peak', 'level': 'error'}),
    ]);
    final dayInsights = await analytics.dashboardInsights(pid, window: TimeWindow.lastDays(1));
    expect(dayInsights['peakHour'], isNotNull);
    expect(dayInsights['peakHourAvailable'], isTrue);

    final month = await analytics.dashboardInsights(pid, window: TimeWindow.lastDays(30));
    expect(month['peakHour'], isNotNull);
    expect(month['peakHourAvailable'], isTrue);
    expect(month['hourlyActivity'], isNotEmpty);
  });
}
