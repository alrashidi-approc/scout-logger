import 'package:scout_server/detectors/endpoint_health.dart';
import 'package:test/test.dart';

void main() {
  test('skips routes under 50 calls/h', () {
    final hits = detectEndpointHealth([
      RouteHourHealth(
        method: 'POST',
        route: '/pay',
        hour: DateTime.utc(2026, 12, 14, 10),
        calls: 20,
        errors: 10,
        p95Ms: 4000,
        baselineP95Ms: 200,
        verdict: 'down',
      ),
    ]);
    expect(hits, isEmpty);
  });

  test('p95 jump and route-health down fire', () {
    final hits = detectEndpointHealth([
      RouteHourHealth(
        method: 'POST',
        route: '/EPAMobileAppServices/resources/empCardImageM',
        hour: DateTime.utc(2026, 12, 14, 10),
        calls: 80,
        errors: 40,
        p95Ms: 3500,
        baselineP95Ms: 280,
        verdict: 'down',
      ),
    ]);
    expect(hits, isNotEmpty);
    expect(hits.single.detector, 'endpoint_health');
    expect(hits.single.payload['verdict'], 'down');
  });

  test('isolated client failures do not fire even if p95 is high', () {
    final hits = detectEndpointHealth([
      RouteHourHealth(
        method: 'GET',
        route: '/x',
        hour: DateTime.utc(2026, 12, 14, 10),
        calls: 80,
        errors: 40,
        p95Ms: 3500,
        baselineP95Ms: 280,
        verdict: 'isolated',
      ),
    ]);
    expect(hits, isEmpty);
  });
}
