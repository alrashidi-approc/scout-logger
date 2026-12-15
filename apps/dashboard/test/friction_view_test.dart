import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/utils/date_range.dart';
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

  test('groups sessions by screen and kind without dropping ids', () {
    final sessions = [
      {
        'id': 's1',
        'kinds': ['long_dwell'],
        'signals': [
          {'kind': 'long_dwell', 'route': '/home'},
        ],
      },
      {
        'id': 's2',
        'kinds': ['long_dwell', 'nav_loop'],
        'signals': [
          {'kind': 'long_dwell', 'route': '/home'},
          {'kind': 'nav_loop', 'route': '/checkout'},
        ],
      },
      {
        'id': 's3',
        'kinds': ['drop_off'],
        'signals': const [],
      },
    ];

    final groups = groupFrictionSessions(sessions);
    expect(uniqueFrictionSessionCount(groups), 3);

    final homeDwell = groups.firstWhere((g) => g.screen == '/home' && g.kind == 'long_dwell');
    expect(homeDwell.sessionIds, ['s1', 's2']);

    final checkoutLoop = groups.firstWhere((g) => g.screen == '/checkout' && g.kind == 'nav_loop');
    expect(checkoutLoop.sessionIds, ['s2']);

    final unknownDrop = groups.firstWhere((g) => g.screen == 'Unknown screen' && g.kind == 'drop_off');
    expect(unknownDrop.sessionIds, ['s3']);
  });

  test('attaches previous period counts for deltas', () {
    final current = groupFrictionSessions([
      {
        'id': 's1',
        'kinds': ['slow_request'],
        'signals': [
          {'kind': 'slow_request', 'route': '/api/pay'},
        ],
      },
    ]);
    final withPrev = attachFrictionPreviousCounts(current, {'/api/pay|slow_request': 3});
    expect(withPrev.single.previousSessionCount, 3);
    expect(withPrev.single.delta, -2);
  });

  test('previous period for day presets is same length', () {
    final prev = frictionPreviousPeriod(const PeriodFilter.days(7));
    expect(prev.isCustom, isTrue);
    expect(prev.spanDays, 7);
  });
}
