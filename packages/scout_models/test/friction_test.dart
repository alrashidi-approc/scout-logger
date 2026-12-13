import 'package:scout_models/scout_models.dart';
import 'package:test/test.dart';

List<Map<String, dynamic>> trail(List<String> routes, {int durationMs = 1000}) => [
      for (final r in routes) {'route': r, 'durationMs': durationMs, 'at': '2026-12-13T10:00:00.000Z'},
    ];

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

void main() {
  test('healthy short trail yields no signals', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: trail(['/home', '/search']),
      events: [
        event(type: 'session', at: '2026-12-13T10:00:00.000Z', payload: {'action': 'start'}),
        event(type: 'network', at: '2026-12-13T10:00:02.000Z', payload: {
          'network': {'url': 'https://api.x/search', 'statusCode': 200, 'durationMs': 120, 'hasResponse': true},
        }),
      ],
      endedAt: '2026-12-13T10:05:00.000Z',
    );
    expect(signals, isEmpty);
  });

  test('nav_loop when the same route appears three times', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: trail(['/pay', '/otp', '/pay', '/otp', '/pay']),
      events: const [],
    );
    expect(signals.map((s) => s.kind), contains('nav_loop'));
    expect(signals.firstWhere((s) => s.kind == 'nav_loop').route, '/pay');
  });

  test('nav_loop on A,B,A,B pattern', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: trail(['/a', '/b', '/a', '/b']),
      events: const [],
    );
    expect(signals.map((s) => s.kind), contains('nav_loop'));
  });

  test('long_dwell when a trail step lasts at least 15000ms', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: [
        {'route': '/checkout', 'durationMs': 15000, 'at': '2026-12-13T10:00:00.000Z'},
      ],
      events: const [],
    );
    expect(signals, hasLength(1));
    expect(signals.single.kind, 'long_dwell');
    expect(signals.single.route, '/checkout');
  });

  test('long_dwell is not raised below 15000ms', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: [
        {'route': '/checkout', 'durationMs': 14999},
      ],
      events: const [],
    );
    expect(signals.where((s) => s.kind == 'long_dwell'), isEmpty);
  });

  test('slow_request uses project threshold and strips query from route', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: const [],
      events: [
        event(type: 'network', at: '2026-12-13T10:00:00.000Z', payload: {
          'network': {
            'url': 'https://api.x/pay?token=secret',
            'statusCode': 200,
            'durationMs': 3000,
            'hasResponse': true,
            'traceId': 'tr-1',
          },
        }),
      ],
      slowThresholdMs: 3000,
    );
    final slow = signals.where((s) => s.kind == 'slow_request').toList();
    expect(slow, hasLength(1));
    expect(slow.single.route, '/pay');
    expect(slow.single.traceId, 'tr-1');
    expect(slow.single.toJson().toString(), isNot(contains('secret')));
  });

  test('silent_failure for no-response network without a following error', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: const [],
      events: [
        event(type: 'network', at: '2026-12-13T10:00:00.000Z', payload: {
          'network': {'url': 'https://api.x/pay', 'error': 'timeout', 'durationMs': 8000},
        }),
      ],
    );
    expect(signals.map((s) => s.kind), contains('silent_failure'));
  });

  test('silent_failure for a slow successful response without a following error', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: const [],
      events: [
        event(type: 'network', at: '2026-12-13T10:00:00.000Z', payload: {
          'network': {'url': 'https://api.x/pay', 'statusCode': 200, 'durationMs': 4000, 'hasResponse': true},
        }),
      ],
    );
    expect(signals.map((s) => s.kind), containsAll(['slow_request', 'silent_failure']));
  });

  test('silent_failure is skipped when an error follows within 30 seconds', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: const [],
      events: [
        event(type: 'network', at: '2026-12-13T10:00:00.000Z', payload: {
          'network': {'url': 'https://api.x/pay', 'error': 'timeout'},
        }),
        event(type: 'error', at: '2026-12-13T10:00:10.000Z', payload: {'message': 'pay failed', 'level': 'error'}),
      ],
    );
    expect(signals.where((s) => s.kind == 'silent_failure'), isEmpty);
  });

  test('drop_off when an ended session last event is an error', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: trail(['/checkout']),
      events: [
        event(type: 'log', at: '2026-12-13T10:00:00.000Z', payload: {'message': 'opened', 'level': 'info'}),
        event(type: 'error', at: '2026-12-13T10:01:00.000Z', payload: {'message': 'boom', 'level': 'error'}),
      ],
      endedAt: '2026-12-13T10:01:05.000Z',
    );
    expect(signals.map((s) => s.kind), contains('drop_off'));
  });

  test('drop_off ignores a trailing session end event', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: trail(['/checkout']),
      events: [
        event(type: 'error', at: '2026-12-13T10:01:00.000Z', payload: {'message': 'boom', 'level': 'error'}),
        event(type: 'session', at: '2026-12-13T10:01:05.000Z', payload: {'action': 'end'}),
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
        event(type: 'error', at: '2026-12-13T10:01:00.000Z', payload: {'message': 'boom', 'level': 'error'}),
      ],
    );
    expect(signals.where((s) => s.kind == 'drop_off'), isEmpty);
  });

  test('drop_off when last event is an operational network failure', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: trail(['/pay']),
      events: [
        event(type: 'network', at: '2026-12-13T10:01:00.000Z', payload: {
          'network': {'url': 'https://api.x/pay', 'statusCode': 500, 'hasResponse': true},
        }),
      ],
      endedAt: '2026-12-13T10:01:05.000Z',
    );
    expect(signals.map((s) => s.kind), contains('drop_off'));
  });

  test('rate_anomaly at 20 network events', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: const [],
      events: [
        for (var i = 0; i < 20; i++)
          event(type: 'network', at: '2026-12-13T10:00:${i.toString().padLeft(2, '0')}.000Z', payload: {
            'network': {'url': 'https://api.x/a', 'statusCode': 200, 'durationMs': 10, 'hasResponse': true},
          }),
      ],
    );
    expect(signals.map((s) => s.kind), contains('rate_anomaly'));
  });

  test('rate_anomaly is not raised at 19 network events', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: const [],
      events: [
        for (var i = 0; i < 19; i++)
          event(type: 'network', at: '2026-12-13T10:00:${i.toString().padLeft(2, '0')}.000Z', payload: {
            'network': {'url': 'https://api.x/a', 'statusCode': 200, 'durationMs': 10, 'hasResponse': true},
          }),
      ],
    );
    expect(signals.where((s) => s.kind == 'rate_anomaly'), isEmpty);
  });

  test('reads SDK friction payloads for rage_click', () {
    final signals = detectFrictionSignals(
      sessionId: 's1',
      trail: const [],
      events: [
        event(type: 'log', at: '2026-12-13T10:00:00.000Z', payload: {
          'level': 'warning',
          'category': 'ui',
          'friction': {'kind': 'rage_click', 'target': 'PayButton', 'count': 5, 'route': '/checkout'},
        }),
      ],
    );
    final rage = signals.where((s) => s.kind == 'rage_click').toList();
    expect(rage, hasLength(1));
    expect(rage.single.route, '/checkout');
    expect(rage.single.target, 'PayButton');
    expect(rage.single.count, 5);
  });
}
