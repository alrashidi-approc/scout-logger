import 'package:scout_models/scout_models.dart';
import 'package:test/test.dart';

void main() {
  test('nav_loop and rate_anomaly diagnoses never mention no response', () {
    final groups = frictionGroupSummaries(
      [
        {
          'id': 'loop',
          'kinds': ['nav_loop'],
          'signals': [
            {
              'kind': 'nav_loop',
              'route': '/list',
              'count': 3,
              'windowMs': 16000,
            },
          ],
        },
        {
          'id': 'burst',
          'kinds': ['rate_anomaly'],
          'signals': [
            {
              'kind': 'rate_anomaly',
              'route': '/inbox',
              'count': 5,
              'windowMs': 13000,
            },
          ],
        },
        {
          'id': 'fail',
          'kinds': ['silent_failure'],
          'signals': [
            {
              'kind': 'silent_failure',
              'route': '/pay',
              'durationMs': 8000,
              'failureKind': 'unknown',
              'reaction': 'left_screen',
            },
          ],
        },
      ],
      totalSessions: 10,
    );

    final loop = groups.firstWhere((g) => g['kind'] == 'nav_loop');
    final burst = groups.firstWhere((g) => g['kind'] == 'rate_anomaly');
    final silent = groups.firstWhere((g) => g['kind'] == 'silent_failure');

    expect('${loop['diagnosis']}', 'Median 3 visits in 16 s');
    expect('${burst['diagnosis']}', 'Median 5 calls in 13 s');
    expect('${loop['diagnosis']}', isNot(contains('no response')));
    expect('${burst['diagnosis']}', isNot(contains('no response')));
    expect('${silent['diagnosis']}', contains('no response'));
  });
}
