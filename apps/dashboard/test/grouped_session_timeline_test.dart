import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/widgets/event_detail_widgets.dart';
import 'package:scout_dashboard/widgets/grouped_session_timeline.dart';

final _t0 = DateTime.utc(2026, 1, 1, 10);
String _at(int s) => _t0.add(Duration(seconds: s)).toIso8601String();

Map<String, dynamic> _req(String id, String path, int s,
        {String method = 'GET',
        int status = 200,
        int ms = 100,
        String? error}) =>
    {
      'id': id,
      'type': 'network',
      'occurredAt':
          _t0.add(Duration(seconds: s, milliseconds: ms)).toIso8601String(),
      'message': '$method $path',
      'route': path,
      'networkUrl': 'https://api.example.com$path',
      'method': method,
      'statusCode': '$status',
      'durationMs': ms,
      'error': error,
      'screenRoute': null,
    };

Map<String, dynamic> _session() => {
      'id': 's1',
      'startedAt': _at(0),
      'timeline': [
        {'type': 'navigation', 'route': '/home_screen', 'at': _at(0)},
      ],
      'screenTrail': [
        {'route': '/home_screen', 'navigationType': 'push', 'at': _at(0)},
        {'route': '/checkout_screen', 'navigationType': 'push', 'at': _at(20)},
      ],
      'timelineConfig': {
        'expectedNetworkResponses': [
          {
            'path': '/api/card',
            'statusCodes': [404]
          },
        ],
      },
      'events': [
        _req('1', '/api/feed', 1),
        _req('2', '/static/banner.png', 2),
        _req('3', '/api/card', 3, status: 404),
        _req('4', '/api/orders', 21,
            method: 'POST', status: 503, error: 'upstream exploded'),
        _req('5', '/api/receipt', 21),
        {
          'id': '6',
          'type': 'log',
          'occurredAt': _at(35),
          'message': 'cart cleared',
          'screenRoute': null
        },
      ],
    };

Future<void> _pump(WidgetTester tester, Map<String, dynamic> session,
    {void Function(Map<String, dynamic>)? onTap,
    Size size = const Size(1200, 2400)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: GroupedSessionTimeline(
            session: session, onEventTap: onTap ?? (_) {}),
      ),
    ),
  ));
}

