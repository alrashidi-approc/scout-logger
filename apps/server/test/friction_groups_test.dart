import 'package:scout_models/scout_models.dart';
import 'package:test/test.dart';

void main() {
  test(
      'friction summary groups never diagnose nav_loop or rate_anomaly as no response',
      () {
    final groups = frictionGroupSummaries(
      [
        {
          'id': 's-loop',
          'kinds': ['nav_loop'],
          'signals': [
            {
              'kind': 'nav_loop',
              'route': '/eproccess_services',
              'count': 3,
              'windowMs': 16000,
            },
          ],
        },
        {
          'id': 's-rate',
          'kinds': ['rate_anomaly'],
          'signals': [
            {
              'kind': 'rate_anomaly',
              'route': '/inbox',
              'method': 'GET',
              'count': 5,
              'windowMs': 13000,
            },
          ],
        },
      ],
    );
    for (final g in groups) {
      expect('${g['diagnosis']}', isNot(contains('no response')));
    }
    expect(
      groups.firstWhere((g) => g['kind'] == 'nav_loop')['diagnosis'],
      'Median 3 visits in 16 s',
    );
    expect(
      groups.firstWhere((g) => g['kind'] == 'rate_anomaly')['diagnosis'],
      'Median 5 calls in 13 s',
    );
  });
}
