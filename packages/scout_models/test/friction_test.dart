import 'package:scout_models/scout_models.dart';
import 'package:test/test.dart';

List<Map<String, dynamic>> trail(
  List<String> routes, {
  int durationMs = 1000,
  String start = '2026-12-13T10:00:00.000Z',
  String? navigationType,
}) {
  final t0 = DateTime.parse(start).toUtc();
  return [
    for (var i = 0; i < routes.length; i++)
      {
        'route': routes[i],
        'durationMs': durationMs,
        'at': t0.add(Duration(milliseconds: durationMs * i)).toIso8601String(),
        if (navigationType != null) 'navigationType': navigationType,
      },
  ];
}

Map<String, dynamic> event({
  required String type,
  required String at,
  Map<String, dynamic>? payload,
}) =>
    {
      'type': type,
      'occurredAt': at,
      'payload': payload ?? <String, dynamic>{},
    };

Map<String, dynamic> net({
  required String at,
  required String url,
  String method = 'GET',
  int? statusCode,
  int? durationMs,
  bool? hasResponse,
  String? error,
  String? errorType,
  String? failureKind,
  String? screen,
  Map<String, dynamic>? readable,
  Object? deviceOnline,
  String? contentType,
  String? traceId,
}) =>
    event(
      type: 'network',
      at: at,
      payload: {
        if (screen != null) 'screen': {'currentRoute': screen},
        'network': {
          'url': url,
          'method': method,
          if (statusCode != null) 'statusCode': statusCode,
          if (durationMs != null) 'durationMs': durationMs,
          'hasResponse': hasResponse ?? statusCode != null,
          if (error != null) 'error': error,
          if (errorType != null) 'errorType': errorType,
          if (failureKind != null) 'failure': {'kind': failureKind},
          if (readable != null) 'readable': readable,
          if (deviceOnline != null) 'deviceOnline': deviceOnline,
          if (contentType != null) 'contentType': contentType,
          if (traceId != null) 'traceId': traceId,
        },
      },
    );

