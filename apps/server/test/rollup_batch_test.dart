import 'package:postgres/postgres.dart';
import 'package:scout_server/util/rollup_batch.dart';
import 'package:test/test.dart';

void main() {
  const sql = '''
        INSERT INTO user_daily_stats (project_id, user_id, date, event_count, error_count, crash_count)
        VALUES (@pid, @uid, @day::date, @n, @err, @crash)
        ON CONFLICT (project_id, user_id, date) DO UPDATE SET
          event_count = user_daily_stats.event_count + EXCLUDED.event_count
      ''';

  test('unnestInsert rewrites a multi-row VALUES upsert', () {
    final many = unnestInsert(sql, [
      {'pid': 'p', 'uid': 'u1', 'day': '2026-12-14', 'n': 2, 'err': 1, 'crash': 0},
      {'pid': 'p', 'uid': 'u2', 'day': '2026-12-14', 'n': 1, 'err': 0, 'crash': 0},
    ]);
    expect(many, isNotNull);
    expect(many!.sql, contains('FROM unnest('));
    expect(many.sql, contains('::date'));
    expect(many.sql, contains('ON CONFLICT (project_id, user_id, date)'));
    expect(many.params['u1'], isA<TypedValue>());
    expect((many.params['u1'] as TypedValue).value, ['u1', 'u2']);
    expect((many.params['u3'] as TypedValue).value, [2, 1]);
  });

  test('unnestInsert leaves a single row on the original statement', () {
    expect(
      unnestInsert(sql, [
        {'pid': 'p', 'uid': 'u1', 'day': '2026-12-14', 'n': 1, 'err': 0, 'crash': 0},
      ]),
      isNull,
    );
  });
}
