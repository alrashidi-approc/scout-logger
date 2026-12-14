import 'package:scout_server/detectors/detector.dart';
import 'package:scout_server/detectors/rate_spike.dart';
import 'package:test/test.dart';

void main() {
  test('skips hours under 100 events', () {
    final hours = [
      for (var i = 0; i < 8; i++)
        RollupHour(receiveHour: DateTime.utc(2026, 12, 7 + (i ~/ 24), 10), events: 40, errors: 20, crashes: 8),
    ];
    expect(detectRateSpikes(hours, now: DateTime.utc(2026, 12, 14, 10)), isEmpty);
  });

  test('1h and 6h windows flag a seasonal error-rate spike', () {
    final hours = <RollupHour>[
      for (var w = 1; w <= 6; w++)
        RollupHour(
          receiveHour: DateTime.utc(2026, 12, 14, 10).subtract(Duration(days: 7 * w)),
          events: 400,
          errors: 8,
          crashes: 1,
        ),
      RollupHour(receiveHour: DateTime.utc(2026, 12, 14, 10), events: 420, errors: 80, crashes: 12),
    ];
    final hits = detectRateSpikes(
      hours,
      now: DateTime.utc(2026, 12, 14, 10),
      slices: {
        'release': {'1.1.1+136': 70, '1.0.4+134': 10},
        'country': {'KW': 50, 'EG': 30},
      },
    );
    expect(hits, isNotEmpty);
    expect(hits.any((h) => h.payload['window'] == '1h'), isTrue);
    expect(hits.first.payload['localRelease'], '1.1.1+136');
    expect(hits.first.payload['localCountry'], 'KW');
  });

  test('dropped healthy calls do not spike the rate when client aggregates keep the denominator', () {
    final hours = <RollupHour>[
      for (var w = 1; w <= 6; w++)
        RollupHour(
          receiveHour: DateTime.utc(2026, 12, 14, 10).subtract(Duration(days: 7 * w)),
          events: 400,
          errors: 8,
          crashes: 1,
          networkTotal: 360,
          routeCalls: 360,
        ),
      RollupHour(
        receiveHour: DateTime.utc(2026, 12, 14, 10),
        events: 120,
        errors: 8,
        crashes: 1,
        networkTotal: 80,
        routeCalls: 360,
      ),
    ];
    expect(detectRateSpikes(hours, now: DateTime.utc(2026, 12, 14, 10)), isEmpty);
  });

  test('crash-rate spike fires when error rate stays flat', () {
    final hours = <RollupHour>[
      for (var w = 1; w <= 6; w++)
        RollupHour(
          receiveHour: DateTime.utc(2026, 12, 14, 10).subtract(Duration(days: 7 * w)),
          events: 400,
          errors: 8,
          crashes: 1,
        ),
      RollupHour(receiveHour: DateTime.utc(2026, 12, 14, 10), events: 420, errors: 8, crashes: 40),
    ];
    final hits = detectRateSpikes(hours, now: DateTime.utc(2026, 12, 14, 10));
    expect(hits.any((h) => h.payload['metric'] == 'crash'), isTrue);
  });
}
