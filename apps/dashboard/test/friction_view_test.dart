import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/utils/date_range.dart';
import 'package:scout_dashboard/utils/friction_view.dart';

void main() {
  test('friction kind labels match dashboard copy', () {
    expect(frictionKindLabel('nav_loop'), 'Navigation loop');
    expect(frictionKindLabel('long_dwell'), 'Long wait');
    expect(frictionKindLabel('slow_request'), 'Slow request');
    expect(frictionKindLabel('silent_failure'), 'No response, user gave up');
    expect(frictionKindLabel('drop_off'), 'Left the flow');
    expect(frictionKindLabel('rate_anomaly'), 'Repeated same request');
    expect(frictionKindLabel('stuck_loading'), 'Stuck loading');
  });

  test('legacy long_dwell still groups and labels', () {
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

    final homeDwell =
        groups.firstWhere((g) => g.screen == '/home' && g.kind == 'long_dwell');
    expect(homeDwell.sessionIds, ['s1', 's2']);

    final checkoutLoop = groups
        .firstWhere((g) => g.screen == '/checkout' && g.kind == 'nav_loop');
    expect(checkoutLoop.sessionIds, ['s2']);

    final unknownDrop = groups.firstWhere(
        (g) => g.screen == 'Unknown screen' && g.kind == 'drop_off');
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
    final withPrev =
        attachFrictionPreviousCounts(current, {'/api/pay|slow_request': 3});
    expect(withPrev.single.previousSessionCount, 3);
    expect(withPrev.single.delta, -2);
  });

  test('previous period for day presets is same length', () {
    final prev = frictionPreviousPeriod(const PeriodFilter.days(7));
    expect(prev.isCustom, isTrue);
    expect(prev.spanDays, 7);
  });

  test('evidence line includes status, duration, baseline, and reaction', () {
    expect(
      frictionEvidenceLine({
        'statusCode': 200,
        'durationMs': 12400,
        'baselineMs': 2100,
        'reaction': 'retry',
      }),
      'HTTP 200 · 12.4 s · typical 2.1 s · retried',
    );
  });

  test('markdown dump is aggregate and technical only', () {
    final md = frictionMarkdownDump(
      projectName: 'EPA',
      periodLabel: 'Last 7d',
      generatedAt: '2026-12-22T07:00:00.000Z',
      summary: {
        'totalSessions': 100,
        'frictionSessions': 2,
        'frictionRate': 0.02,
        'byKind': {'slow_request': 1, 'drop_off': 1},
        'sessions': [
          {
            'id': 'sess-pay',
            'kinds': ['slow_request'],
            'signals': [
              {
                'kind': 'slow_request',
                'sessionId': 'sess-pay',
                'route': '/pay',
                'method': 'POST',
                'statusCode': 200,
                'durationMs': 12400,
                'baselineMs': 2100,
                'reaction': 'retry',
              },
            ],
          },
          {
            'id': 'sess-drop',
            'kinds': ['drop_off'],
            'signals': [
              {
                'kind': 'drop_off',
                'sessionId': 'sess-drop',
                'route': '/checkout',
                'statusCode': 500
              },
            ],
          },
        ],
      },
    );
    expect(md, contains('# User friction dump'));
    expect(md, contains('EPA'));
    expect(md, contains('Last 7d'));
    expect(md, contains('Friction sessions: 2'));
    expect(md, contains('Friction rate: 2%'));
    expect(md, contains('Slow request'));
    expect(md, contains('/pay'));
    expect(md, contains('sess-pay'));
    expect(md, contains('HTTP 200 · 12.4 s · typical 2.1 s · retried'));
    expect(md, isNot(contains('userId')));
    expect(md, isNot(contains('token=')));
    expect(md, contains('Severity:'));
  });

  test('zero-count kinds stay hidden', () {
    expect(
        frictionKpiKinds({'slow_request': 2, 'rage_click': 0, 'dead_click': 0}),
        ['slow_request']);
  });

  test('session title never falls back to a UUID', () {
    const id = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee';
    expect(frictionSessionTitle(session: {'id': id}), 'Session');
    expect(
      frictionSessionTitle(signal: {'at': '2026-12-22T07:11:22.000Z'}),
      isNot(id),
    );
    expect(
        frictionLooksLikeUuid(frictionSessionTitle(
            session: {'id': id, 'startedAt': '2026-12-22T07:11:22.000Z'})),
        isFalse);
  });

  test('group summary severity, diagnosis, and impact sort', () {
    final groups = summarizeFrictionGroups(
      [
        {
          'id': 's1',
          'startedAt': '2026-12-22T07:11:22.000Z',
          'kinds': ['slow_request'],
          'signals': [
            {
              'kind': 'slow_request',
              'route': '/pay',
              'statusCode': 200,
              'durationMs': 23000,
              'reaction': 'retry',
            },
          ],
        },
        {
          'id': 's2',
          'kinds': ['nav_loop'],
          'signals': [
            {'kind': 'nav_loop', 'route': '/list'},
          ],
        },
        {
          'id': 's3',
          'kinds': ['drop_off'],
          'signals': [
            {
              'kind': 'drop_off',
              'route': '/checkout',
              'statusCode': 500,
              'durationMs': 40
            },
          ],
        },
      ],
      totalSessions: 100,
    );
    expect(groups.first['severity'], 'critical');
    expect(groups.first['kind'], 'drop_off');
    final slow = groups.firstWhere((g) => g['kind'] == 'slow_request');
    expect(slow['severity'], 'warning');
    expect('${slow['diagnosis']}', contains('Median'));
    expect(
        groups.firstWhere((g) => g['kind'] == 'nav_loop')['severity'], 'info');
    expect(
      '${groups.firstWhere((g) => g['kind'] == 'nav_loop')['diagnosis']}',
      isNot(contains('no response')),
    );
    final high = filterFrictionGroups(groups, highImpactOnly: true);
    expect(high.any((g) => g['kind'] == 'nav_loop'), isFalse);
    expect(hiddenLowImpactGroupCount(groups), 1);
    expect(
        filterFrictionGroups(groups,
                kinds: {'slow_request'}, highImpactOnly: false)
            .single['kind'],
        'slow_request');
  });

  test('nav_loop and rate_anomaly group diagnosis uses count and window', () {
    final groups = summarizeFrictionGroups(
      [
        {
          'id': 's1',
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
          'id': 's2',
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
      ],
      totalSessions: 20,
    );
    expect(
      '${groups.firstWhere((g) => g['kind'] == 'nav_loop')['diagnosis']}',
      'Median 3 visits in 16 s',
    );
    expect(
      '${groups.firstWhere((g) => g['kind'] == 'rate_anomaly')['diagnosis']}',
      'Median 5 calls in 13 s',
    );
    for (final g in groups) {
      expect('${g['diagnosis']}', isNot(contains('no response')));
    }
  });

  test('previous counts boost impact and re-sort groups', () {
    final groups = summarizeFrictionGroups(
      [
        {
          'id': 's1',
          'kinds': ['slow_request'],
          'signals': [
            {
              'kind': 'slow_request',
              'route': '/pay',
              'statusCode': 200,
              'durationMs': 23000,
              'reaction': 'retry',
            },
          ],
        },
        {
          'id': 's1b',
          'kinds': ['slow_request'],
          'signals': [
            {
              'kind': 'slow_request',
              'route': '/pay',
              'statusCode': 200,
              'durationMs': 21000,
              'reaction': 'left_screen',
            },
          ],
        },
        {
          'id': 's2',
          'kinds': ['drop_off'],
          'signals': [
            {'kind': 'drop_off', 'route': '/checkout', 'statusCode': 500},
          ],
        },
      ],
      totalSessions: 100,
    );
    final ranked = applyFrictionPreviousCounts(
      groups,
      {'/pay|slow_request': 0, '/checkout|drop_off': 4},
      totalSessions: 100,
    );
    expect(ranked.first['kind'], 'slow_request');
    expect(ranked.first['previousSessionCount'], 0);
    expect(frictionGroupIsSlowSuccess(ranked.first), isTrue);
    expect(
      frictionGroupIsSlowSuccess({
        'kind': 'slow_request',
        'statusCounts': {'500': 1},
      }),
      isFalse,
    );
  });
}
