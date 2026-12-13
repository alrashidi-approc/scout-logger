import 'package:scout_models/scout_models.dart';
import 'package:scout_server/notifications/monitor_scheduler.dart';
import 'package:test/test.dart';

ThresholdConfig _t({int errorCount = 5, int crashCount = 2, double sensitivity = 3, int windowMinutes = 15}) =>
    ThresholdConfig(enabled: true, mode: 'anomaly', errorCount: errorCount, crashCount: crashCount, sensitivity: sensitivity, windowMinutes: windowMinutes);

List<(String, String)> _fire(String metric, List<int> counts, {ThresholdConfig? t}) {
  final fired = <(String, String)>[];
  anomaly(metric, counts, t ?? _t(), fired);
  return fired;
}

void main() {
  test('floor not met does not fire', () {
    expect(_fire('error', [4, 1, 1, 1, 1]), isEmpty);
    expect(_fire('crash', [1, 0, 0, 0], t: _t(crashCount: 2)), isEmpty);
  });

  test('zero variance fires only when current is above the mean', () {
    expect(_fire('error', [10, 10, 10, 10, 10]), isEmpty);
    final fired = _fire('error', [11, 10, 10, 10, 10]);
    expect(fired, hasLength(1));
    expect(fired.single.$1, 'error');
    expect(fired.single.$2, contains('11 errors'));
    expect(fired.single.$2, contains('~10.0/window'));
  });

  test('spike above the sensitivity limit fires', () {
    // history 1,3,1,3 → mean 2, stddev 1; limit = 2 + 3·1 = 5
    expect(_fire('error', [5, 1, 3, 1, 3]), isEmpty);
    final fired = _fire('error', [6, 1, 3, 1, 3]);
    expect(fired, hasLength(1));
    expect(fired.single.$2, contains('6 errors'));
    expect(fired.single.$2, contains('~2.0/window'));
  });

  test('fewer than 4 windows never fires', () {
    expect(_fire('error', [100, 1, 1]), isEmpty);
  });

  test('release env filter is production-only', () {
    expect(releaseEnvFilter(const []), ['production']);
    expect(releaseEnvFilter(const ['*']), ['production']);
    expect(releaseEnvFilter(const ['staging']), ['production']);
    expect(releaseEnvFilter(const ['production', 'staging', 'dev']), ['production']);
    expect(releaseEnvFilter(const ['Prod', 'release', 'production']), ['prod', 'release', 'production']);
  });
}
