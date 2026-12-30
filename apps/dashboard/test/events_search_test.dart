import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:scout_dashboard/config/app_config.dart';
import 'package:scout_dashboard/screens/events_screen.dart';
import 'package:scout_dashboard/services/api_client.dart';
import 'package:scout_dashboard/services/environment_state.dart';
import 'package:scout_dashboard/services/period_state.dart';
import 'package:scout_dashboard/services/screen_cache.dart';
import 'package:shared_preferences/shared_preferences.dart';

http.Response _page(List<Map<String, dynamic>> events) => http.Response(
      jsonEncode({
        'ok': true,
        'view': 'all',
        'events': events,
        'groups': [],
        'pagination': {
          'total': events.length,
          'limit': 50,
          'offset': 0,
          'hasMore': false,
        },
      }),
      200,
    );

Map<String, dynamic> _event(String id, String message) => {
      'id': id,
      'type': 'log',
      'occurredAt': '2026-01-01T10:00:00.000Z',
      'message': message,
      'level': 'info',
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    AppConfig.debugInstall();
    ScreenCache.instance.clear();
    await PeriodState.instance.load();
    await PeriodState.instance.setPeriod(PeriodState.defaultPeriod);
    EnvironmentState.instance.bindProject('p1');
  });

  Future<void> pumpEvents(WidgetTester tester, ScoutApi api) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(
      initialLocation: '/p/p1/events',
      routes: [
        GoRoute(
          path: '/p/:id/events',
          builder: (_, state) => Scaffold(
            body: EventsScreen(
              projectId: state.pathParameters['id']!,
              api: api,
              initialView: 'all',
            ),
          ),
        ),
      ],
    );
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pump();
  }

  Future<void> search(WidgetTester tester, String query) async {
    await tester.enterText(find.byType(TextField).first, query);
    await tester.testTextInput.receiveAction(TextInputAction.done);
  }

  testWidgets('failed search clears old rows and shows retry', (tester) async {
    var calls = 0;
    final api = ScoutApi(
      client: MockClient((req) async {
        if (req.url.path.contains('/facets')) {
          return http.Response(jsonEncode({'ok': true}), 200);
        }
        if (!req.url.path.endsWith('/events')) {
          return http.Response('{"ok":false}', 404);
        }
        calls++;
        if (calls == 1) return _page([_event('e1', 'first hit')]);
        return http.Response(
          jsonEncode(
              {'ok': false, 'error': 'Search timed out, narrow the period'}),
          503,
        );
      }),
    );
    await pumpEvents(tester, api);
    await tester.pumpAndSettle();
    expect(find.text('first hit'), findsOneWidget);

    await search(tester, 'checkout');
    await tester.pumpAndSettle();
    expect(find.text('first hit'), findsNothing);
    expect(find.textContaining('Retry'), findsWidgets);
    expect(find.textContaining('Narrow the period'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 800));
  });

  testWidgets('late response from an older request is ignored', (tester) async {
    final first = Completer<http.Response>();
    var eventCalls = 0;
    final api = ScoutApi(
      client: MockClient((req) async {
        if (req.url.path.contains('/facets')) {
          return http.Response(jsonEncode({'ok': true}), 200);
        }
        if (!req.url.path.endsWith('/events')) {
          return http.Response('{"ok":false}', 404);
        }
        eventCalls++;
        if (eventCalls == 1) return first.future;
        return _page([_event('e2', 'second hit')]);
      }),
    );
    await pumpEvents(tester, api);
    await tester.pump();
    await search(tester, 'later');
    await tester.pump();
    first.complete(_page([_event('e1', 'stale hit')]));
    await tester.pumpAndSettle();
    expect(find.text('stale hit'), findsNothing);
    expect(find.text('second hit'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 800));
  });
}
