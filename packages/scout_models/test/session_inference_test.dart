import 'package:scout_models/scout_models.dart';
import 'package:test/test.dart';

Map<String, dynamic> ev(String type, String at,
        [Map<String, dynamic> payload = const {}]) =>
    {'type': type, 'occurredAt': at, 'payload': payload};

void main() {
  test('killed app: no end event, endedAt from sweep → session_end kind idle',
      () {
    final steps = inferSessionSteps(
      events: [
        ev('network', '2026-12-20T10:00:00Z', {
          'screen': {'currentRoute': '/home'}
        })
      ],
      endedAt: '2026-12-20T10:05:00Z',
    );
    final end = steps.singleWhere((s) => s.type == 'session_end');
    expect(end.payloadKind, 'idle');
  });

  test('background_timeout end is not final until inactivityGap', () {
    final steps = inferSessionSteps(
      events: [
        ev('session', '2026-12-20T10:00:00Z', {
          'action': 'end',
          'reason': 'background_timeout',
          'breadcrumbs': [
            {'type': 'lifecycle', 'message': 'App backgrounded'},
          ],
        }),
      ],
      now: DateTime.utc(2026, 12, 20, 10, 5),
    );
    final end = steps.singleWhere((s) => s.type == 'session_end');
    expect(end.payloadKind, 'background');
    expect(end.finalEnd, isFalse);
  });

  test('A-B-A-B within 20s emits bounce', () {
    final trail = [
      {'route': '/a', 'at': '2026-12-20T10:00:00Z'},
      {'route': '/b', 'at': '2026-12-20T10:00:05Z'},
      {'route': '/a', 'at': '2026-12-20T10:00:10Z'},
      {'route': '/b', 'at': '2026-12-20T10:00:15Z'},
    ];
    final steps = inferSessionSteps(events: [
      ev('log', '2026-12-20T10:00:15Z', {
        'screenTrail': trail,
        'screen': {'currentRoute': '/b'}
      }),
    ]);
    expect(steps.any((s) => s.type == 'bounce' && s.screen == '/a'), isTrue);
  });

  test('three same method+route within 20s emits repeat_request', () {
    Map<String, dynamic> net(String at) => ev('network', at, {
          'network': {
            'method': 'GET',
            'url': '/api/pay',
            'statusCode': 200,
            'hasResponse': true
          },
          'screen': {'currentRoute': '/pay'},
        });
    final steps = inferSessionSteps(events: [
      net('2026-12-20T10:00:00Z'),
      net('2026-12-20T10:00:05Z'),
      net('2026-12-20T10:00:10Z'),
    ]);
    expect(steps.any((s) => s.type == 'repeat_request'), isTrue);
  });

  test('timeout then leave within 30s emits stuck high confidence', () {
    final steps = inferSessionSteps(
      events: [
        ev('network', '2026-12-20T10:00:00Z', {
          'network': {
            'method': 'POST',
            'url': '/api/pay',
            'hasResponse': false,
            'errorType': 'receiveTimeout',
            'durationMs': 12000,
          },
          'screen': {'currentRoute': '/pay'},
        }),
      ],
      endedAt: '2026-12-20T10:00:20Z',
    );
    final stuck = steps.singleWhere((s) => s.type == 'stuck');
    expect(stuck.screen, '/pay');
    expect(stuck.confidence, 'high');
  });

  test('empty 2xx body then back emits empty', () {
    final steps = inferSessionSteps(events: [
      ev('network', '2026-12-20T10:00:00Z', {
        'network': {
          'method': 'GET',
          'url': '/api/items',
          'statusCode': 200,
          'hasResponse': true,
          'response': {'statusCode': 200, 'body': '[]'},
        },
        'screen': {'currentRoute': '/items'},
        'screenTrail': [
          {'route': '/items', 'at': '2026-12-20T09:59:50Z'},
          {
            'route': '/home',
            'navigationType': 'pop',
            'at': '2026-12-20T10:00:10Z'
          },
        ],
      }),
    ]);
    expect(steps.any((s) => s.type == 'empty' && s.screen == '/items'), isTrue);
  });

  test('learned flow: ending on pay before done is flow_abandoned', () {
    final steps = inferSessionSteps(
      events: [
        ev('log', '2026-12-20T10:00:00Z', {
          'screenTrail': [
            {'route': '/login', 'at': '2026-12-20T10:00:00Z'},
            {'route': '/home', 'at': '2026-12-20T10:00:05Z'},
            {'route': '/pay', 'at': '2026-12-20T10:00:10Z'},
          ],
          'screen': {'currentRoute': '/pay'},
        }),
      ],
      endedAt: '2026-12-20T10:00:20Z',
      flows: [
        LearnedFlow(
            flowId: 'f1',
            path: ['/login', '/home', '/pay'],
            completionScreens: ['/done'],
            support: 0.2),
      ],
    );
    expect(steps.any((s) => s.type == 'flow_abandoned'), isTrue);
  });

  test('expected 404 repeats are not a repeat_request', () {
    Map<String, dynamic> net(String at) => ev('network', at, {
          'network': {
            'method': 'GET',
            'url': '/empCardImageM',
            'statusCode': 404,
            'hasResponse': true
          },
        });
    final steps = inferSessionSteps(
      events: [
        net('2026-12-20T10:00:00Z'),
        net('2026-12-20T10:00:05Z'),
        net('2026-12-20T10:00:10Z')
      ],
      expected: [
        const ExpectedNetworkResponse(
            method: 'GET', path: '/empCardImageM', statusCodes: [404]),
      ],
    );
    expect(steps.any((s) => s.type == 'repeat_request'), isFalse);
  });

  test('host/path stored route still matches a full-path expected rule', () {
    Map<String, dynamic> net(String at) => {
          'type': 'network',
          'occurredAt': at,
          'route': 'api.test/empCardImageM',
          'payload': {
            'network': {
              'method': 'GET',
              'statusCode': 404,
              'hasResponse': true
            },
          },
        };
    final steps = inferSessionSteps(
      events: [
        net('2026-12-20T10:00:00Z'),
        net('2026-12-20T10:00:05Z'),
        net('2026-12-20T10:00:10Z')
      ],
      expected: [
        const ExpectedNetworkResponse(
            method: 'GET', path: '/empCardImageM', statusCodes: [404]),
      ],
    );
    expect(steps.any((s) => s.type == 'repeat_request'), isFalse);
  });

  test('repeated 500 on an expected-404 route still emits repeat_request', () {
    Map<String, dynamic> net(String at) => ev('network', at, {
          'network': {
            'method': 'GET',
            'url': '/empCardImageM',
            'statusCode': 500,
            'hasResponse': true
          },
        });
    final steps = inferSessionSteps(
      events: [
        net('2026-12-20T10:00:00Z'),
        net('2026-12-20T10:00:05Z'),
        net('2026-12-20T10:00:10Z')
      ],
      expected: [
        const ExpectedNetworkResponse(
            method: 'GET', path: '/empCardImageM', statusCodes: [404]),
      ],
    );
    expect(steps.any((s) => s.type == 'repeat_request'), isTrue);
  });

  test('POST expected 404 repeats are not a repeat_request', () {
    Map<String, dynamic> net(String at) => ev('network', at, {
          'network': {
            'method': 'POST',
            'url':
                'https://api.test/EPAMobileAppServices/resources/empCardImageM',
            'statusCode': 404,
            'hasResponse': true,
          },
        });
    final steps = inferSessionSteps(
      events: [
        net('2026-12-20T10:00:00Z'),
        net('2026-12-20T10:00:05Z'),
        net('2026-12-20T10:00:10Z')
      ],
      expected: [
        const ExpectedNetworkResponse(
            method: 'POST',
            path: '/EPAMobileAppServices/resources/empCardImageM',
            statusCodes: [404]),
      ],
    );
    expect(steps.any((s) => s.type == 'repeat_request'), isFalse);
    expect(
      inferSessionSteps(
        events: [
          net('2026-12-20T10:00:00Z'),
          net('2026-12-20T10:00:05Z'),
          net('2026-12-20T10:00:10Z')
        ],
        expected: [
          const ExpectedNetworkResponse(
              method: '*', path: '/empCardImageM', statusCodes: [404]),
        ],
      ).any((s) => s.type == 'repeat_request'),
      isFalse,
    );
  });

  test('mixed 200 then expected 404s are not a repeat_request', () {
    Map<String, dynamic> net(String at, int status) => ev('network', at, {
          'network': {
            'method': 'POST',
            'url': '/empCardImageM',
            'statusCode': status,
            'hasResponse': true
          },
        });
    final steps = inferSessionSteps(
      events: [
        net('2026-12-20T10:00:00Z', 200),
        net('2026-12-20T10:00:05Z', 404),
        net('2026-12-20T10:00:10Z', 404),
      ],
      expected: [
        const ExpectedNetworkResponse(
            method: 'POST', path: '/empCardImageM', statusCodes: [404]),
      ],
    );
    expect(steps.any((s) => s.type == 'repeat_request'), isFalse);
  });

  test('repeated 200s still emit repeat_request', () {
    Map<String, dynamic> net(String at) => ev('network', at, {
          'network': {
            'method': 'POST',
            'url': '/empCardImageM',
            'statusCode': 200,
            'hasResponse': true
          },
        });
    expect(
      inferSessionSteps(
        events: [
          net('2026-12-20T10:00:00Z'),
          net('2026-12-20T10:00:05Z'),
          net('2026-12-20T10:00:10Z')
        ],
        expected: [
          const ExpectedNetworkResponse(
              method: 'POST', path: '/empCardImageM', statusCodes: [404]),
        ],
      ).any((s) => s.type == 'repeat_request'),
      isTrue,
    );
  });

  test('GET expected rule does not cover POST 404 repeats', () {
    Map<String, dynamic> net(String at) => ev('network', at, {
          'network': {
            'method': 'POST',
            'url': '/empCardImageM',
            'statusCode': 404,
            'hasResponse': true
          },
        });
    expect(
      inferSessionSteps(
        events: [
          net('2026-12-20T10:00:00Z'),
          net('2026-12-20T10:00:05Z'),
          net('2026-12-20T10:00:10Z')
        ],
        expected: [
          const ExpectedNetworkResponse(
              method: 'GET', path: '/empCardImageM', statusCodes: [404]),
        ],
      ).any((s) => s.type == 'repeat_request'),
      isTrue,
    );
  });

  test('ignored endpoint and ignored status are not repeats', () {
    Map<String, dynamic> net(String at, {int status = 200}) =>
        ev('network', at, {
          'network': {
            'method': 'GET',
            'url': '/poll',
            'statusCode': status,
            'hasResponse': true
          },
        });
    expect(
      inferSessionSteps(
        events: [
          net('2026-12-20T10:00:00Z'),
          net('2026-12-20T10:00:05Z'),
          net('2026-12-20T10:00:10Z')
        ],
        ignoredEndpoints: {'/poll'},
      ).any((s) => s.type == 'repeat_request'),
      isFalse,
    );
    expect(
      inferSessionSteps(
        events: [
          net('2026-12-20T10:00:00Z', status: 409),
          net('2026-12-20T10:00:05Z', status: 409),
          net('2026-12-20T10:00:10Z', status: 409),
        ],
        ignoredStatusCodes: {409},
      ).any((s) => s.type == 'repeat_request'),
      isFalse,
    );
  });

  test('expected timeout does not emit stuck', () {
    final steps = inferSessionSteps(
      events: [
        ev('network', '2026-12-20T10:00:00Z', {
          'network': {
            'method': 'GET',
            'url': '/empCardImageM',
            'hasResponse': false,
            'errorType': 'receiveTimeout',
            'durationMs': 12000,
          },
          'screen': {'currentRoute': '/pay'},
        }),
      ],
      endedAt: '2026-12-20T10:00:20Z',
      expected: [
        const ExpectedNetworkResponse(
            method: 'GET', path: '/empCardImageM', outcomes: ['timeout']),
      ],
    );
    expect(steps.any((s) => s.type == 'stuck'), isFalse);
  });

  test('flow_abandoned uses the last named screen, not a bottom sheet', () {
    final steps = inferSessionSteps(
      events: [
        ev('log', '2026-12-20T10:00:00Z', {
          'screenTrail': [
            {'route': '/leave_permission_screen', 'at': '2026-12-20T10:00:00Z'},
            {
              'route': "Instance of 'ModalBottomSheetRoute<dynamic>'",
              'at': '2026-12-20T10:00:05Z'
            },
          ],
          'screen': {
            'currentRoute': "Instance of 'ModalBottomSheetRoute<dynamic>'"
          },
        }),
      ],
      endedAt: '2026-12-20T10:00:20Z',
    );
    final abandoned = steps.where((s) => s.type == 'flow_abandoned');
    expect(abandoned, isNotEmpty);
    expect(abandoned.first.screen, '/leave_permission_screen');
  });

  test('obfuscated and dialog routes never become a scope screen', () {
    final steps = inferSessionSteps(
      events: [
        ev('log', '2026-12-20T10:00:00Z', {
          'screenTrail': [
            {'route': 'Aya<ka>', 'at': '2026-12-20T10:00:00Z'},
            {'route': 'DialogRoute', 'at': '2026-12-20T10:00:05Z'},
          ],
        }),
      ],
      endedAt: '2026-12-20T10:00:20Z',
    );
    expect(
        steps.any((s) => s.screen != null && isUnnamedScreenRoute(s.screen!)),
        isFalse);
    expect(steps.any((s) => s.type == 'flow_abandoned'), isFalse);
  });

  test('A-B-A bounce through a dialog still detects named screens', () {
    final steps = inferSessionSteps(events: [
      ev('log', '2026-12-20T10:00:15Z', {
        'screenTrail': [
          {'route': '/a', 'at': '2026-12-20T10:00:00Z'},
          {'route': 'DialogRoute', 'at': '2026-12-20T10:00:04Z'},
          {'route': '/b', 'at': '2026-12-20T10:00:08Z'},
          {'route': '/a', 'at': '2026-12-20T10:00:12Z'},
        ],
      }),
    ]);
    expect(steps.any((s) => s.type == 'bounce' && s.screen == '/a'), isTrue);
  });
}
