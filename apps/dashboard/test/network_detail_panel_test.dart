import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/utils/event_view.dart';
import 'package:scout_dashboard/widgets/event_detail_widgets.dart';

Future<void> _pump(WidgetTester tester, Map<String, dynamic> event) => tester.pumpWidget(
      MaterialApp(home: Scaffold(body: SingleChildScrollView(child: NetworkReadablePanel(view: EventView(event))))),
    );

Map<String, dynamic> _event(Map<String, dynamic> network) => {
      'type': 'network',
      'message': 'network',
      'payload': {'network': network},
    };

void main() {
  testWidgets('timeout without body shows request line, kind, and timings', (tester) async {
    await _pump(
      tester,
      _event({
        'method': 'POST',
        'url': 'https://api.example.com/pay',
        'hasResponse': false,
        'errorType': 'receiveTimeout',
        'error': 'Receive timeout',
        'durationMs': 15000,
        'failure': {
          'kind': 'receive_timeout',
          'phase': 'wait',
          'exception': 'DioException',
          'timings': {'totalMs': 15000, 'ttfbMs': 14900},
          'connectivity': {'type': 'wifi', 'isOnline': true},
        },
        'curl': 'curl -X POST https://api.example.com/pay',
      }),
    );

    expect(find.textContaining('POST'), findsWidgets);
    expect(find.textContaining('api.example.com'), findsWidgets);
    expect(find.textContaining('Receive timeout'), findsWidgets);
    expect(find.textContaining('receive_timeout'), findsWidgets);
    expect(find.textContaining('DioException'), findsWidgets);
    expect(find.textContaining('wifi'), findsWidgets);
    expect(find.textContaining('15000'), findsWidgets);
    expect(find.text('Copy cURL'), findsOneWidget);
    expect(find.textContaining('masked'), findsNothing);
  });

  testWidgets('404 with JSON body shows status, headers, and masked badge when flagged', (tester) async {
    await _pump(
      tester,
      _event({
        'method': 'GET',
        'url': 'https://api.example.com/missing',
        'statusCode': 404,
        'hasResponse': true,
        'response': {
          'statusCode': 404,
          'headers': {'content-type': 'application/json', 'server': 'nginx'},
          'body': '{"error":"missing"}',
        },
        'failure': {
          'kind': 'http_error',
          'reason': 'Not Found',
          'responseHeaders': {'content-type': 'application/json', 'server': 'nginx'},
          'timings': {'totalMs': 40},
        },
        'bodyMasked': true,
      }),
    );

    expect(find.textContaining('404 Not Found'), findsWidgets);
    expect(find.textContaining('nginx'), findsWidgets);
    expect(find.textContaining('missing'), findsWidgets);
    expect(find.textContaining('masked'), findsWidgets);
  });

  testWidgets('DNS failure offline shows kind, errno, and connectivity none', (tester) async {
    await _pump(
      tester,
      _event({
        'method': 'GET',
        'url': 'https://mobileserver.epa.gov.kw/x',
        'hasResponse': false,
        'error': "SocketException: Failed host lookup: 'mobileserver.epa.gov.kw'",
        'failure': {
          'kind': 'dns_lookup_failed',
          'phase': 'dns',
          'exception': 'SocketException',
          'osErrno': 8,
          'osMessage': 'nodename nor servname provided',
          'connectivity': {'type': 'none', 'isOnline': false},
          'timings': {'totalMs': 12},
        },
      }),
    );

    expect(find.textContaining('DNS lookup failed'), findsWidgets);
    expect(find.textContaining('SocketException'), findsWidgets);
    expect(find.textContaining('8'), findsWidgets);
    expect(find.textContaining('none'), findsWidgets);
  });

  testWidgets('old events without failure still render', (tester) async {
    await _pump(
      tester,
      _event({
        'method': 'GET',
        'url': 'https://api.example.com/pay',
        'statusCode': 500,
        'hasResponse': true,
        'error': 'timeout',
      }),
    );

    expect(find.textContaining('GET'), findsWidgets);
    expect(find.textContaining('/pay'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
