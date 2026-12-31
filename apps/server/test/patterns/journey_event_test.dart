import 'package:scout_models/scout_models.dart';
import 'package:scout_server/patterns/journey_event.dart';
import 'package:scout_server/util/issue_rules.dart';
import 'package:test/test.dart';

void main() {
  final ctx = JourneyContext(
    expected: [
      ExpectedNetworkResponse(
          method: 'GET', path: '/empCardImageM', statusCodes: [404]),
    ],
    faultOverrides: const {},
    issueRules: IssueRules(),
    ignoredIssueIds: const {},
    criticalScreens: const [],
    slowThresholdMs: 3000,
  );

  test('configured 404 is not a problem signal', () {
    final events = buildJourney(
      ctx: ctx,
      events: [
        {
          'type': 'network',
          'occurredAt': '2026-12-20T10:00:00Z',
          'payload': {
            'network': {
              'method': 'GET',
              'url': '/empCardImageM',
              'statusCode': 404,
              'hasResponse': true,
            },
          },
        },
      ],
    );
    expect(events.where(ctx.isProblemSignal), isEmpty);
  });

  test('same route timeout stays a problem signal', () {
    final events = buildJourney(
      ctx: ctx,
      events: [
        {
          'type': 'network',
          'occurredAt': '2026-12-20T10:00:00Z',
          'payload': {
            'network': {
              'method': 'GET',
              'url': '/empCardImageM',
              'hasResponse': false,
              'errorType': 'receiveTimeout',
            },
          },
        },
      ],
    );
    expect(events.where(ctx.isProblemSignal), isNotEmpty);
  });

  test('three expected 404s do not become a repeat_request journey event', () {
    final events = buildJourney(
      ctx: ctx,
      events: [
        for (final t in ['10:00:00', '10:00:05', '10:00:10'])
          {
            'type': 'network',
            'occurredAt': '2026-12-20T${t}Z',
            'payload': {
              'network': {
                'method': 'GET',
                'url': '/empCardImageM',
                'statusCode': 404,
                'hasResponse': true,
              },
            },
          },
      ],
    );
    expect(events.any((e) => e.type == 'repeat_request'), isFalse);
  });

  test('expected POST 404s are dropped for full URL and host/path', () {
    final postCtx = JourneyContext(
      expected: [
        ExpectedNetworkResponse(
            method: 'POST', path: '/empCardImageM', statusCodes: [404]),
      ],
      faultOverrides: const {},
      issueRules: IssueRules(),
      ignoredIssueIds: const {},
      criticalScreens: const [],
      slowThresholdMs: 3000,
    );
    List<Map<String, dynamic>> burst({String? url, String? route}) => [
          for (final t in ['10:00:00', '10:00:10', '10:00:20'])
            {
              'type': 'network',
              'occurredAt': '2026-12-20T${t}Z',
              if (route != null) 'route': route,
              'payload': {
                'network': {
                  'method': 'POST',
                  if (url != null) 'url': url,
                  'statusCode': 404,
                  'hasResponse': true,
                },
              },
            },
        ];
    expect(
      buildJourney(
              ctx: postCtx,
              events: burst(url: 'https://api.test/empCardImageM'))
          .where((e) => e.type == 'network'),
      isEmpty,
    );
    expect(
      buildJourney(ctx: postCtx, events: burst(route: 'api.test/empCardImageM'))
          .where((e) => e.type == 'network'),
      isEmpty,
    );
  });

  test('timeouts on an expected-404 route stay in the journey', () {
    final postCtx = JourneyContext(
      expected: [
        ExpectedNetworkResponse(
            method: 'POST', path: '/empCardImageM', statusCodes: [404]),
      ],
      faultOverrides: const {},
      issueRules: IssueRules(),
      ignoredIssueIds: const {},
      criticalScreens: const [],
      slowThresholdMs: 3000,
    );
    final events = buildJourney(
      ctx: postCtx,
      events: [
        for (final t in ['10:00:00', '10:00:10', '10:00:20'])
          {
            'type': 'network',
            'occurredAt': '2026-12-20T${t}Z',
            'payload': {
              'network': {
                'method': 'POST',
                'url': 'https://api.test/empCardImageM',
                'hasResponse': false,
                'errorType': 'receiveTimeout',
              },
            },
          },
      ],
    );
    expect(events.where((e) => e.type == 'network' && e.isError), hasLength(3));
  });

  test('unnamed screens are dropped from the journey', () {
    final events = buildJourney(
      ctx: ctx,
      events: [
        {
          'type': 'log',
          'occurredAt': '2026-12-20T10:00:00Z',
          'payload': {
            'screen': {
              'currentRoute': "Instance of 'ModalBottomSheetRoute<dynamic>'"
            },
          },
        },
      ],
    );
    expect(events.any((e) => e.screen != null && e.screen!.contains('modal')),
        isFalse);
  });
}
