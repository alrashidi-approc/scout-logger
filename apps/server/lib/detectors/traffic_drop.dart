import 'detector.dart';
import 'stats.dart';

List<Detection> detectTrafficDrop(
  List<RollupHour> hours, {
  required DateTime now,
  required bool ingestHealthy,
  int expectedFloor = 200,
}) {
  if (!ingestHealthy) return const [];
  RollupHour? hourAt(DateTime at) {
    for (final h in hours) {
      if (h.receiveHour.toUtc() == at.toUtc()) return h;
    }
    return null;
  }

  final currentAt = DateTime.utc(now.year, now.month, now.day, now.hour);
  final prevAt = currentAt.subtract(const Duration(hours: 1));
  final current = hourAt(currentAt);
  final prev = hourAt(prevAt);
  if (current == null || prev == null) return const [];

  double expected(DateTime at) {
    final base = hourOfWeekBaseline([
      for (final h in hours) (at: h.receiveHour, value: h.events.toDouble()),
    ], at);
    return base.median;
  }

  final expNow = expected(currentAt);
  final expPrev = expected(prevAt);
  if (expNow < expectedFloor || expPrev < expectedFloor) return const [];
  if (current.events > expNow * 0.3 || prev.events > expPrev * 0.3) return const [];
  return [
    Detection(
      detector: 'traffic_drop',
      fingerprint: 'drop|${currentAt.toIso8601String()}',
      title: 'Traffic drop for 2 hours',
      severity: 'high',
      windowStart: prevAt,
      windowEnd: currentAt.add(const Duration(hours: 1)),
      payload: {
        'observed': current.events,
        'previous': prev.events,
        'expected': expNow,
      },
    ),
  ];
}
