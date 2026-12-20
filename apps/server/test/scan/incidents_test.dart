import 'package:scout_server/scan/incidents.dart';
import 'package:test/test.dart';

void main() {
  test('flags a robust-z spike and merges consecutive hours', () {
    final hours = <({DateTime at, double value})>[
      for (var d = 0; d < 28; d++)
        (at: DateTime.utc(2026, 11, 1 + d, 10), value: 0.02),
      (at: DateTime.utc(2026, 12, 1, 10), value: 0.40),
      (at: DateTime.utc(2026, 12, 1, 11), value: 0.38),
    ];
    final found = findIncidents(hours, metric: 'error_rate');
    expect(found, isNotEmpty);
    expect(found.first.metric, 'error_rate');
    expect(found.first.endedAt.difference(found.first.startedAt).inHours, greaterThanOrEqualTo(1));
  });
}
