import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:scout_dashboard/services/period_state.dart';
import 'package:scout_dashboard/utils/date_range.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    // Reset singleton via setPeriod after empty load.
    await PeriodState.instance.load();
    await PeriodState.instance.setPeriod(PeriodState.defaultPeriod);
  });

  test('defaults to 24h', () {
    expect(PeriodState.instance.period, const PeriodFilter.days(1));
  });

  test('resolve prefers URL over saved state', () async {
    await PeriodState.instance.setPeriod(const PeriodFilter.days(30));
    expect(PeriodState.instance.resolve({'days': '7'}), const PeriodFilter.days(7));
    expect(PeriodState.instance.resolve({}), const PeriodFilter.days(30));
  });

  test('persists across load', () async {
    await PeriodState.instance.setPeriod(const PeriodFilter.days(14));
    await PeriodState.instance.load();
    expect(PeriodState.instance.period, const PeriodFilter.days(14));
  });

  test('replaceInQuery keeps unrelated params and from/to', () {
    final q = PeriodFilter.replaceInQuery(
      {'days': '7', 'noise': 'hide', 'q': 'x'},
      PeriodFilter.range(DateTime(2026, 1, 1), DateTime(2026, 1, 10)),
    );
    expect(q.containsKey('days'), isFalse);
    expect(q['from'], '2026-01-01');
    expect(q['to'], '2026-01-10');
    expect(q['noise'], 'hide');
    expect(q['q'], 'x');
  });
}
