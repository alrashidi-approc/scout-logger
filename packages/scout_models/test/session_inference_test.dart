import 'package:scout_models/scout_models.dart';
import 'package:test/test.dart';

Map<String, dynamic> ev(String type, String at, [Map<String, dynamic> payload = const {}]) =>
    {'type': type, 'occurredAt': at, 'payload': payload};

void main() {
  test('killed app: no end event, endedAt from sweep → session_end kind idle', () {
    final steps = inferSessionSteps(
      events: [ev('network', '2026-12-20T10:00:00Z', {'screen': {'currentRoute': '/home'}})],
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
      ev('log', '2026-12-20T10:00:15Z', {'screenTrail': trail, 'screen': {'currentRoute': '/b'}}),
    ]);
    expect(steps.any((s) => s.type == 'bounce' && s.screen == '/a'), isTrue);
  });

  test('three same method+route within 20s emits repeat_request', () {
    Map<String, dynamic> net(String at) => ev('network', at, {
          'network': {'method': 'GET', 'url': '/api/pay', 'statusCode': 200, 'hasResponse': true},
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
          {'route': '/home', 'navigationType': 'pop', 'at': '2026-12-20T10:00:10Z'},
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
        LearnedFlow(flowId: 'f1', path: ['/login', '/home', '/pay'], completionScreens: ['/done'], support: 0.2),
      ],
    );
    expect(steps.any((s) => s.type == 'flow_abandoned'), isTrue);
  });
}
