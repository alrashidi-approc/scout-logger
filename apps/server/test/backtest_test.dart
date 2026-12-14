import 'package:scout_server/detectors/detector.dart';
import 'package:scout_server/detectors/backtest.dart';
import 'package:test/test.dart';

class _WindowDetector implements Detector {
  @override
  String get name => 'window';

  @override
  Future<List<Detection>> run(DetectorInput input) async {
    return [
      for (final hour in input.hours)
        if (hour.events >= 80000 || hour.crashes >= 20)
          Detection(
            detector: name,
            fingerprint: 'hit-${hour.receiveHour.toIso8601String()}',
            title: 'Seeded incident',
            windowStart: hour.receiveHour,
            windowEnd: hour.receiveHour.add(const Duration(hours: 1)),
          ),
    ];
  }
}

void main() {
  test('replays rollup hours and prints precision, recall, time-to-detect', () async {
    final epaStart = DateTime.utc(2026, 11, 1, 10);
    final egyptPeak = DateTime.utc(2025, 11, 29, 14);
    final report = await backtest(
      hours: [
        RollupHour(receiveHour: epaStart.subtract(const Duration(hours: 2)), events: 16000, errors: 200, crashes: 4),
        RollupHour(receiveHour: epaStart, events: 18000, errors: 240, crashes: 22),
        RollupHour(receiveHour: egyptPeak, events: 80000, errors: 3000, crashes: 40),
      ],
      labels: [
        IncidentLabel(kind: 'epa_crash_rise', start: epaStart, end: epaStart.add(const Duration(hours: 6))),
        IncidentLabel(kind: 'egypt_peak', start: egyptPeak, end: egyptPeak.add(const Duration(hours: 3))),
      ],
      detectors: [_WindowDetector()],
    );

    expect(report.precision, 1);
    expect(report.recall, 1);
    expect(report.timeToDetect, const Duration(hours: 0));
    expect(report.toText(), contains('precision'));
    expect(report.toText(), contains('recall'));
    expect(report.toText(), contains('time-to-detect'));
    expect(report.toText(), contains('epa_crash_rise'));
    expect(report.toText(), contains('egypt_peak'));
  });

  test('false detections lower precision; missed labels lower recall', () async {
    final t0 = DateTime.utc(2026, 12, 1, 8);
    final report = scoreDetections(
      detections: [
        Detection(detector: 'x', fingerprint: 'a', title: 'a', windowStart: t0, windowEnd: t0.add(const Duration(hours: 1))),
        Detection(
          detector: 'x',
          fingerprint: 'b',
          title: 'b',
          windowStart: t0.add(const Duration(hours: 10)),
          windowEnd: t0.add(const Duration(hours: 11)),
        ),
      ],
      labels: [
        IncidentLabel(kind: 'hit', start: t0, end: t0.add(const Duration(hours: 2))),
        IncidentLabel(kind: 'miss', start: t0.add(const Duration(hours: 20)), end: t0.add(const Duration(hours: 21))),
      ],
    );
    expect(report.precision, 0.5);
    expect(report.recall, 0.5);
  });

  test('replays each rollup hour through the live detectors', () {
    final egyptPeak = DateTime.utc(2025, 11, 29, 14);
    final hours = <RollupHour>[
      for (var w = 1; w <= 6; w++)
        RollupHour(receiveHour: egyptPeak.subtract(Duration(days: 7 * w)), events: 400, errors: 8, crashes: 1),
      RollupHour(receiveHour: egyptPeak, events: 80000, errors: 3000, crashes: 40),
    ];
    final detections = replayRollupWindows(hours);
    expect(detections, isNotEmpty);
    final report = scoreDetections(
      detections: detections,
      labels: [IncidentLabel(kind: 'egypt_peak', start: egyptPeak, end: egyptPeak.add(const Duration(hours: 3)))],
    );
    expect(report.recall, 1);
    expect(report.toText(), contains('egypt_peak: hit'));
  });
}
