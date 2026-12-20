import 'dart:math';

import 'session_outcome.dart';

class SessionSample {
  const SessionSample({
    required this.tokens,
    required this.outcome,
    required this.day,
    this.weight = 1,
  });

  final List<String> tokens;
  final SessionOutcome outcome;
  final String day;
  final double weight;
}

class MinedCandidate {
  const MinedCandidate({
    required this.key,
    required this.support,
    required this.confidence,
    required this.lift,
    required this.q,
    required this.excess,
    required this.n,
    required this.bad,
    required this.days,
  });

  final String key;
  final double support;
  final double confidence;
  final double lift;
  final double q;
  final double excess;
  final int n;
  final int bad;
  final int days;
}

double fisherExact({required int a, required int b, required int c, required int d}) {
  final n = a + b + c + d;
  if (n == 0) return 1;
  final row1 = a + b;
  final col1 = a + c;
  final lo = max(0, col1 - (c + d));
  final hi = min(row1, col1);
  final observed = _hyper(a, row1, col1, n);
  var p = 0.0;
  for (var k = lo; k <= hi; k++) {
    final pk = _hyper(k, row1, col1, n);
    if (pk <= observed + 1e-12) p += pk;
  }
  return p.clamp(0, 1);
}

List<double> benjaminiHochberg(List<double> pValues) {
  final m = pValues.length;
  if (m == 0) return const [];
  final order = [for (var i = 0; i < m; i++) i]..sort((i, j) => pValues[i].compareTo(pValues[j]));
  final q = List<double>.filled(m, 1);
  var minQ = 1.0;
  for (var rank = m; rank >= 1; rank--) {
    final i = order[rank - 1];
    minQ = min(minQ, pValues[i] * m / rank);
    q[i] = minQ.clamp(0, 1);
  }
  return q;
}

List<MinedCandidate> mineCandidates(List<SessionSample> sessions) {
  final usable = [for (final s in sessions) if (s.outcome != SessionOutcome.neutral) s];
  if (usable.isEmpty) return const [];
  final badTotal = usable.where((s) => s.outcome == SessionOutcome.bad).fold<double>(0, (n, s) => n + s.weight);
  final all = usable.fold<double>(0, (n, s) => n + s.weight);
  if (all <= 0 || badTotal <= 0) return const [];
  final overall = badTotal / all;

  final keys = <String>{};
  for (final s in usable) {
    keys.addAll(s.tokens);
  }

  final singles = <_Counted>[];
  for (final key in keys) {
    singles.add(_count(usable, (s) => s.tokens.contains(key), key, overall, badTotal));
  }

  final pairKeys = <String>{};
  for (final s in usable) {
    for (var i = 0; i < s.tokens.length; i++) {
      for (var j = i + 1; j < s.tokens.length; j++) {
        pairKeys.add('${s.tokens[i]} >> ${s.tokens[j]}');
      }
    }
  }
  final pairs = <_Counted>[
    for (final key in pairKeys)
      _count(usable, (s) {
        final parts = key.split(' >> ');
        final ia = s.tokens.indexOf(parts[0]);
        final ib = s.tokens.indexOf(parts[1]);
        return ia >= 0 && ib > ia;
      }, key, overall, badTotal),
  ];

  final tested = [...singles, ...pairs].where((c) => c.n >= 20 && c.bad >= 10 && c.lift >= 2 && c.days >= 3).toList();
  if (tested.isEmpty) return const [];
  final qs = benjaminiHochberg([for (final c in tested) c.p]);
  final kept = <MinedCandidate>[];
  for (var i = 0; i < tested.length; i++) {
    if (qs[i] > 0.01) continue;
    kept.add(tested[i].toCandidate(qs[i]));
  }

  final singleLift = {
    for (final c in kept)
      if (!c.key.contains(' >> ')) c.key: c.lift,
  };
  kept.removeWhere((c) {
    if (!c.key.contains(' >> ')) return false;
    final parts = c.key.split(' >> ');
    final best = max(singleLift[parts[0]] ?? 0, singleLift[parts[1]] ?? 0);
    return best > 0 && c.lift <= 1.1 * best;
  });
  kept.sort((a, b) => b.excess.compareTo(a.excess));
  return kept;
}

