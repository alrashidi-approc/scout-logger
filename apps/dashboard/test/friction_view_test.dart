import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/utils/friction_view.dart';

void main() {
  test('friction kind labels match dashboard copy', () {
    expect(frictionKindLabel('nav_loop'), 'Navigation loop');
    expect(frictionKindLabel('long_dwell'), 'Long wait');
    expect(frictionKindLabel('slow_request'), 'Slow request');
    expect(frictionKindLabel('silent_failure'), 'Silent failure');
    expect(frictionKindLabel('drop_off'), 'Drop-off');
    expect(frictionKindLabel('rate_anomaly'), 'High request rate');
  });
}
