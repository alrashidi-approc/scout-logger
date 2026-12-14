import 'detector.dart';
import 'stats.dart';

List<Detection> detectRateSpikes(
  List<RollupHour> hours, {
  required DateTime now,
  int minEvents = 100,
  Map<String, Map<String, int>> slices = const {},
}) {
  final byHour = {for (final h in hours) h.receiveHour.toUtc(): h};
  final current = byHour[DateTime.utc(now.year, now.month, now.day, now.hour)] ??
      hours.where((h) => !h.receiveHour.isAfter(now)).fold<RollupHour?>(null, (best, h) {
        if (best == null || h.receiveHour.isAfter(best.receiveHour)) return h;
        return best;
      });
  if (current == null) return const [];

  final hits = <Detection>[];
  void consider(String window, int events, int errors, int crashes, DateTime start) {
    if (events < minEvents) return;
    final errRate = errors / events;
    final crashRate = crashes / events;
    void spike(String metric, int count, double rate, double Function(RollupHour h) value) {
      final samples = [
        for (final h in hours) (at: h.receiveHour, value: h.volume == 0 ? 0.0 : value(h)),
      ];
      final base = hourOfWeekBaseline(samples, current.receiveHour);
      final poisson = poissonTail(count, (base.median * events).clamp(0.1, 1e9));
      final madHit = rate > base.median + 3 * (base.mad == 0 ? 0.01 : base.mad);
      if (!(poisson < 0.01 || madHit) || rate <= base.median) return;
      hits.add(Detection(
        detector: 'rate_spike',
        fingerprint: '$metric|$window|${current.receiveHour.toIso8601String()}',
        title: '${metric == 'crash' ? 'Crash' : 'Error'} rate spike ($window)',
        severity: crashRate > 0.02 ? 'high' : 'medium',
        windowStart: start,
        windowEnd: current.receiveHour.add(const Duration(hours: 1)),
        payload: {
          'metric': metric,
          'window': window,
          'errorRate': errRate,
          'crashRate': crashRate,
          'baseline': base.median,
          'events': events,
          'volume': events,
          if (_top(slices['release']) != null) 'localRelease': _top(slices['release']),
          if (_top(slices['os']) != null) 'localOs': _top(slices['os']),
          if (_top(slices['country']) != null) 'localCountry': _top(slices['country']),
          if (_top(slices['route']) != null) 'localRoute': _top(slices['route']),
        },
      ));
    }

    spike('error', errors, errRate, (h) => h.volume == 0 ? 0.0 : h.errors / h.volume);
    spike('crash', crashes, crashRate, (h) => h.volume == 0 ? 0.0 : h.crashes / h.volume);
  }

  consider('1h', current.volume, current.errors, current.crashes, current.receiveHour);
  var e6 = 0, err6 = 0, crash6 = 0;
  for (var i = 0; i < 6; i++) {
    final h = byHour[current.receiveHour.subtract(Duration(hours: i))];
    if (h == null) continue;
    e6 += h.volume;
    err6 += h.errors;
    crash6 += h.crashes;
  }
  consider('6h', e6, err6, crash6, current.receiveHour.subtract(const Duration(hours: 5)));
  return hits;
}

String? _top(Map<String, int>? counts) {
  if (counts == null || counts.isEmpty) return null;
  return counts.entries.reduce((a, b) => a.value >= b.value ? a : b).key;
}