void main() {
  test('healthy short trail yields no signals', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: trail(['/home', '/search']),
      events: [
        event(
            type: 'session',
            at: '2026-12-13T10:00:00.000Z',
            payload: {'action': 'start'}),
        net(
            at: '2026-12-13T10:00:02.000Z',
            url: 'https://api.x/search',
            statusCode: 200,
            durationMs: 120),
      ],
      endedAt: '2026-12-13T10:05:00.000Z',
    );
    expect(signals, isEmpty);
  });

  test('isUnnamedScreenRoute covers system, obfuscated, and empty names', () {
    expect(isUnnamedScreenRoute("Instance of 'MaterialPageRoute<dynamic>'"),
        isTrue);
    expect(isUnnamedScreenRoute("instance of 'materialpageroute<dynamic>'"),
        isTrue);
    expect(isUnnamedScreenRoute('ModalBottomSheetRoute'), isTrue);
    expect(isUnnamedScreenRoute('DialogRoute<DateTime>'), isTrue);
    expect(isUnnamedScreenRoute('_DropdownRoute<String>'), isTrue);
    expect(isUnnamedScreenRoute('VBa'), isTrue);
    expect(isUnnamedScreenRoute('Hya'), isTrue);
    expect(isUnnamedScreenRoute('_FR<Hha>'), isTrue);
    expect(isUnnamedScreenRoute(''), isTrue);
    for (final route in [
      "Instance of 'DialogRoute<dynamic>'",
      'ModalBottomSheetRoute<String>',
      'Aya<ka>',
      'Zqa<void>',
      '_wR<xha>',
      'Abcde<void>',
    ]) {
      expect(isUnnamedScreenRoute(route), isTrue, reason: route);
    }
    expect(isUnnamedScreenRoute('/eProccess_services'), isFalse);
    expect(isUnnamedScreenRoute('/home_screen'), isFalse);
    expect(isUnnamedScreenRoute('/splash'), isFalse);
  });

  test('frictionBaselineRoute strips rollup host prefixes', () {
    expect(frictionBaselineRoute('api.example.com/epa_bridge/api/ssn-details'),
        '/epa_bridge/api/ssn-details');
    expect(frictionBaselineRoute('/pay'), '/pay');
  });

  test('A → B → A is not a nav_loop even when a failure sits in between', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: [
        {
          'route': '/eproccess_services',
          'durationMs': 1000,
          'at': '2026-12-13T10:00:00.000Z',
          'navigationType': 'push'
        },
        {
          'route': '/view_official_permission_screen',
          'durationMs': 1000,
          'at': '2026-12-13T10:00:04.000Z',
          'navigationType': 'push'
        },
        {
          'route': '/eproccess_services',
          'durationMs': 1000,
          'at': '2026-12-13T10:00:08.000Z',
          'navigationType': 'pop'
        },
      ],
      events: [
        net(
          at: '2026-12-13T10:00:05.000Z',
          url: 'https://api.x/permission',
          statusCode: 500,
          durationMs: 80,
          screen: '/view_official_permission_screen',
        ),
      ],
    );
    expect(signals.where((s) => s.kind == 'nav_loop'), isEmpty);
    expect(
      signals.where((s) => s.kind == 'nav_loop' && (s.count ?? 0) < 3),
      isEmpty,
    );
  });

  test('nav_loop on /pay /otp /pay /otp /pay within 30s', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: trail(['/pay', '/otp', '/pay', '/otp', '/pay']),
      events: [
        net(
          at: '2026-12-13T10:00:01.500Z',
          url: 'https://api.x/pay',
          method: 'POST',
          statusCode: 500,
          durationMs: 80,
        ),
      ],
    );
    expect(signals.map((s) => s.kind), contains('nav_loop'));
    expect(signals.firstWhere((s) => s.kind == 'nav_loop').route, '/pay');
    expect(signals.firstWhere((s) => s.kind == 'nav_loop').windowMs, isNotNull);
  });

  test('nav_loop is not raised when the same bounce is spread over 5 minutes',
      () {
    final t0 = DateTime.parse('2026-12-13T10:00:00.000Z').toUtc();
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: [
        for (var i = 0; i < 5; i++)
          {
            'route': i.isEven ? '/pay' : '/otp',
            'durationMs': 1000,
            'at': t0.add(Duration(minutes: i)).toIso8601String(),
          },
      ],
      events: const [],
    );
    expect(signals.where((s) => s.kind == 'nav_loop'), isEmpty);
  });

  test('unnamed, system, and obfuscated routes never form a nav_loop', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: trail([
        "Instance of 'MaterialPageRoute<dynamic>'",
        'ModalBottomSheetRoute',
        "Instance of 'MaterialPageRoute<dynamic>'",
        'ModalBottomSheetRoute',
        'VBa',
        'Hya',
        'VBa',
        '_FR<Hha>',
      ]),
      events: const [],
    );
    expect(signals.where((s) => s.kind == 'nav_loop'), isEmpty);
  });

  test('hub screen revisits never loop', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: trail(
          ['/home_screen', '/pay', '/home_screen', '/pay', '/home_screen']),
      events: const [],
      hubScreens: {'/home_screen'},
    );
    expect(signals.where((s) => s.kind == 'nav_loop'), isEmpty);
  });

  test('dialogs between visits of the same screen do not create a loop', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: [
        {
          'route': '/pay',
          'durationMs': 1000,
          'at': '2026-12-13T10:00:00.000Z',
          'navigationType': 'push'
        },
        {
          'route': 'DialogRoute<DateTime>',
          'durationMs': 500,
          'at': '2026-12-13T10:00:01.000Z'
        },
        {
          'route': '/pay',
          'durationMs': 1000,
          'at': '2026-12-13T10:00:02.000Z',
          'navigationType': 'pop'
        },
      ],
      events: const [],
    );
    expect(signals.where((s) => s.kind == 'nav_loop'), isEmpty);
  });

  test('long_dwell is not emitted for a 20s form stay with no pending request',
      () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: [
        {
          'route': '/checkout',
          'durationMs': 20000,
          'at': '2026-12-13T10:00:00.000Z'
        },
      ],
      events: const [],
    );
    expect(signals.where((s) => s.kind == 'long_dwell'), isEmpty);
    expect(signals, isEmpty);
  });

  test('stuck_loading when a stuck request is followed by back within 30s', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: [
        {
          'route': '/pay',
          'durationMs': 2000,
          'at': '2026-12-13T10:00:00.000Z',
          'navigationType': 'push'
        },
        {
          'route': '/home',
          'durationMs': 1000,
          'at': '2026-12-13T10:00:12.000Z',
          'navigationType': 'pop'
        },
      ],
      events: [
        net(
          at: '2026-12-13T10:00:01.000Z',
          url: 'https://api.x/pay',
          method: 'POST',
          durationMs: 11000,
          hasResponse: false,
          error: 'timeout',
          errorType: 'receiveTimeout',
          failureKind: 'receive_timeout',
          screen: '/pay',
        ),
      ],
    );
    final stuck = signals.where((s) => s.kind == 'stuck_loading').toList();
    expect(stuck, hasLength(1));
    expect(stuck.single.route, '/pay');
    expect(stuck.single.reaction, 'left_screen');
    expect(stuck.single.failureKind, 'receive_timeout');
  });

  test(
      'slow 4s HTTP 200 with no reaction is neither silent_failure nor slow_request',
      () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: const [],
      events: [
        net(
          at: '2026-12-13T10:00:00.000Z',
          url: 'https://api.x/pay?token=secret',
          statusCode: 200,
          durationMs: 4000,
          traceId: 'tr-1',
        ),
      ],
      slowThresholdMs: 3000,
    );
    expect(
        signals.where(
            (s) => s.kind == 'silent_failure' || s.kind == 'slow_request'),
        isEmpty);
    expect(signals.map((s) => s.toJson().toString()).join(),
        isNot(contains('secret')));
  });

  test(
      'no-response timeout plus retry within 20s is silent_failure with reaction retry',
      () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: const [],
      events: [
        net(
          at: '2026-12-13T10:00:00.000Z',
          url: 'https://api.x/pay',
          method: 'POST',
          durationMs: 8000,
          hasResponse: false,
          error: 'timeout',
          errorType: 'receiveTimeout',
          failureKind: 'receive_timeout',
        ),
        net(
          at: '2026-12-13T10:00:10.000Z',
          url: 'https://api.x/pay',
          method: 'POST',
          statusCode: 200,
          durationMs: 80,
        ),
      ],
    );
    final silent = signals.where((s) => s.kind == 'silent_failure').toList();
    expect(silent, hasLength(1));
    expect(silent.single.reaction, 'retry');
    expect(silent.single.failureKind, 'receive_timeout');
    expect(silent.single.durationMs, 8000);
  });

  test('no-response where the user continues normally is not silent_failure',
      () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: trail(['/pay', '/receipt']),
      events: [
        net(
          at: '2026-12-13T10:00:00.000Z',
          url: 'https://api.x/pay',
          durationMs: 8000,
          hasResponse: false,
          error: 'timeout',
          screen: '/pay',
        ),
        net(
            at: '2026-12-13T10:00:40.000Z',
            url: 'https://api.x/receipt',
            statusCode: 200,
            durationMs: 50),
      ],
      endedAt: '2026-12-13T10:05:00.000Z',
    );
    expect(signals.where((s) => s.kind == 'silent_failure'), isEmpty);
  });

  test('silent_failure is skipped when an error follows within 30 seconds', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: const [],
      events: [
        net(
            at: '2026-12-13T10:00:00.000Z',
            url: 'https://api.x/pay',
            error: 'timeout',
            hasResponse: false),
        event(
            type: 'error',
            at: '2026-12-13T10:00:10.000Z',
            payload: {'message': 'pay failed', 'level': 'error'}),
      ],
      endedAt: '2026-12-13T10:00:15.000Z',
    );
    expect(signals.where((s) => s.kind == 'silent_failure'), isEmpty);
  });

  test('device offline or cancelled no-response yields no signal', () {
    final offline = detectFrictionSignals(
      sessionId: 's1',
      trail: const [],
      events: [
        net(
          at: '2026-12-13T10:00:00.000Z',
          url: 'https://api.x/pay',
          hasResponse: false,
          error: 'offline',
          failureKind: 'device_offline',
          deviceOnline: false,
        ),
        net(
            at: '2026-12-13T10:00:05.000Z',
            url: 'https://api.x/pay',
            hasResponse: false,
            failureKind: 'device_offline'),
      ],
      endedAt: '2026-12-13T10:00:08.000Z',
    );
    expect(offline, isEmpty);

    final cancelled = detectFrictionSignals(
      sessionId: 's2',
      trail: const [],
      events: [
        net(
          at: '2026-12-13T10:00:00.000Z',
          url: 'https://api.x/pay',
          hasResponse: false,
          errorType: 'cancel',
          failureKind: 'request_cancelled',
        ),
      ],
      endedAt: '2026-12-13T10:00:05.000Z',
    );
    expect(cancelled, isEmpty);
  });

  test(
      'expected empCardImageM 404 and timeout rules produce no network friction',
      () {
    const rules = [
      ExpectedNetworkResponse(
          method: 'POST',
          path: '/empCardImageM',
          statusCodes: [404],
          outcomes: ['404']),
      ExpectedNetworkResponse(
          method: 'POST', path: '/pay', outcomes: ['timeout']),
    ];
    final ended = detectFrictionSignals(
      sessionId: 's1',
      trail: const [],
      events: [
        net(
          at: '2026-12-13T10:00:00.000Z',
          url: 'https://api.x/empCardImageM',
          method: 'POST',
          statusCode: 404,
          durationMs: 40,
        ),
      ],
      endedAt: '2026-12-13T10:00:05.000Z',
      expectedNetworkRules: rules,
    );
    expect(
        ended.where((s) =>
            s.kind == 'drop_off' ||
            s.kind == 'silent_failure' ||
            s.kind == 'slow_request'),
        isEmpty);

    final timeout = detectFrictionSignals(
      sessionId: 's2',
      trail: const [],
      events: [
        for (var i = 0; i < 5; i++)
          net(
            at: '2026-12-13T10:00:0$i.000Z',
            url: 'https://api.x/pay',
            method: 'POST',
            hasResponse: false,
            error: 'timeout',
            errorType: 'receiveTimeout',
            durationMs: 9000,
          ),
      ],
      endedAt: '2026-12-13T10:00:10.000Z',
      expectedNetworkRules: rules,
    );
    expect(
      timeout.where((s) =>
          s.kind == 'drop_off' ||
          s.kind == 'silent_failure' ||
          s.kind == 'slow_request' ||
          s.kind == 'rate_anomaly'),
      isEmpty,
    );
  });

  test('readable faultKind expected on the last event is not drop_off', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: const [],
      events: [
        net(
          at: '2026-12-13T10:01:00.000Z',
          url: 'https://api.x/empCardImageM',
          method: 'POST',
          statusCode: 404,
          readable: {'faultKind': 'expected', 'operationalError': false},
        ),
      ],
      endedAt: '2026-12-13T10:01:05.000Z',
    );
    expect(signals.where((s) => s.kind == 'drop_off'), isEmpty);
  });

  test('image last event is not drop_off; API 500 still is', () {
    final image = detectFrictionSignals(
      sessionId: 's1',
      trail: const [],
      events: [
        net(
          at: '2026-12-13T10:01:00.000Z',
          url: 'https://cdn.x/card.png',
          statusCode: 500,
          contentType: 'image/png',
        ),
      ],
      endedAt: '2026-12-13T10:01:05.000Z',
    );
    expect(image.where((s) => s.kind == 'drop_off'), isEmpty);

    final api = detectFrictionSignals(
      sessionId: 's2',
      trail: trail(['/pay']),
      events: [
        net(
            at: '2026-12-13T10:01:00.000Z',
            url: 'https://api.x/pay',
            statusCode: 500),
      ],
      endedAt: '2026-12-13T10:01:05.000Z',
    );
    expect(api.map((s) => s.kind), contains('drop_off'));
  });

  test('drop_off when an ended session last event is an error', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: trail(['/checkout']),
      events: [
        event(
            type: 'log',
            at: '2026-12-13T10:00:00.000Z',
            payload: {'message': 'opened', 'level': 'info'}),
        event(
            type: 'error',
            at: '2026-12-13T10:01:00.000Z',
            payload: {'message': 'boom', 'level': 'error'}),
      ],
      endedAt: '2026-12-13T10:01:05.000Z',
    );
    expect(signals.map((s) => s.kind), contains('drop_off'));
  });

  test('drop_off is not raised on an open session', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: trail(['/checkout']),
      events: [
        event(
            type: 'error',
            at: '2026-12-13T10:01:00.000Z',
            payload: {'message': 'boom', 'level': 'error'}),
      ],
    );
    expect(signals.where((s) => s.kind == 'drop_off'), isEmpty);
  });

  test(
      'per-endpoint baseline: 9s is not slow, 13s with retry is slow, low-sample uses 8s fallback',
      () {
    const baselines = {
      'GET /pay': EndpointLatencyBaseline(
          typicalMs: 4000, sampleCount: 40, slowShare: 0.4),
      'GET /rare': EndpointLatencyBaseline(
          typicalMs: 2000, sampleCount: 10, slowShare: 0.1),
    };
    final nine = detectFrictionSignals(
      sessionId: 's1',
      trail: const [],
      events: [
        net(
            at: '2026-12-13T10:00:00.000Z',
            url: 'https://api.x/pay',
            statusCode: 200,
            durationMs: 9000),
        net(
            at: '2026-12-13T10:00:05.000Z',
            url: 'https://api.x/pay',
            statusCode: 200,
            durationMs: 80),
      ],
      latencyBaselines: baselines,
    );
    expect(nine.where((s) => s.kind == 'slow_request'), isEmpty);

    final thirteen = detectFrictionSignals(
      sessionId: 's2',
      trail: const [],
      events: [
        net(
            at: '2026-12-13T10:00:00.000Z',
            url: 'https://api.x/pay',
            statusCode: 200,
            durationMs: 13000),
        net(
            at: '2026-12-13T10:00:05.000Z',
            url: 'https://api.x/pay',
            statusCode: 200,
            durationMs: 80),
      ],
      latencyBaselines: baselines,
    );
    final slow = thirteen.where((s) => s.kind == 'slow_request').toList();
    expect(slow, hasLength(1));
    expect(slow.single.baselineMs, 4000);
    expect(slow.single.reaction, 'retry');
    expect(slow.single.durationMs, 13000);
    expect(slow.single.statusCode, 200);

    final rare = detectFrictionSignals(
      sessionId: 's3',
      trail: const [],
      events: [
        net(
            at: '2026-12-13T10:00:00.000Z',
            url: 'https://api.x/rare',
            statusCode: 200,
            durationMs: 9000),
        net(
            at: '2026-12-13T10:00:04.000Z',
            url: 'https://api.x/rare',
            statusCode: 200,
            durationMs: 40),
      ],
      latencyBaselines: baselines,
      slowThresholdMs: 3000,
    );
    expect(rare.where((s) => s.kind == 'slow_request'), hasLength(1));
  });

  test('rate_anomaly is same-endpoint burst, not session volume', () {
    final many = detectFrictionSignals(
      sessionId: 's1',
      trail: const [],
      events: [
        for (var i = 0; i < 25; i++)
          net(
            at: '2026-12-13T10:00:${i.toString().padLeft(2, '0')}.000Z',
            url: 'https://api.x/r$i',
            statusCode: 200,
            durationMs: 10,
          ),
      ],
    );
    expect(many.where((s) => s.kind == 'rate_anomaly'), isEmpty);

    final burst = detectFrictionSignals(
      sessionId: 's2',
      trail: const [],
      events: [
        for (var i = 0; i < 5; i++)
          net(
            at: '2026-12-13T10:00:0$i.000Z',
            url: 'https://api.x/inbox',
            method: 'GET',
            statusCode: 200,
            durationMs: 10,
          ),
      ],
    );
    final anomaly = burst.where((s) => s.kind == 'rate_anomaly').toList();
    expect(anomaly, hasLength(1));
    expect(anomaly.single.count, 5);
    expect(anomaly.single.windowMs, isNotNull);

    final spread = detectFrictionSignals(
      sessionId: 's3',
      trail: const [],
      events: [
        for (var i = 0; i < 5; i++)
          net(
            at: '2026-12-13T10:0$i:00.000Z',
            url: 'https://api.x/inbox',
            statusCode: 200,
            durationMs: 10,
          ),
      ],
    );
    expect(spread.where((s) => s.kind == 'rate_anomaly'), isEmpty);
  });

  test(
      'evidence JSON contains durationMs and statusCode when known and never query strings',
      () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: const [],
      events: [
        net(
          at: '2026-12-13T10:00:00.000Z',
          url: 'https://api.x/pay?token=secret',
          statusCode: 200,
          durationMs: 16000,
        ),
        net(
          at: '2026-12-13T10:00:05.000Z',
          url: 'https://api.x/pay?token=secret',
          statusCode: 200,
          durationMs: 80,
        ),
      ],
    );
    final slow = signals.where((s) => s.kind == 'slow_request').toList();
    expect(slow, hasLength(1));
    final json = slow.single.toJson();
    expect(json['durationMs'], 16000);
    expect(json['statusCode'], 200);
    expect(json['route'], '/pay');
    expect(json['reaction'], 'retry');
    expect(json.toString(), isNot(contains('secret')));
    expect(json.toString(), isNot(contains('token=')));
  });

  test('reads SDK friction payloads for rage_click', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: const [],
      events: [
        event(type: 'log', at: '2026-12-13T10:00:00.000Z', payload: {
          'level': 'warning',
          'category': 'ui',
          'friction': {
            'kind': 'rage_click',
            'target': 'PayButton',
            'count': 5,
            'route': '/checkout'
          },
        }),
      ],
    );
    final rage = signals.where((s) => s.kind == 'rage_click').toList();
    expect(rage, hasLength(1));
    expect(rage.single.route, '/checkout');
    expect(rage.single.target, 'PayButton');
    expect(rage.single.count, 5);
  });

  test('missing durationMs or statusCode never throws', () {
    expect(
      () => detectFrictionSignals(
        sessionId: 's1',
        trail: const [],
        events: [
          net(
              at: '2026-12-13T10:00:00.000Z',
              url: 'https://api.x/pay',
              hasResponse: true),
        ],
      ),
      returnsNormally,
    );
  });

  test('background sleep duration and lifecycle pause are not friction', () {
    final slept = detectFrictionSignals(
      sessionId: 's1',
      trail: [
        {
          'route': '/pay',
          'durationMs': 2000,
          'at': '2026-12-13T10:00:00.000Z',
          'navigationType': 'push'
        },
        {
          'route': '/home',
          'durationMs': 1000,
          'at': '2026-12-13T10:00:12.000Z',
          'navigationType': 'pop'
        },
      ],
      events: [
        net(
          at: '2026-12-13T10:00:01.000Z',
          url: 'https://api.x/pay',
          method: 'POST',
          statusCode: 200,
          durationMs: 5312200,
          screen: '/pay',
        ),
      ],
      endedAt: '2026-12-13T11:30:00.000Z',
    );
    expect(
      slept.where((s) =>
          s.kind == 'slow_request' ||
          s.kind == 'stuck_loading' ||
          s.kind == 'silent_failure'),
      isEmpty,
    );

    final paused = detectFrictionSignals(
      sessionId: 's2',
      trail: [
        {
          'route': '/pay',
          'durationMs': 2000,
          'at': '2026-12-13T10:00:00.000Z',
          'navigationType': 'push'
        },
      ],
      events: [
        net(
          at: '2026-12-13T10:00:01.000Z',
          url: 'https://api.x/pay',
          method: 'POST',
          statusCode: 200,
          durationMs: 22000,
          screen: '/pay',
        ),
        event(
          type: 'log',
          at: '2026-12-13T10:00:24.000Z',
          payload: {
            'message': 'resumed',
            'level': 'info',
            'breadcrumbs': [
              {
                'type': 'lifecycle',
                'message': 'App paused',
                'at': '2026-12-13T10:00:08.000Z'
              },
            ],
          },
        ),
      ],
    );
    expect(
      paused.where((s) =>
          s.kind == 'slow_request' ||
          s.kind == 'stuck_loading' ||
          s.kind == 'silent_failure'),
      isEmpty,
    );
  });

  test('login HTTP 200 then forward navigation is not stuck_loading', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: [
        {
          'route': '/login_screen',
          'durationMs': 1000,
          'at': '2026-12-13T10:00:00.000Z',
          'navigationType': 'push'
        },
        {
          'route': '/home_screen',
          'durationMs': 1000,
          'at': '2026-12-13T10:00:23.000Z',
          'navigationType': 'push'
        },
      ],
      events: [
        net(
          at: '2026-12-13T10:00:01.000Z',
          url: 'https://api.x/epa_bridge/api/ssn-details',
          statusCode: 200,
          durationMs: 22000,
          screen: '/login_screen',
        ),
      ],
      endedAt: '2026-12-13T10:05:00.000Z',
    );
    expect(signals.where((s) => s.kind == 'stuck_loading'), isEmpty);
  });

  test('slow no-response then pop back before success is stuck_loading', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: [
        {
          'route': '/home',
          'durationMs': 1000,
          'at': '2026-12-13T10:00:00.000Z',
          'navigationType': 'push'
        },
        {
          'route': '/pay',
          'durationMs': 2000,
          'at': '2026-12-13T10:00:01.000Z',
          'navigationType': 'push'
        },
        {
          'route': '/home',
          'durationMs': 1000,
          'at': '2026-12-13T10:00:12.000Z',
          'navigationType': 'pop'
        },
      ],
      events: [
        net(
          at: '2026-12-13T10:00:02.000Z',
          url: 'https://api.x/pay',
          method: 'POST',
          durationMs: 11000,
          hasResponse: false,
          error: 'timeout',
          errorType: 'receiveTimeout',
          failureKind: 'receive_timeout',
          screen: '/pay',
        ),
      ],
    );
    final stuck = signals.where((s) => s.kind == 'stuck_loading').toList();
    expect(stuck, hasLength(1));
    expect(stuck.single.reaction, 'left_screen');
  });

  test('pop on an unrelated screen is not a left_screen reaction', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: [
        {
          'route': '/pay',
          'durationMs': 1000,
          'at': '2026-12-13T10:00:00.000Z',
          'navigationType': 'push'
        },
        {
          'route': '/help',
          'durationMs': 1000,
          'at': '2026-12-13T10:00:20.000Z',
          'navigationType': 'push'
        },
        {
          'route': '/pay',
          'durationMs': 1000,
          'at': '2026-12-13T10:00:22.000Z',
          'navigationType': 'pop'
        },
      ],
      events: [
        net(
          at: '2026-12-13T10:00:01.000Z',
          url: 'https://api.x/pay',
          method: 'POST',
          durationMs: 11000,
          hasResponse: false,
          error: 'timeout',
          errorType: 'receiveTimeout',
          failureKind: 'receive_timeout',
          screen: '/pay',
        ),
      ],
      endedAt: '2026-12-13T10:05:00.000Z',
    );
    expect(signals.where((s) => s.reaction == 'left_screen'), isEmpty);
    expect(
        signals.where(
            (s) => s.kind == 'stuck_loading' || s.kind == 'silent_failure'),
        isEmpty);
  });

  test(
      'quick unknown cancel is ignored; longer unknown and short specific failures stay',
      () {
    List<FrictionSignal> run(
        {required int durationMs,
        String? failureKind,
        String? error,
        String? errorType}) {
      return detectFrictionSignals(
        sessionId: 's1',
        trail: [
          {
            'route': '/pay',
            'durationMs': 1000,
            'at': '2026-12-13T10:00:00.000Z',
            'navigationType': 'push'
          },
          {
            'route': '/home',
            'durationMs': 1000,
            'at': '2026-12-13T10:00:02.000Z',
            'navigationType': 'pop'
          },
        ],
        events: [
          net(
            at: '2026-12-13T10:00:01.000Z',
            url: 'https://api.x/permissionTypes',
            durationMs: durationMs,
            hasResponse: false,
            error: error ?? 'unknown',
            errorType: errorType,
            failureKind: failureKind,
            screen: '/pay',
          ),
        ],
      );
    }

    expect(
      run(durationMs: 300, failureKind: 'unknown').where(
          (s) => s.kind == 'silent_failure' || s.kind == 'stuck_loading'),
      isEmpty,
    );
    expect(
      run(durationMs: 6000, failureKind: 'unknown').where(
          (s) => s.kind == 'silent_failure' || s.kind == 'stuck_loading'),
      isNotEmpty,
    );
    expect(
      run(
        durationMs: 200,
        failureKind: 'connection_refused',
        error: 'Connection refused',
        errorType: 'connectionError',
      ).where((s) => s.kind == 'silent_failure' || s.kind == 'stuck_loading'),
      isNotEmpty,
    );
  });

  test(
      '0.2s unknown retried is not silent_failure; 0.2s connection_refused retried still is',
      () {
    List<FrictionSignal> retry({
      required int durationMs,
      String? failureKind,
      String? error,
      String? errorType,
    }) {
      return detectFrictionSignals(
        sessionId: 's1',
        trail: const [],
        events: [
          net(
            at: '2026-12-13T10:00:00.000Z',
            url: 'https://api.x/permissionTypes',
            durationMs: durationMs,
            hasResponse: false,
            error: error ?? 'unknown',
            errorType: errorType,
            failureKind: failureKind,
          ),
          net(
            at: '2026-12-13T10:00:00.400Z',
            url: 'https://api.x/permissionTypes',
            statusCode: 200,
            durationMs: 80,
          ),
        ],
      );
    }

    expect(
      retry(durationMs: 200, failureKind: 'unknown')
          .where((s) => s.kind == 'silent_failure'),
      isEmpty,
    );
    expect(
      retry(
        durationMs: 200,
        failureKind: 'connection_refused',
        error: 'Connection refused',
        errorType: 'connectionError',
      ).where((s) => s.kind == 'silent_failure'),
      isNotEmpty,
    );
  });

  test('unnamed routes never become stuck_loading or drop_off screens', () {
    for (final route in [
      "instance of 'materialpageroute<dynamic>'",
      "Instance of 'DialogRoute<DateTime>'",
      "instance of 'aya<dynamic>'",
    ]) {
      final stuck = detectFrictionSignals(
        sessionId: 's1',
        trail: [
          {
            'route': route,
            'durationMs': 1000,
            'at': '2026-12-13T10:00:00.000Z',
            'navigationType': 'push'
          },
          {
            'route': '/home',
            'durationMs': 1000,
            'at': '2026-12-13T10:00:12.000Z',
            'navigationType': 'pop'
          },
        ],
        events: [
          net(
            at: '2026-12-13T10:00:01.000Z',
            url: 'https://api.x/pay',
            durationMs: 11000,
            hasResponse: false,
            error: 'timeout',
            errorType: 'receiveTimeout',
            failureKind: 'receive_timeout',
            screen: route,
          ),
        ],
      );
      expect(stuck.where((s) => s.kind == 'stuck_loading').map((s) => s.route),
          isNot(contains(route)));
      expect(
        stuck
            .where((s) => s.kind == 'stuck_loading')
            .every((s) => s.route == null || !isUnnamedScreenRoute(s.route!)),
        isTrue,
      );

      final drop = detectFrictionSignals(
        sessionId: 's2',
        trail: [
          {
            'route': route,
            'durationMs': 1000,
            'at': '2026-12-13T10:01:00.000Z'
          },
        ],
        events: [
          event(type: 'error', at: '2026-12-13T10:01:00.000Z', payload: {
            'message': 'boom',
            'level': 'error',
            'route': route,
            'screen': {'currentRoute': route},
          }),
        ],
        endedAt: '2026-12-13T10:01:05.000Z',
      );
      expect(drop.where((s) => s.kind == 'drop_off').map((s) => s.route),
          isNot(contains(route)));
    }
  });

  test('empCardImageM timeout and retry produce no network friction', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: const [],
      events: [
        for (var i = 0; i < 5; i++)
          net(
            at: '2026-12-13T10:00:0$i.000Z',
            url: 'https://api.x/empCardImageM',
            method: 'POST',
            durationMs: 9000,
            hasResponse: false,
            error: 'timeout',
            errorType: 'receiveTimeout',
            failureKind: 'receive_timeout',
          ),
      ],
      endedAt: '2026-12-13T10:00:12.000Z',
    );
    expect(
      signals.where((s) =>
          s.kind == 'slow_request' ||
          s.kind == 'silent_failure' ||
          s.kind == 'rate_anomaly' ||
          s.kind == 'drop_off' ||
          s.kind == 'stuck_loading'),
      isEmpty,
    );
  });

  test('list detail bounce is a loop only when a failure sits between visits',
      () {
    final trailSteps = [
      {
        'route': '/list',
        'durationMs': 1000,
        'at': '2026-12-13T10:00:00.000Z',
        'navigationType': 'push'
      },
      {
        'route': '/detail',
        'durationMs': 1000,
        'at': '2026-12-13T10:00:02.000Z',
        'navigationType': 'push'
      },
      {
        'route': '/list',
        'durationMs': 1000,
        'at': '2026-12-13T10:00:04.000Z',
        'navigationType': 'pop'
      },
      {
        'route': '/detail',
        'durationMs': 1000,
        'at': '2026-12-13T10:00:06.000Z',
        'navigationType': 'push'
      },
    ];
    final ok = detectFrictionSignals(
      sessionId: 's1',
      trail: trailSteps,
      events: [
        net(
            at: '2026-12-13T10:00:01.000Z',
            url: 'https://api.x/list',
            statusCode: 200,
            durationMs: 80,
            screen: '/list'),
        net(
            at: '2026-12-13T10:00:03.000Z',
            url: 'https://api.x/detail',
            statusCode: 200,
            durationMs: 80,
            screen: '/detail'),
      ],
    );
    expect(ok.where((s) => s.kind == 'nav_loop'), isEmpty);

    final failed = detectFrictionSignals(
      sessionId: 's2',
      trail: trailSteps,
      events: [
        net(
          at: '2026-12-13T10:00:03.000Z',
          url: 'https://api.x/detail',
          statusCode: 500,
          durationMs: 80,
          screen: '/detail',
        ),
      ],
    );
    expect(failed.map((s) => s.kind), contains('nav_loop'));
  });

  test('HTTP 200 slow call with no user reaction is not counted', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: const [],
      events: [
        net(
            at: '2026-12-13T10:00:00.000Z',
            url: 'https://api.x/ssn-details',
            statusCode: 200,
            durationMs: 22000),
      ],
      endedAt: '2026-12-13T10:05:00.000Z',
    );
    expect(signals.where((s) => s.kind == 'slow_request'), isEmpty);
  });

  test('real 5xx timeout retry and drop_off after 500 still flag', () {
    final retry = detectFrictionSignals(
      sessionId: 's1',
      trail: const [],
      events: [
        net(
          at: '2026-12-13T10:00:00.000Z',
          url: 'https://api.x/pay',
          method: 'POST',
          statusCode: 500,
          durationMs: 9000,
        ),
        net(
            at: '2026-12-13T10:00:08.000Z',
            url: 'https://api.x/pay',
            method: 'POST',
            statusCode: 200,
            durationMs: 80),
      ],
    );
    expect(retry.map((s) => s.kind), contains('slow_request'));

    final timeoutExit = detectFrictionSignals(
      sessionId: 's2',
      trail: const [],
      events: [
        net(
          at: '2026-12-13T10:00:00.000Z',
          url: 'https://api.x/pay',
          method: 'POST',
          durationMs: 8000,
          hasResponse: false,
          error: 'timeout',
          errorType: 'receiveTimeout',
          failureKind: 'receive_timeout',
        ),
      ],
      endedAt: '2026-12-13T10:00:10.000Z',
    );
    expect(timeoutExit.map((s) => s.kind), contains('silent_failure'));

    final drop = detectFrictionSignals(
      sessionId: 's3',
      trail: trail(['/pay']),
      events: [
        net(
            at: '2026-12-13T10:01:00.000Z',
            url: 'https://api.x/pay',
            statusCode: 500),
      ],
      endedAt: '2026-12-13T10:01:05.000Z',
    );
    expect(drop.map((s) => s.kind), contains('drop_off'));
  });
}
