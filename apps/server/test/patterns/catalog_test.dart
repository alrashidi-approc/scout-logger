import 'dart:io';

import 'package:scout_server/patterns/pattern_catalog.dart';
import 'package:test/test.dart';

void main() {
  test('loads 16 valid starter patterns', () {
    final dir = Directory('patterns');
    final loaded = loadStarterPatterns(dir: dir);
    expect(loaded, hasLength(16));
    expect(loaded.map((p) => p.id).toSet(), containsAll([
      'crash_after_screen',
      'retry_loop',
      'failure_then_exit',
      'slow_screen',
      'endpoint_broken',
      'new_error_type',
      'traffic_drop',
      'error_rate_spike',
      'latency_regression',
      'release_crash_cluster',
      'country_failures',
      'stuck_loading',
      'empty_after_success',
      'repeat_request',
      'screen_bounce',
      'flow_abandoned',
    ]));
  });

  test('bad JSON is skipped', () {
    final tmp = Directory.systemTemp.createTempSync('patterns');
    File('${tmp.path}/bad.json').writeAsStringSync('{');
    expect(loadStarterPatterns(dir: tmp), isEmpty);
    tmp.deleteSync(recursive: true);
  });
}
