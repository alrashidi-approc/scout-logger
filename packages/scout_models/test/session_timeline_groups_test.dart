import 'package:scout_models/scout_models.dart';
import 'package:test/test.dart';

final _t0 = DateTime.utc(2026, 1, 1, 10);
String at(num s) =>
    _t0.add(Duration(milliseconds: (s * 1000).round())).toIso8601String();

var _id = 0;

Map<String, dynamic> nav(String route, num s, [String type = 'push']) =>
    {'route': route, 'screenName': route, 'navigationType': type, 'at': at(s)};

/// Request starting at [start] and lasting [ms].
Map<String, dynamic> req(String path, num start,
    {String method = 'GET',
    Object? ms = 200,
    int? status = 200,
    String type = 'network',
    Map<String, dynamic> extra = const {}}) {
  final d = ms is num && ms >= 0 ? ms : num.tryParse('$ms') ?? 0;
  return {
    'id': 'e${_id++}',
    'type': type,
    'occurredAt': at(start + (d > 0 ? d / 1000 : 0)),
    'route': path,
    'networkUrl': 'https://api.example.com$path',
    'method': method,
    'statusCode': status?.toString(),
    'durationMs': ms,
    'screenRoute': null,
    ...extra,
  };
}

Map<String, dynamic> ev(String type, num s,
        [Map<String, dynamic> extra = const {}]) =>
    {
      'id': 'e${_id++}',
      'type': type,
      'occurredAt': at(s),
      'message': '$type message',
      'screenRoute': null,
      ...extra,
    };

List<String> ids(Iterable<SessionTimelineItem> items) =>
    [for (final i in items) i.event['id'] as String];

SessionTimelineItem only(Map<String, dynamic> e,
        [SessionTimelineConfig c = const SessionTimelineConfig()]) =>
    groupSessionTimeline(events: [e], config: c).single.items.single;

