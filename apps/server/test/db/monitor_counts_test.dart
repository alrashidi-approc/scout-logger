@Tags(['db'])
library;

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:test/test.dart';

import 'test_db.dart';

/// Inline JSONB predicate reads used before the generated `is_error` column.
const _inlineError = '''
(
  type IN ('error', 'crash')
  OR (
    type = 'network'
    AND LOWER(COALESCE(NULLIF(payload->>'level', ''), 'error')) NOT IN ('info', 'success')
    AND COALESCE(NULLIF(payload->'network'->'readable'->>'operationalError', ''), 'true') <> 'false'
    AND COALESCE(NULLIF(payload->'network'->'readable'->>'faultKind', ''), '') <> 'expected'
    AND (
      NULLIF(payload->'network'->>'error', '') IS NOT NULL
      OR NULLIF(payload->'network'->>'statusCode', '') IS NULL
      OR NOT ((payload->'network'->>'statusCode') ~ '^[0-9]{1,9}\$' AND (payload->'network'->>'statusCode')::int < 400)
    )
  )
)''';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();
  final store = ScoutStore(db);
  const pid = 'monitor';
  final now = DateTime.now().toUtc();

  IngestEvent event(String type, int minutesAgo, Map<String, dynamic> payload, {String env = 'production'}) => IngestEvent(
        type: type,
        timestamp: now.subtract(Duration(minutes: minutesAgo)).toIso8601String(),
        payload: {
          'environment': env,
          'release': '1.0.0',
          'user': {'id': 'alice'},
          'device': {'installId': 'i1'},
          ...payload,
        },
      );

  setUpAll(() async {
    await (await db.connect()).execute("INSERT INTO projects (id, name, slug) VALUES ('$pid', '$pid', '$pid')");
    await store.ingestBatch(projectId: pid, keyId: 'k', enrichment: const {}, events: [
      event('error', 5, {'message': 'boom', 'level': 'error'}),
      event('crash', 6, {'message': 'crash'}),
      event('network', 7, {'network': {'statusCode': 500, 'url': 'https://api.x/a', 'method': 'GET'}}),
      event('network', 8, {'network': {'statusCode': 200, 'url': 'https://api.x/b', 'method': 'GET'}}),
      event('network', 9, {
        'network': {
          'statusCode': 401,
          'url': 'https://api.x/c',
          'method': 'GET',
          'readable': {'faultKind': 'expected'},
        },
      }),
      event('error', 5, {'message': 'staging', 'level': 'error'}, env: 'staging'),
      event('error', 40, {'message': 'older', 'level': 'error'}),
      event('log', 4, {'message': 'hi', 'level': 'info'}),
    ]);
  });

  Future<({int errors, int crashes})> inlineIncident({required int minutes, List<String>? environments}) async {
    final rows = await db.pool.execute(
      Sql.named('''
        SELECT
          COUNT(*) FILTER (WHERE $_inlineError)::int AS errors,
          COUNT(*) FILTER (WHERE type = 'crash')::int AS crashes
        FROM events e
        WHERE project_id = @pid
          AND occurred_at >= now() - (@mins::text || ' minutes')::interval
          ${environments == null ? '' : 'AND lower(environment) = ANY(@envs)'}
      '''),
      parameters: {
        'pid': pid,
        'mins': minutes,
        if (environments != null) 'envs': environments,
      },
    );
    final r = rows.first;
    return (errors: (r[0] as int?) ?? 0, crashes: (r[1] as int?) ?? 0);
  }

  Future<({List<int> errors, List<int> crashes})> inlineWindowed({
    required int windowMinutes,
    int lookback = 24,
    List<String>? environments,
  }) async {
    final total = windowMinutes * (lookback + 1);
    final rows = await db.pool.execute(
      Sql.named('''
        SELECT
          floor(extract(epoch from (now() - occurred_at)) / (@win * 60))::int AS bucket,
          COUNT(*) FILTER (WHERE $_inlineError)::int AS errors,
          COUNT(*) FILTER (WHERE type = 'crash')::int AS crashes
        FROM events e
        WHERE project_id = @pid
          AND occurred_at >= now() - (@total::text || ' minutes')::interval
          ${environments == null ? '' : 'AND lower(environment) = ANY(@envs)'}
        GROUP BY bucket
      '''),
      parameters: {
        'pid': pid,
        'win': windowMinutes,
        'total': total,
        if (environments != null) 'envs': environments,
      },
    );
    final errors = List<int>.filled(lookback + 1, 0);
    final crashes = List<int>.filled(lookback + 1, 0);
    for (final r in rows) {
      final bucket = (r[0] as int?) ?? -1;
      if (bucket < 0 || bucket > lookback) continue;
      errors[bucket] = (r[1] as int?) ?? 0;
      crashes[bucket] = (r[2] as int?) ?? 0;
    }
    return (errors: errors, crashes: crashes);
  }

  test('incidentCounts match the old inline error expression', () async {
    const envs = ['production'];
    final got = await store.incidentCounts(pid, minutes: 60, environments: envs);
    final want = await inlineIncident(minutes: 60, environments: envs);
    expect(got, want);
    expect(got.errors, greaterThan(0));
    expect(got.crashes, 1);
  });

  test('windowedCounts match the old inline error expression', () async {
    const envs = ['production'];
    final got = await store.windowedCounts(pid, windowMinutes: 15, lookback: 4, environments: envs);
    final want = await inlineWindowed(windowMinutes: 15, lookback: 4, environments: envs);
    expect(got.errors, want.errors);
    expect(got.crashes, want.crashes);
    expect(got.errors.fold<int>(0, (a, b) => a + b), greaterThan(0));
  });
}