class _Counted {
  _Counted({
    required this.key,
    required this.n,
    required this.bad,
    required this.days,
    required this.support,
    required this.confidence,
    required this.lift,
    required this.excess,
    required this.p,
  });

  final String key;
  final int n;
  final int bad;
  final int days;
  final double support;
  final double confidence;
  final double lift;
  final double excess;
  final double p;

  MinedCandidate toCandidate(double q) => MinedCandidate(
        key: key,
        support: support,
        confidence: confidence,
        lift: lift,
        q: q,
        excess: excess,
        n: n,
        bad: bad,
        days: days,
      );
}

_Counted _count(
  List<SessionSample> sessions,
  bool Function(SessionSample) has,
  String key,
  double overall,
  double badTotal,
) {
  var n = 0.0;
  var bad = 0.0;
  var nNot = 0.0;
  var badNot = 0.0;
  final days = <String>{};
  for (final s in sessions) {
    if (has(s)) {
      n += s.weight;
      if (s.outcome == SessionOutcome.bad) bad += s.weight;
      days.add(s.day);
    } else {
      nNot += s.weight;
      if (s.outcome == SessionOutcome.bad) badNot += s.weight;
    }
  }
  final confidence = n == 0 ? 0.0 : bad / n;
  final lift = overall == 0 ? 0.0 : confidence / overall;
  final support = badTotal == 0 ? 0.0 : bad / badTotal;
  final a = bad.round();
  final b = (n - bad).round();
  final c = badNot.round();
  final d = (nNot - badNot).round();
  final allCells = a >= 5 && b >= 5 && c >= 5 && d >= 5;
  final p = allCells ? _chiSquareP(a, b, c, d) : fisherExact(a: a, b: b, c: c, d: d);
  return _Counted(
    key: key,
    n: n.round(),
    bad: bad.round(),
    days: days.length,
    support: support,
    confidence: confidence,
    lift: lift,
    excess: bad - n * overall,
    p: p,
  );
}

double _hyper(int k, int row1, int col1, int n) {
  return exp(_logChoose(col1, k) + _logChoose(n - col1, row1 - k) - _logChoose(n, row1));
}

double _logChoose(int n, int k) {
  if (k < 0 || k > n) return double.negativeInfinity;
  var s = 0.0;
  for (var i = 1; i <= k; i++) {
    s += log(n - k + i) - log(i);
  }
  return s;
}

double _chiSquareP(int a, int b, int c, int d) {
  final n = a + b + c + d;
  if (n == 0) return 1;
  final row1 = a + b;
  final row2 = c + d;
  final col1 = a + c;
  final col2 = b + d;
  double e(int r, int col) => r * col / n;
  var chi = 0.0;
  for (final cell in [
    (a, e(row1, col1)),
    (b, e(row1, col2)),
    (c, e(row2, col1)),
    (d, e(row2, col2)),
  ]) {
    if (cell.$2 == 0) continue;
    final diff = cell.$1 - cell.$2;
    chi += diff * diff / cell.$2;
  }
  // Survival of chi-square with 1 df via erfc approximation.
  return _erfc(sqrt(chi / 2)).clamp(0, 1);
}

double _erfc(double x) {
  final z = x.abs();
  final t = 1 / (1 + 0.5 * z);
  final ans = t *
      exp(-z * z - 1.26551223 +
          t *
              (1.00002368 +
                  t *
                      (0.37409196 +
                          t *
                              (0.09678418 +
                                  t *
                                      (-0.18628806 +
                                          t *
                                              (0.27886807 +
                                                  t *
                                                      (-1.13520398 +
                                                          t * (1.48851587 + t * (-0.82215223 + t * 0.17087277)))))))));
  return x >= 0 ? ans : 2 - ans;
}
