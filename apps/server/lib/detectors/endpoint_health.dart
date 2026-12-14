import 'detector.dart';

class RouteHourHealth {
  const RouteHourHealth({
    required this.method,
    required this.route,
    required this.hour,
    required this.calls,
    required this.errors,
    required this.p95Ms,
    required this.baselineP95Ms,
    required this.verdict,
  });

  final String method;
  final String route;
  final DateTime hour;
  final int calls;
  final int errors;
  final int p95Ms;
  final int baselineP95Ms;
  final String verdict;
}

int histogramP95({
  required int lt100,
  required int lt300,
  required int lt1000,
  required int lt3000,
  required int gte3000,
}) {
  final total = lt100 + lt300 + lt1000 + lt3000 + gte3000;
  if (total <= 0) return 0;
  final need = (total * 0.95).ceil();
  var seen = 0;
  for (final bucket in [(lt100, 100), (lt300, 300), (lt1000, 1000), (lt3000, 3000), (gte3000, 5000)]) {
    seen += bucket.$1;
    if (seen >= need) return bucket.$2;
  }
  return 5000;
}

List<Detection> detectEndpointHealth(List<RouteHourHealth> routes, {int minCalls = 50}) {
  final hits = <Detection>[];
  for (final r in routes) {
    if (r.calls < minCalls) continue;
    if (r.verdict != 'down') continue;
    final slow = r.baselineP95Ms > 0 && r.p95Ms >= r.baselineP95Ms * 2 && r.p95Ms >= 1000;
    final failing = r.errors / r.calls >= 0.2;
    if (!slow && !failing) continue;
    hits.add(Detection(
      detector: 'endpoint_health',
      fingerprint: '${r.method}|${r.route}|${r.hour.toIso8601String()}',
      title: '${r.method} ${r.route} · ${slow ? 'p95 ${r.p95Ms}ms' : 'failures'}',
      severity: 'high',
      windowStart: r.hour,
      windowEnd: r.hour.add(const Duration(hours: 1)),
      payload: {
        'method': r.method,
        'route': r.route,
        'p95Ms': r.p95Ms,
        'baselineP95Ms': r.baselineP95Ms,
        'errors': r.errors,
        'calls': r.calls,
        'verdict': r.verdict,
      },
    ));
  }
  return hits;
}
