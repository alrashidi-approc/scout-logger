import 'package:scout_server/detectors/stats.dart';
import 'package:test/test.dart';

void main() {
  test('Poisson tail is near 1 for typical counts and small for spikes', () {
    expect(poissonTail(3, 3), closeTo(0.5768, 0.01));
    expect(poissonTail(20, 3), lessThan(0.001));
    expect(poissonTail(0, 0), 1);
    expect(poissonTail(3000, 1600), lessThan(0.001));
  });

  test('Wilson interval stays inside 0..1 and shrinks with n', () {
    final small = wilsonInterval(8, 10);
    final large = wilsonInterval(80, 100);
    expect(small.low, greaterThanOrEqualTo(0));
    expect(small.high, lessThanOrEqualTo(1));
    expect(large.high - large.low, lessThan(small.high - small.low));
    expect(wilsonInterval(0, 0).low, 0);
  });

  test('two-proportion test flags a real rate rise', () {
    expect(twoProportionP(successA: 10, nA: 100, successB: 12, nB: 100), greaterThan(0.05));
    expect(twoProportionP(successA: 10, nA: 200, successB: 40, nB: 200), lessThan(0.01));
  });

  test('hour-of-week median MAD uses same slot and falls back when sparse', () {
    final hours = [
      for (var w = 0; w < 6; w++)
        (at: DateTime.utc(2026, 11, 2 + 7 * w, 10), value: 100.0 + w),
      (at: DateTime.utc(2026, 12, 14, 10), value: 400.0),
    ];
    final base = hourOfWeekBaseline(hours, DateTime.utc(2026, 12, 14, 10));
    expect(base.median, closeTo(102.5, 0.1));
    expect(base.mad, greaterThan(0));
    expect(base.fallback, isFalse);

    final sparse = hourOfWeekBaseline(
      [(at: DateTime.utc(2026, 12, 14, 11), value: 12.0)],
      DateTime.utc(2026, 12, 14, 11),
    );
    expect(sparse.fallback, isTrue);
    expect(sparse.median, 12);
  });
}
