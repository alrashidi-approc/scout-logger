import 'package:scout_server/detectors/detector.dart';
import 'package:scout_server/detectors/traffic_drop.dart';
import 'package:test/test.dart';

void main() {
  test('needs expected >=200 events/h and two hours at <=30%', () {
    final now = DateTime.utc(2026, 12, 14, 12);
    List<RollupHour> series(int last, int prev) => [
          for (var w = 1; w <= 6; w++)
            RollupHour(receiveHour: now.subtract(Duration(days: 7 * w)), events: 400),
          for (var w = 1; w <= 6; w++)
            RollupHour(receiveHour: now.subtract(Duration(hours: 1, days: 7 * w)), events: 400),
          RollupHour(receiveHour: now.subtract(const Duration(hours: 1)), events: prev),
          RollupHour(receiveHour: now, events: last),
        ];

    expect(detectTrafficDrop(series(300, 310), now: now, ingestHealthy: true), isEmpty);
    expect(detectTrafficDrop(series(80, 90), now: now, ingestHealthy: false), isEmpty);

    final hits = detectTrafficDrop(series(80, 90), now: now, ingestHealthy: true, expectedFloor: 200);
    expect(hits, isNotEmpty);
    expect(hits.single.detector, 'traffic_drop');
  });

  test('ingest outage is not reported as an app traffic drop', () {
    final now = DateTime.utc(2026, 12, 14, 12);
    final hours = [
      for (var w = 1; w <= 6; w++) RollupHour(receiveHour: now.subtract(Duration(days: 7 * w)), events: 500),
      for (var w = 1; w <= 6; w++)
        RollupHour(receiveHour: now.subtract(Duration(hours: 1, days: 7 * w)), events: 500),
      RollupHour(receiveHour: now.subtract(const Duration(hours: 1)), events: 10),
      RollupHour(receiveHour: now, events: 8),
    ];
    expect(detectTrafficDrop(hours, now: now, ingestHealthy: false), isEmpty);
  });
}
