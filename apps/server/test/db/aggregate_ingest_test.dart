@Tags(['db'])
library;

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';
import 'package:scout_server/detectors/backtest.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();
  final store = ScoutStore(db);

  test('aggregate events land in rollup_route_hour and skip raw events', () async {
    await (await db.connect()).execute(
      "INSERT INTO projects (id, name, slug) VALUES ('agg', 'agg', 'agg')",
    );
    final result = await store.ingestBatch(
      projectId: 'agg',
      keyId: 'k',
      enrichment: {'receivedAt': DateTime.utc(2026, 12, 14, 9).toIso8601String()},
      events: [
        IngestEvent(
          type: 'aggregate',
          timestamp: DateTime.utc(2026, 12, 14, 9).toIso8601String(),
          payload: {
            'routes': [
              {
                'method': 'GET',
                'route': '/orders',
                'calls': 4,
                'errors': 1,
                'success': 3,
                'expected': 0,
                'latLt100': 2,
                'latLt300': 1,
                'latLt1000': 0,
                'latLt3000': 1,
                'latGte3000': 0,
                'durationSumMs': 900,
                'durationCount': 4,
              },
            ],
          },
        ),
      ],
    );
    expect(result['accepted'], 1);
    final rollup = (await (await db.connect()).execute(
      "SELECT calls, errors, success, duration_sum_ms FROM rollup_route_hour WHERE project_id = 'agg' AND route = '/orders'",
    )).first;
    expect(rollup[0], 4);
    expect(rollup[1], 1);
    expect(rollup[2], 3);
    expect(rollup[3], 900);
    final events = (await (await db.connect()).execute("SELECT COUNT(*)::int FROM events WHERE project_id = 'agg'")).first[0];
    expect(events, 0);
  });

  test('loadRollupHours includes client aggregate calls in the hour volume', () async {
    await (await db.connect()).execute(
      "INSERT INTO projects (id, name, slug) VALUES ('agg2', 'agg2', 'agg2')",
    );
    final at = DateTime.utc(2026, 12, 14, 11);
    await store.ingestBatch(
      projectId: 'agg2',
      keyId: 'k',
      enrichment: {'receivedAt': at.toIso8601String()},
      events: [
        IngestEvent(
          type: 'network',
          timestamp: at.toIso8601String(),
          payload: {
            'environment': 'production',
            'network': {'method': 'GET', 'url': 'https://api.test/orders', 'statusCode': 500, 'durationMs': 200},
          },
        ),
        IngestEvent(
          type: 'aggregate',
          timestamp: at.toIso8601String(),
          payload: {
            'routes': [
              {'method': 'GET', 'route': '/orders', 'calls': 40, 'errors': 0, 'success': 40},
            ],
          },
        ),
      ],
    );
    final hours = await loadRollupHours(db, 'agg2');
    expect(hours, isNotEmpty);
    expect(hours.single.events, 1);
    expect(hours.single.networkTotal, 1);
    expect(hours.single.routeCalls, 41);
    expect(hours.single.volume, 41);
  });
}
