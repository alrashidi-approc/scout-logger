import 'dart:math';

class WilsonInterval {
  const WilsonInterval({required this.low, required this.high});
  final double low;
  final double high;
}

class HourBaseline {
  const HourBaseline({required this.median, required this.mad, required this.fallback});
  final double median;
  final double mad;
  final bool fallback;
}

double poissonTail(int k, num lambda) {
  if (k <= 0) return 1;
  if (lambda <= 0) return 0;
  if (lambda > 80 || k > 80) {
    final z = (k - 0.5 - lambda) / sqrt(lambda);
    return (1 - _phi(z)).clamp(0, 1);
  }
  var term = exp(-lambda);
  var cdf = term;
  for (var i = 1; i < k; i++) {
    term *= lambda / i;
    cdf += term;
  }
  return (1 - cdf).clamp(0, 1);
}

WilsonInterval wilsonInterval(int successes, int n, {double z = 1.96}) {
  if (n <= 0) return const WilsonInterval(low: 0, high: 1);
  final phat = successes / n;
  final z2 = z * z;
  final denom = 1 + z2 / n;
  final center = phat + z2 / (2 * n);
  final margin = z * sqrt((phat * (1 - phat) + z2 / (4 * n)) / n);
  return WilsonInterval(
    low: ((center - margin) / denom).clamp(0, 1),
    high: ((center + margin) / denom).clamp(0, 1),
  );
}

double twoProportionP({
  required int successA,
  required int nA,
  required int successB,
  required int nB,
}) {
  if (nA <= 0 || nB <= 0) return 1;
  final pA = successA / nA;
  final pB = successB / nB;
  final p = (successA + successB) / (nA + nB);
  final se = sqrt(p * (1 - p) * (1 / nA + 1 / nB));
  if (se == 0) return pA == pB ? 1 : 0;
  final z = (pA - pB).abs() / se;
  return (2 * (1 - _phi(z))).clamp(0, 1);
}

HourBaseline hourOfWeekBaseline(List<({DateTime at, double value})> samples, DateTime at) {
  final slot = at.toUtc().weekday * 24 + at.toUtc().hour;
  final same = [
    for (final s in samples)
      if (s.at.toUtc() != at.toUtc() && s.at.toUtc().weekday * 24 + s.at.toUtc().hour == slot) s.value,
  ];
  if (same.length >= 3) {
    return HourBaseline(median: _median(same), mad: _mad(same), fallback: false);
  }
  final all = [for (final s in samples) s.value];
  if (all.isEmpty) return const HourBaseline(median: 0, mad: 0, fallback: true);
  return HourBaseline(median: _median(all), mad: _mad(all), fallback: true);
}

double _median(List<double> values) {
  final s = [...values]..sort();
  final m = s.length ~/ 2;
  return s.length.isOdd ? s[m] : (s[m - 1] + s[m]) / 2;
}

double _mad(List<double> values) {
  final med = _median(values);
  return _median([for (final v in values) (v - med).abs()]);
}

double _phi(double z) {
  return 0.5 * (1 + _erf(z / sqrt(2)));
}

double _erf(double x) {
  final sign = x < 0 ? -1.0 : 1.0;
  final a = x.abs();
  const p = 0.3275911;
  final t = 1 / (1 + p * a);
  final y = 1 - (((((1.061405429 * t - 1.453152027) * t) + 1.421413741) * t - 0.284496736) * t + 0.254829592) * t * exp(-a * a);
  return sign * y;
}