void main() {
  testWidgets('defaults to Grouped and toggles Raw', (tester) async {
    await _pump(tester, _session());
    expect(find.text('Session timeline'), findsOneWidget);
    expect(find.byType(SessionTimeline), findsNothing);
    expect(find.byType(BreadcrumbTrail), findsNothing);

    await tester.tap(find.text('Raw'));
    await tester.pumpAndSettle();
    expect(find.text('All events in session'), findsOneWidget);
    expect(find.byType(SessionTimeline), findsOneWidget);
    expect(find.byType(BreadcrumbTrail), findsOneWidget);

    await tester.tap(find.text('Grouped'));
    await tester.pumpAndSettle();
    expect(find.text('Session timeline'), findsOneWidget);
    expect(find.byType(SessionTimeline), findsNothing);
  });

  testWidgets('expands a collapsed visit and opens events', (tester) async {
    Map<String, dynamic>? tapped;
    await _pump(tester, _session(), onTap: (e) => tapped = e);
    expect(find.text('GET /api/feed'), findsNothing);
    expect(find.text('POST /api/orders'), findsOneWidget);

    await tester.tap(find.text('Home'));
    await tester.pumpAndSettle();
    expect(find.text('Screen Load'), findsWidgets);
    expect(find.text('GET /api/feed'), findsNothing);

    await tester.tap(find.text('Screen Load').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('GET /api/feed'));
    expect(tapped?['id'], '1');

    await tester.tap(find.text('Raw'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Grouped'));
    await tester.pumpAndSettle();
    expect(find.text('GET /api/feed'), findsOneWidget);
  });

  testWidgets('Errors & Slow only hides healthy and expected items',
      (tester) async {
    await _pump(tester, _session());
    await tester.tap(find.text('Errors & Slow only'));
    await tester.pumpAndSettle();
    expect(find.text('POST /api/orders'), findsOneWidget);
    expect(find.text('GET /api/receipt'), findsNothing);
    expect(find.text('GET /api/card'), findsNothing);
    expect(find.text('Home'), findsNothing);
  });

  testWidgets('Hide background removes background items', (tester) async {
    await _pump(tester, _session());
    await tester.tap(find.text('Home'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Background / media (2)'));
    await tester.pumpAndSettle();
    expect(find.text('GET /static/banner.png'), findsOneWidget);
    expect(find.text('Expected'), findsOneWidget);

    await tester.tap(find.text('Hide background'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Background / media'), findsNothing);
    expect(find.text('GET /static/banner.png'), findsNothing);
    expect(find.text('Screen Load'), findsWidgets);
  });

  testWidgets('search filters by screen, endpoint, error and status',
      (tester) async {
    await _pump(tester, _session());
    Future<void> search(String q) async {
      await tester.enterText(find.byType(TextField), q);
      await tester.pumpAndSettle();
    }

    await search('HOME');
    expect(find.text('GET /api/feed'), findsOneWidget);
    expect(find.text('Checkout'), findsNothing);

    await search('receipt');
    expect(find.text('GET /api/receipt'), findsOneWidget);
    expect(find.text('POST /api/orders'), findsNothing);

    await search('exploded');
    expect(find.text('POST /api/orders'), findsOneWidget);
    expect(find.text('GET /api/receipt'), findsNothing);

    await search('404');
    expect(find.text('GET /api/card'), findsOneWidget);
    expect(find.text('Checkout'), findsNothing);

    await search('zzz');
    expect(find.text('No matching events'), findsOneWidget);
    await tester.tap(find.text('Clear filters'));
    await tester.pumpAndSettle();
    expect(find.text('Home'), findsOneWidget);
  });

  testWidgets('handles legacy responses, empty events and narrow RTL',
      (tester) async {
    await _pump(
      tester,
      {
        'id': 'old',
        'eventsTruncated': true,
        'timeline': [
          {'type': 'navigation', 'route': '/home_screen', 'timestamp': _at(0)},
          {'type': 'navigation', 'route': '/next_screen', 'timestamp': _at(5)},
        ],
        'events': [
          {
            'id': '1',
            'type': 'network',
            'occurredAt': _at(1),
            'networkUrl': 'https://x.io/api/a',
            'statusCode': '500'
          },
          _req(
              '2',
              '/api/a-very-long-endpoint-name-that-should-wrap/on-small-screens',
              2,
              ms: 5000),
        ],
      },
      size: const Size(320, 2000),
    );
    expect(find.text('Home'), findsOneWidget);
    expect(find.textContaining('timing unknown'), findsNothing);
    expect(find.text('Finished after leaving → Next'), findsOneWidget);
    expect(find.textContaining('Showing the first 2 events'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          body: SingleChildScrollView(
              child: GroupedSessionTimeline(
                  session: _session(), onEventTap: (_) {})),
        ),
      ),
    ));
    expect(tester.takeException(), isNull);

    await _pump(tester, {
      'id': 'empty',
      'events': [],
      'timeline': [
        {'type': 'navigation', 'route': '/a', 'at': _at(0)},
      ],
    });
    expect(find.byType(BreadcrumbTrail), findsOneWidget);
  });

  testWidgets('422 stays visible under Errors & Slow only', (tester) async {
    await _pump(tester, {
      ..._session(),
      'events': [
        _req('v', '/api/validate', 1, method: 'POST', status: 422),
      ],
    });
    await tester.tap(find.text('Errors & Slow only'));
    await tester.pumpAndSettle();
    expect(find.text('POST /api/validate'), findsOneWidget);
  });

  testWidgets('grouped URL shows path and redacted query', (tester) async {
    await _pump(tester, {
      'id': 'q1',
      'startedAt': _at(0),
      'screenTrail': [
        {'route': '/home_screen', 'navigationType': 'push', 'at': _at(0)},
      ],
      'events': [
        {
          ..._req('q', '/outbox', 1),
          'networkUrl':
              'https://api.example.com/outbox?securityPassword=SYNTH_PASS_1&ok=1',
        },
      ],
    });
    expect(find.text('Screen Load'), findsOneWidget);
    await tester.tap(find.text('Screen Load'));
    await tester.pumpAndSettle();
    expect(find.textContaining('/outbox?'), findsOneWidget);
    expect(find.textContaining('SYNTH_PASS_1'), findsNothing);
    expect(find.textContaining('api.example.com'), findsNothing);
  });

  testWidgets('Hide background keeps expansion', (tester) async {
    await _pump(tester, _session());
    await tester.tap(find.text('Home'));
    await tester.pumpAndSettle();
    expect(find.text('Screen Load'), findsWidgets);
    await tester.tap(find.text('Hide background'));
    await tester.pumpAndSettle();
    expect(find.text('Screen Load'), findsWidgets);
    await tester.tap(find.text('Hide background'));
    await tester.pumpAndSettle();
    expect(find.text('Screen Load'), findsWidgets);
  });

  testWidgets('empty visits are compact and hide under filters',
      (tester) async {
    await _pump(tester, {
      'id': 'empty-visit',
      'startedAt': _at(0),
      'screenTrail': [
        {'route': '/home_screen', 'navigationType': 'push', 'at': _at(0)},
        {'route': '/checkout_screen', 'navigationType': 'push', 'at': _at(20)},
      ],
      'events': [_req('1', '/api/pay', 21, method: 'POST', status: 500)],
    });
    expect(find.text('Home'), findsOneWidget);
    expect(find.text('Checkout'), findsOneWidget);
    expect(find.byIcon(Icons.expand_more), findsNothing);

    await tester.tap(find.text('Errors & Slow only'));
    await tester.pumpAndSettle();
    expect(find.text('Home'), findsNothing);
    expect(find.text('Checkout'), findsOneWidget);
  });

  testWidgets('collapsed card shows two outcome chips and +N', (tester) async {
    await _pump(tester, {
      'id': 'chips',
      'startedAt': _at(0),
      'screenTrail': [
        {'route': '/home_screen', 'navigationType': 'push', 'at': _at(0)},
        {'route': '/checkout_screen', 'navigationType': 'push', 'at': _at(20)},
      ],
      'events': [
        _req('a', '/api/alpha', 1, method: 'POST'),
        _req('b', '/api/beta', 2, method: 'POST'),
        _req('c', '/api/gamma', 3, method: 'POST'),
        _req('d', '/api/delta', 4, method: 'POST'),
        _req('e', '/api/orders', 21,
            method: 'POST', status: 503, error: 'upstream exploded'),
      ],
    });
    expect(find.text('POST alpha'), findsNothing);
    expect(find.text('gamma ✓'), findsOneWidget);
    expect(find.text('delta ✓'), findsOneWidget);
    expect(find.text('+2'), findsOneWidget);
    expect(find.text('alpha ✓'), findsNothing);
    expect(find.text('beta ✓'), findsNothing);

    await tester.tap(find.text('Home'));
    await tester.pumpAndSettle();
    expect(find.text('POST alpha'), findsOneWidget);
    expect(find.text('gamma ✓'), findsOneWidget);
    expect(find.text('delta ✓'), findsOneWidget);
  });

  testWidgets('outcome chips wrap without overflow at narrow width',
      (tester) async {
    await _pump(
      tester,
      {
        'id': 'narrow-chips',
        'startedAt': _at(0),
        'screenTrail': [
          {'route': '/home_screen', 'navigationType': 'push', 'at': _at(0)},
          {
            'route': '/checkout_screen',
            'navigationType': 'push',
            'at': _at(20)
          },
        ],
        'events': [
          _req('a', '/api/a-very-long-write-name', 1, method: 'POST'),
          _req('b', '/api/another-long-write-name', 2, method: 'POST'),
          _req('c', '/api/third-long-write-name', 3, method: 'POST'),
          _req('e', '/api/orders', 21, method: 'POST', status: 503),
        ],
      },
      size: const Size(320, 2000),
    );
    expect(find.text('+1'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Home'));
    await tester.pumpAndSettle();
    expect(find.text('POST a-very-long-write-name'), findsOneWidget);
  });

  testWidgets('labels elapsed time and unions overlapping request durations',
      (tester) async {
    await _pump(tester, {
      'id': 's-dur',
      'startedAt': _at(0),
      'screenTrail': [
        {'route': '/home_screen', 'navigationType': 'push', 'at': _at(0)},
      ],
      'events': [
        {
          ..._req('a', '/api/a', 0, ms: 1000),
          'occurredAt':
              _t0.add(const Duration(milliseconds: 1000)).toIso8601String(),
        },
        {
          ..._req('b', '/api/b', 0, ms: 1000),
          'occurredAt':
              _t0.add(const Duration(milliseconds: 1400)).toIso8601String(),
        },
      ],
    });
    expect(find.textContaining('elapsed'), findsWidgets);
    expect(find.textContaining('requests 1.4s'), findsWidgets);
  });
}