void main() {
  test('splits into ordered screen visits', () {
    final a = ev('log', 1), b = ev('log', 10), c = ev('log', 21);
    final visits = groupSessionTimeline(
      events: [c, a, b],
      screenTrail: [nav('/home', 0), nav('/list', 10), nav('/home', 20, 'pop')],
    );
    expect(visits.map((v) => v.label), ['Home', 'List', 'Home']);
    expect(ids(visits[0].items), [a['id']]);
    expect(ids(visits[1].items), [b['id']], reason: 'half-open interval');
    expect(ids(visits[2].items), [c['id']]);
  });

  test('overlay routes stay in the current screen', () {
    final events = [ev('log', 2), ev('log', 4), ev('log', 6), ev('log', 8)];
    final visits = groupSessionTimeline(events: events, screenTrail: [
      nav('/home', 0),
      nav('DialogRoute', 1),
      nav('/home', 3, 'pop'),
      nav("instance of 'modalbottomsheetroute<dynamic>'", 3.5),
      nav('Aya<ka>', 5),
      nav('Zqa<void>', 7),
      nav('/home', 9),
    ]);
    expect(visits, hasLength(1));
    expect(visits.single.items, hasLength(4));
  });

  test('late requests stay on the origin screen', () {
    final r = req('/api/feed', 1, ms: 5000);
    final visits = groupSessionTimeline(
      events: [r],
      screenTrail: [nav('/home_screen', 0), nav('/leave_permission_screen', 3)],
    );
    final item = visits.first.items.single;
    expect(visits.first.label, 'Home');
    expect(item.startTime, _t0.add(const Duration(seconds: 1)));
    expect(item.finishedAfterLeave, isTrue);
    expect(item.finishedOnScreen, 'Leave Permission');
    expect(visits.last.items, isEmpty);
  });

  test('parses durations defensively', () {
    for (final bad in [null, -5, 'abc', double.nan, 31 * 60 * 1000]) {
      final item = only({...req('/x', 0), 'durationMs': bad});
      expect(item.timingUnavailable, isTrue, reason: '$bad');
      expect(item.startTime, item.endTime);
    }
    final ok = only(req('/x', 0, ms: '1500'));
    expect(ok.durationMs, 1500);
    expect(ok.startTime, _t0);

    final clamped = groupSessionTimeline(
      events: [req('/x', 0, ms: 4000)],
      sessionStartedAt: _t0.add(const Duration(seconds: 2)),
    ).single.items.single;
    expect(clamped.startTime, _t0.add(const Duration(seconds: 2)));
  });

  test('events before the first screen form App Startup', () {
    final visits = groupSessionTimeline(
      events: [ev('log', 0), ev('log', 5)],
      screenTrail: [nav('/home', 4)],
      sessionStartedAt: _t0,
    );
    expect(visits.map((v) => v.label), ['App Startup', 'Home']);

    final carried = groupSessionTimeline(
      events: [ev('log', 1)],
      screenTrail: [nav('/old', -100), nav('/home', -50)],
      sessionStartedAt: _t0,
    );
    expect(carried.map((v) => v.label), ['Home']);
    expect(carried.single.startedAt, _t0);
  });

  test('falls back to non-HTTP screen snapshots', () {
    final visits = groupSessionTimeline(events: [
      ev('log', 0, {'screenRoute': '/home'}),
      req('/api/users', 2),
      ev('log', 5, {'screenRoute': '/settings'}),
    ]);
    expect(visits.map((v) => v.label), ['Home', 'Settings']);
    expect(groupSessionTimeline(events: [req('/api/users', 0)]).single.label,
        'Activity 1');
  });

  test('idle gaps split after more than 30s', () {
    expect(groupSessionTimeline(events: [ev('log', 0), ev('log', 30)]),
        hasLength(1));
    final split = groupSessionTimeline(events: [
      ev('log', 0),
      req('/img/a.png', 20),
      ev('log', 31),
      ev('session', 90, {'sessionAction': 'end'}),
    ]);
    expect(split.map((v) => v.label), ['Activity 1', 'Activity 2']);
    expect(split.first.background, hasLength(1));
    expect(split.last.items, hasLength(2));

    final same = groupSessionTimeline(
      events: [ev('log', 1), req('/a', 40, ms: 100), ev('log', 80)],
      screenTrail: [nav('/home', 0)],
    );
    expect(same.map((v) => v.label), ['Home', 'Home', 'Home']);
    expect(same.map((v) => v.continued), [false, true, true]);
    expect(same.map((v) => v.visitNumber).toSet(), {1});
    expect(same.map((v) => v.id).toSet(), hasLength(3));
  });

  test('groups requests into action bursts', () {
    final load1 = req('/api/profile', 0.5), load2 = req('/api/items', 1);
    final pre = req('/api/validate', 10);
    final post =
        req('/api/v1/submitrequest/123?x=1', 11, method: 'POST', ms: 1000);
    final after = req('/api/items', 13);
    final err = ev('error', 12.5);
    final lone = ev('log', 25);
    final loneErr = ev('error', 28);
    final visit = groupSessionTimeline(
      events: [load1, load2, pre, post, after, err, lone, loneErr],
      screenTrail: [nav('/home', 0)],
    ).single;
    expect(visit.bursts.map((b) => b.label),
        ['Screen Load', 'Requests', 'POST submitrequest']);
    expect(ids(visit.bursts[0].items), [load1['id'], load2['id']]);
    expect(ids(visit.bursts[1].items), [pre['id']]);
    expect(ids(visit.bursts[2].items), [post['id'], err['id'], after['id']]);
    expect(visit.bursts[2].rollup.errorCount, 1);
    expect(visit.entries.whereType<SessionTimelineItem>().map((i) => i.event),
        [lone, loneErr]);
  });

  test('read bursts, user actions and trace ids', () {
    final tap = ev('span', 9.5, {'actionName': 'open'});
    final a = req('/api/orders', 10, extra: {'traceId': 't1'});
    final b = req('/api/lines', 11);
    final traced = ev('log', 20, {'traceId': 't1'});
    final visit = groupSessionTimeline(
      events: [ev('log', 0), tap, a, b, traced],
      screenTrail: [nav('/home', 0)],
    ).single;
    final burst = visit.bursts.single;
    expect(burst.label, 'Requests');
    expect(ids(burst.items), [tap['id'], a['id'], b['id'], traced['id']]);
  });

  test('repeat visits stay separate and numbered', () {
    final visits = groupSessionTimeline(
      events: [ev('log', 1), ev('log', 6), ev('log', 11)],
      screenTrail: [nav('/alpha', 0), nav('/beta', 5), nav('/alpha', 10)],
    );
    expect(visits.map((v) => v.visitLabel), ['Visit #1', null, 'Visit #2']);
  });

  test('tags generic background requests', () {
    expect(only(req('/static/a.png', 0)).backgroundReason, 'media');
    expect(
        only(req('/blob', 0, extra: {'contentType': 'video/mp4'}))
            .backgroundReason,
        'media');
    expect(only(req('/user/avatar', 0)).backgroundReason, 'media');
    expect(only(req('/user/avatar', 0, method: 'POST')).isBackground, isFalse);
    expect(only(req('/api/heartbeat', 0)).backgroundReason, 'keepalive');
    expect(
        only(req('/api/sync', 0),
                const SessionTimelineConfig(ignoredEndpoints: {'/api/sync'}))
            .backgroundReason,
        'configured');
    expect(
        only(
            req('/api/card', 0, status: 404),
            const SessionTimelineConfig(expectedNetworkResponses: [
              ExpectedNetworkResponse(path: '/api/card', statusCodes: [404])
            ])).backgroundReason,
        'configured');

    final poll = groupSessionTimeline(events: [
      for (final s in [0, 10, 20, 30]) req('/api/status', s)
    ]);
    expect(poll.single.background.map((i) => i.backgroundReason),
        everyElement('polling'));
    expect(poll.single.background, hasLength(4));

    final retries = groupSessionTimeline(events: [
      for (final s in [0, 1, 2]) req('/api/status', s, status: 503)
    ]);
    expect(retries.single.items.any((i) => i.isBackground), isFalse);

    final broken =
        groupSessionTimeline(events: [req('/a.png', 0, status: 500)]).single;
    expect(broken.background, isEmpty);
    expect(broken.entries.single.first.isError, isTrue);
  });

  test('project settings win over stored flags', () {
    final config = SessionTimelineConfig.fromJson({
      'expectedNetworkResponses': [
        {
          'path': '/api/card',
          'statusCodes': [404],
          'label': 'No card'
        },
      ],
      'networkFaultByStatusCode': {'400': 'critical', '500': 'user'},
      'networkIgnoreStatusCodes': [502],
      'networkSlowThresholdMs': 1000,
      'ignoredEndpoints': ['/api/sync'],
    });
    final expected = only(req('/api/card', 0, status: 404, ms: 5000), config);
    expect(expected.isExpected, isTrue);
    expect(expected.expectedLabel, 'No card');
    expect(expected.isProblem, isFalse);
    expect(only(req('/api/card', 0, status: 503), config).isError, isTrue);
    expect(only(req('/api/x', 0, status: 400), config).isError, isTrue);
    expect(
        only(req('/api/x', 0, status: 500, extra: {'level': 'error'}), config)
            .isError,
        isFalse);
    expect(only(req('/api/x', 0, status: 502), config).isError, isFalse);
    final ignored = only(req('/api/sync', 0, status: 503, ms: 5000), config);
    expect(ignored.isProblem, isFalse);
    expect(only(req('/api/x', 0, ms: 1000), config).isSlow, isTrue);
    expect(only(ev('error', 0, {'ignoredByProject': true})).isError, isFalse);
    expect(only(ev('log', 0, {'level': 'error'})).isError, isTrue);
    expect(
        only(req('/api/x', 0, status: 503, extra: {'ignoredByProject': true}))
            .isError,
        isFalse);
  });

  test('labels and rollups', () {
    final visits = groupSessionTimeline(
      events: [
        req('/a', 1, ms: 2000),
        req('/b', 1.5, ms: 1000, status: 500),
        req('/c', 11, ms: 4000),
        ev('log', 21),
        ev('log', 31),
      ],
      screenTrail: [
        nav('/leave_permission_screen', 0),
        nav('/documents', 10),
        nav('/orders', 20),
        nav('/profile', 30),
        nav('/alias_screen', 40),
        nav('/', 50),
      ],
      screens: [
        {'canonicalKey': '/documents', 'displayName': '/documents'},
        {'canonicalKey': '/orders', 'displayName': 'My Orders'},
        {'canonicalKey': '/profile', 'displayName': 'الملف الشخصي'},
        {
          'canonicalKey': '/alias_screen',
          'displayName': '/alias_screen',
          'aliasOf': '/orders',
          'aliasConfirmed': true
        },
      ],
    );
    expect(visits.map((v) => v.label), [
      'Leave Permission',
      'Documents',
      'My Orders',
      'الملف الشخصي',
      'My Orders',
      '/',
    ]);
    final first = visits.first.rollup;
    expect(first.requestCount, 2);
    expect(first.durationMs, 3000);
    expect(first.errorCount, 1);
    expect(first.status, SessionTimelineStatus.error);
    expect(visits[1].rollup.status, SessionTimelineStatus.slow);
    expect(visits[2].rollup.status, SessionTimelineStatus.ok);
  });

  test('HTTP spans count as requests and every event appears once', () {
    final events = [
      req('/api/feed', 1, type: 'span'),
      ev('span', 2, {'actionName': 'tap'}),
      ev('session', 0, {'sessionAction': 'start'}),
      req('/x.png', 3),
      {...ev('log', 0), 'occurredAt': 'nope'},
      req('/api/save', 8, method: 'PUT'),
      ev('crash', 9),
    ];
    final visits = groupSessionTimeline(
        events: events, screenTrail: [nav('/home', 0), nav('/next', 7)]);
    final all = [for (final v in visits) ...v.items];
    expect(
        ids(all)..sort(), [for (final e in events) e['id'] as String]..sort());
    expect(visits.first.bursts.first.label, 'Screen Load');
    expect(visits.last.items.last.startTime, isNull);
  });

  test('coupled read after an early write stays off Screen Load', () {
    final load = req('/api/profile', 0.4);
    final post = req('/api/submitrequest', 1.2, method: 'POST');
    final follow = req('/api/items', 1.5);
    final later = req('/api/status', 2.95);
    final visit = groupSessionTimeline(
      events: [later, follow, post, load],
      screenTrail: [nav('/home', 0)],
    ).single;
    expect(visit.bursts.map((b) => b.label),
        ['Screen Load', 'POST submitrequest']);
    expect(ids(visit.bursts[0].items), [load['id'], later['id']]);
    expect(ids(visit.bursts[1].items), [post['id'], follow['id']]);
  });

  test('one write per action burst', () {
    final g1 = req('/api/a', 0.2),
        g2 = req('/api/b', 0.4),
        g3 = req('/api/c', 0.6),
        g4 = req('/api/d', 0.8);
    final submit = req('/api/submitrequest', 2, method: 'POST');
    final seen = req('/api/updateseen', 2.4, method: 'POST');
    final visit = groupSessionTimeline(
      events: [g1, g2, g3, g4, submit, seen],
      screenTrail: [nav('/home', 0)],
    ).single;
    expect(visit.bursts.map((b) => b.label),
        ['Screen Load', 'POST submitrequest', 'POST updateseen']);
    expect(visit.bursts.where((b) => b.kind == ActionBurstKind.action),
        hasLength(2));
    expect(
        visit.bursts
            .where((b) => b.items.where((i) => i.method == 'POST').length > 1),
        isEmpty);
  });

  test('late write stays separate from a following uncoupled read', () {
    final post =
        req('/empCardImageM', 10, method: 'POST', status: 503, ms: 200);
    final get = req('/outbox', 12.7);
    final submit = req('/request/submit', 12.9, method: 'POST');
    final visit = groupSessionTimeline(
      events: [submit, get, post],
      screenTrail: [nav('/home', 0)],
    ).single;
    expect(visit.bursts.map((b) => b.label),
        ['POST empCardImageM', 'Requests', 'POST submit']);
    expect(visit.bursts[0].rollup.errorCount, 1);
    expect(ids(visit.bursts[1].items), [get['id']]);
    expect(ids(visit.bursts[2].items), [submit['id']]);

    final image = req('/card.png', 10, method: 'POST', status: 503, ms: 200);
    final bg = groupSessionTimeline(
      events: [image, get, submit],
      screenTrail: [nav('/home', 0)],
    ).single;
    expect(bg.items.any((i) => i.event['id'] == image['id'] && i.isBackground),
        isTrue);
    expect(
        bg.bursts.any((b) => b.items.any((i) => i.event['id'] == image['id'])),
        isFalse);

    final expected = req('/api/card', 10, method: 'POST', status: 404, ms: 200);
    final cfg = groupSessionTimeline(
      events: [expected, get, submit],
      screenTrail: [nav('/home', 0)],
      config: const SessionTimelineConfig(expectedNetworkResponses: [
        ExpectedNetworkResponse(path: '/api/card', statusCodes: [404])
      ]),
    ).single;
    expect(
        cfg.bursts
            .any((b) => b.items.any((i) => i.event['id'] == expected['id'])),
        isFalse);
  });

  test('422 is an error; expected 404 is not; transport is', () {
    expect(only(req('/api/x', 0, status: 422)).isError, isTrue);
    final expected = only(
        req('/api/card', 0, status: 404),
        const SessionTimelineConfig(expectedNetworkResponses: [
          ExpectedNetworkResponse(path: '/api/card', statusCodes: [404])
        ]));
    expect(expected.isError, isFalse);
    expect(only(req('/api/card', 0, status: 503)).isError, isTrue);
    expect(
        only({
          ...req('/api/x', 0, status: null),
          'hasResponse': false,
          'error': 'connection refused',
        }).isError,
        isTrue);
    final visit = groupSessionTimeline(
      events: [req('/api/x', 1, status: 422)],
      screenTrail: [nav('/home', 0)],
    ).single;
    expect(visit.rollup.errorCount, 1);
  });

  test('error labels and destination visit numbers', () {
    final err = only(ev('error', 1, {
      'message': 'boom',
      'errorType': 'ServerFailure',
      'networkUrl': 'https://api.example.com/x',
    }));
    expect(err.isHttp, isFalse);

    final r = req('/api/feed', 1, ms: 5000);
    final visits = groupSessionTimeline(
      events: [r, ev('log', 12)],
      screenTrail: [
        nav('/home', 0),
        nav('/list', 3),
        nav('/home', 10, 'pop'),
      ],
    );
    expect(visits.first.items.single.finishedOnScreen, 'List');
    final late = req('/api/feed', 11, ms: 4000);
    final again = groupSessionTimeline(
      events: [late],
      screenTrail: [
        nav('/home', 0),
        nav('/list', 3),
        nav('/home', 10, 'pop'),
        nav('/list', 13),
      ],
    );
    expect(again.expand((v) => v.items).single.finishedOnScreen, 'List #2');
  });

  test('network-category app error without HTTP details is not a request', () {
    final err = only(ev('network', 1, {
      'level': 'error',
      'category': 'network',
      'message': 'ServerFailure',
      'errorType': 'ServerFailure',
    }));
    expect(err.isHttp, isFalse);
    expect(err.isAppError, isTrue);
    expect(err.isError, isTrue);
    final visit = groupSessionTimeline(
      events: [
        ev('network', 1, {
          'level': 'error',
          'category': 'network',
          'message': 'ServerFailure',
          'errorType': 'ServerFailure',
        }),
      ],
      screenTrail: [nav('/home', 0)],
    ).single;
    expect(visit.rollup.requestCount, 0);
    expect(visit.rollup.errorCount, 1);
  });

  test('422 plus correlated ServerFailure counts as one problem', () {
    final post =
        req('/mobile/uploads', 1, method: 'POST', status: 422, ms: 1300);
    final fail = ev('network', 2.4, {
      'level': 'error',
      'category': 'network',
      'message': 'ServerFailure',
      'errorType': 'ServerFailure',
    });
    final visit = groupSessionTimeline(
      events: [post, fail],
      screenTrail: [nav('/home', 0)],
    ).single;
    expect(visit.rollup.requestCount, 1);
    expect(visit.rollup.errorCount, 1);
    expect(visit.items, hasLength(2));
    expect(visit.items.where((i) => i.sameProblemAs != null), hasLength(1));
  });

  test('unrelated error stays a second problem; crash stays separate', () {
    final post =
        req('/mobile/uploads', 1, method: 'POST', status: 422, ms: 200);
    final other =
        ev('error', 8, {'message': 'unrelated', 'errorType': 'StateError'});
    final crash = ev('crash', 2, {'message': 'boom'});
    final visit = groupSessionTimeline(
      events: [post, other, crash],
      screenTrail: [nav('/home', 0)],
    ).single;
    expect(visit.rollup.requestCount, 1);
    expect(visit.rollup.errorCount, 3);
  });

  test('expected 404 stays non-error', () {
    final expected = only(
        req('/api/card', 0, status: 404),
        const SessionTimelineConfig(expectedNetworkResponses: [
          ExpectedNetworkResponse(path: '/api/card', statusCodes: [404])
        ]));
    expect(expected.isError, isFalse);
  });

  test('initial POST + 4 GETs go to Screen Load; later POST + GET attach', () {
    final post = req('/api/open', 0.2, method: 'POST');
    final gets = [
      req('/api/a', 0.4),
      req('/api/b', 0.6),
      req('/api/c', 0.8),
      req('/api/d', 1.0),
    ];
    final visit = groupSessionTimeline(
      events: [post, ...gets],
      screenTrail: [nav('/home', 0)],
    ).single;
    expect(visit.bursts.map((b) => b.label), ['POST open', 'Screen Load']);
    expect(ids(visit.bursts[1].items), gets.map((e) => e['id']));

    final laterPost = req('/api/save', 8, method: 'POST');
    final laterGet = req('/api/save/status', 8.4);
    final later = groupSessionTimeline(
      events: [laterPost, laterGet],
      screenTrail: [nav('/home', 0)],
    ).single;
    expect(later.bursts.map((b) => b.label), ['POST save']);
    expect(ids(later.bursts.single.items), [laterPost['id'], laterGet['id']]);
  });

  test('same traceId during initial load stays attached', () {
    final post =
        req('/api/open', 0.2, method: 'POST', extra: {'traceId': 't1'});
    final get = req('/api/open/status', 0.5, extra: {'traceId': 't1'});
    final visit = groupSessionTimeline(
      events: [post, get],
      screenTrail: [nav('/home', 0)],
    ).single;
    expect(visit.bursts.map((b) => b.label), ['POST open']);
    expect(ids(visit.bursts.single.items), [post['id'], get['id']]);
  });

  test('overlapping request durations are unioned', () {
    final a = only(req('/a', 0, ms: 1000));
    final b = only(req('/b', 0.4, ms: 1000));
    expect(sessionRequestUnionMs([a, b]), 1400);
  });

  test('visit outcome chips classify writes', () {
    ScreenVisit visit(List<Map<String, dynamic>> events,
            [SessionTimelineConfig c = const SessionTimelineConfig()]) =>
        groupSessionTimeline(
          events: events,
          screenTrail: [nav('/home', 0)],
          config: c,
        ).single;

    expect(
        sessionVisitOutcomeChips(visit([
          req('/api/submitrequest', 1, method: 'POST'),
        ])).map((c) => c.label),
        ['submitrequest ✓']);

    final uploadFail = sessionVisitOutcomeChips(visit([
      req('/api/uploads', 1, method: 'POST', status: 422),
    ])).single;
    expect(uploadFail.failed, isTrue);
    expect(uploadFail.label, 'uploads ✗ 422');

    expect(
        sessionVisitOutcomeChips(visit([
          {
            ...req('/api/uploads', 1, method: 'POST', status: null),
            'hasResponse': false,
            'error': 'connection refused',
          },
        ])).single.label,
        'uploads ✗ failed');

    final repeats = sessionVisitOutcomeChips(visit([
      req('/submit/1', 1, method: 'POST'),
      req('/submit/2', 2, method: 'POST', status: 422),
      req('/submit/3', 3, method: 'POST'),
    ])).single;
    expect(repeats.label, 'submit ×3 ✗ 422');
    expect(repeats.failed, isTrue);
    expect(repeats.tooltip, '1 failed · 2 succeeded');

    final ordered = sessionVisitOutcomeChips(visit([
      req('/api/alpha', 1, method: 'POST'),
      req('/api/beta', 2, method: 'POST', status: 500),
      req('/api/gamma', 3, method: 'POST'),
    ]));
    expect(ordered.map((c) => c.label), ['beta ✗ 500', 'gamma ✓', 'alpha ✓']);

    expect(
        sessionVisitOutcomeChips(visit(
            [
              req('/api/card', 1, method: 'POST', status: 404),
            ],
            const SessionTimelineConfig(expectedNetworkResponses: [
              ExpectedNetworkResponse(path: '/api/card', statusCodes: [404])
            ]))),
        isEmpty);

    expect(
        sessionVisitOutcomeChips(visit([
          req('/api/sync', 1, method: 'POST'),
        ], const SessionTimelineConfig(ignoredEndpoints: {'/api/sync'}))),
        isEmpty);

    expect(
        sessionVisitOutcomeChips(visit([
          req('/api/feed', 1),
          req('/static/banner.png', 2, method: 'POST'),
          req('/api/heartbeat', 3, method: 'POST'),
          for (final s in [10, 20, 30]) req('/api/status', s),
        ])),
        isEmpty);

    expect(
        sessionVisitOutcomeChips(visit([
          req('/api/v1/uploads/{token}/42', 1, method: 'POST', status: 201),
        ])).single.label,
        'uploads ✓');

    final collided = sessionVisitOutcomeChips(visit([
      req('/api/uploads', 1, method: 'POST'),
      req('/files/uploads', 2, method: 'PUT'),
    ]));
    expect(collided.map((c) => c.label).toSet(),
        {'POST uploads ✓', 'PUT uploads ✓'});

    expect(
        sessionVisitOutcomeChips(visit([
          {
            ...req('/api/x', 1, method: 'POST', status: null),
          },
        ])).single.label,
        'x ?');

    expect(
        sessionVisitOutcomeChips(visit(
            [
              req('/api/keep', 2, method: 'POST'),
              req('/api/card', 3, method: 'POST', status: 404),
              req('/api/sync', 4, method: 'POST'),
            ],
            const SessionTimelineConfig(
              expectedNetworkResponses: [
                ExpectedNetworkResponse(path: '/api/card', statusCodes: [404])
              ],
              ignoredEndpoints: {'/api/sync'},
            ))).map((c) => c.label),
        ['keep ✓']);

    final ranked = sessionVisitOutcomeChips(visit([
      req('/api/open', 0.2, method: 'POST'),
      req('/api/one', 2, method: 'POST'),
      req('/api/two', 3, method: 'POST'),
      req('/api/three', 4, method: 'POST'),
    ]));
    expect(ranked.map((c) => c.label), ['two ✓', 'three ✓', 'one ✓', 'open ✓']);

    final mixed = sessionVisitOutcomeChips(visit([
      req('/api/open', 0.2, method: 'POST'),
      req('/api/save', 2, method: 'POST'),
      req('/api/fail', 3, method: 'POST', status: 503),
    ]));
    expect(mixed.map((c) => c.label), ['fail ✗ 503', 'save ✓', 'open ✓']);
  });
}
