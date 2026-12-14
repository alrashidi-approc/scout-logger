import 'package:scout_server/util/route_health.dart';
import 'package:test/test.dart';

void main() {
  test('280 installs on wifi and cellular with success drop is down', () {
    final v = routeHealthVerdict(
      failures: 300,
      installs: 280,
      networks: {'wifi', 'cellular'},
      countries: {'KW'},
      successBefore: 0.90,
      successAfter: 0.20,
    );
    expect(v.verdict, 'down');
  });

  test('300 failures from 5 installs is isolated, not down', () {
    final v = routeHealthVerdict(
      failures: 300,
      installs: 5,
      networks: {'wifi', 'cellular'},
      countries: {'KW', 'EG'},
      successBefore: 0.90,
      successAfter: 0.20,
    );
    expect(v.verdict, 'isolated');
  });
}
