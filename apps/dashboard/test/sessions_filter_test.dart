import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:scout_dashboard/config/app_config.dart';
import 'package:scout_dashboard/screens/sessions_screen.dart';
import 'package:scout_dashboard/services/api_client.dart';
import 'package:scout_dashboard/services/period_state.dart';
import 'package:scout_dashboard/services/screen_cache.dart';
import 'package:scout_dashboard/utils/date_range.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> _session(String id) => {
      'id': id,
      'startedAt': '2026-01-01T10:00:00.000Z',
      'endedAt': '2026-01-01T10:01:00.000Z',
      'durationMs': 60000,
      'isActive': false,
    };

http.Response _page(List<Map<String, dynamic>> sessions,
        {bool hasMore = false, String? cursor, bool scanLimited = false}) =>
    http.Response(
      jsonEncode({
        'ok': true,
        'sessions': sessions,
        if (scanLimited) 'scanLimited': true,
        'pagination': {
          'hasMore': hasMore,
          if (cursor != null) 'nextCursor': cursor,
        },
      }),
      200,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    AppConfig.debugInstall();
    ScreenCache.instance.clear();
    await PeriodState.instance.load();
    await PeriodState.instance.setPeriod(const PeriodFilter.days(7));
  });

  Future<void> pump(
    WidgetTester tester,
    ScoutApi api, {
    PeriodFilter period = const PeriodFilter.days(7),
    bool router = false,
  }) async {
    tester.view.physicalSize = const Size(1200, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final screen = SessionsScreen(
      projectId: 'p1',
      initialPeriod: period,
      api: api,
    );
    await tester.pumpWidget(router
        ? MaterialApp.router(
            routerConfig: GoRouter(
              initialLocation:
                  '/p/p1/sessions?${period.toQuery().entries.map((e) => '${e.key}=${e.value}').join('&')}',
              routes: [
                GoRoute(
                  path: '/p/:pid/sessions',
                  builder: (_, state) => Scaffold(
                    body: SessionsScreen(
                      projectId: state.pathParameters['pid']!,
                      initialPeriod:
                          PeriodFilter.parse(state.uri.queryParameters),
                      api: api,
                    ),
                  ),
                ),
                GoRoute(
                  path: '/p/:pid/sessions/:sid',
                  builder: (_, __) => const SizedBox(),
                ),
              ],
            ),
          )
        : MaterialApp(home: Scaffold(body: screen)));
    await tester.pumpAndSettle();
  }

  testWidgets('applying a screen filter reloads sessions', (tester) async {
    final seen = <String>[];
    final api = ScoutApi(client: MockClient((req) async {
      if (req.url.path.endsWith('/friction')) {
        return http.Response(jsonEncode({'ok': true, 'sessions': []}), 200);
      }
      if (!req.url.path.endsWith('/sessions')) {
        return http.Response('{"ok":false}', 404);
      }
      seen.add(req.url.query);
      final screen = req.url.queryParameters['screen'];
      return _page([
        _session(screen == null || screen.isEmpty ? 'all-1' : 'hit-1'),
      ]);
    }));
    await pump(tester, api);
    expect(find.textContaining('all-1'), findsNothing);
    expect(find.byType(ListTile), findsOneWidget);

    await tester.enterText(find.byType(TextField).at(0), 'checkout');
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(seen.any((q) => q.contains('screen=checkout')), isTrue);
    expect(find.byType(ListTile), findsOneWidget);
  });

  testWidgets('load more keeps active filters', (tester) async {
    final seen = <Uri>[];
    final api = ScoutApi(client: MockClient((req) async {
      if (req.url.path.endsWith('/friction')) {
        return http.Response(jsonEncode({'ok': true, 'sessions': []}), 200);
      }
      seen.add(req.url);
      final cursor = req.url.queryParameters['cursor'];
      if (cursor == null) {
        return _page([_session('page-1')], hasMore: true, cursor: 'f:next');
      }
      return _page([_session('page-2')]);
    }));
    await pump(tester, api);
    await tester.enterText(find.byType(TextField).at(1), '/pay');
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Load more'));
    await tester.pumpAndSettle();
    expect(find.byType(ListTile), findsNWidgets(2));
    expect(
        seen.where((u) => u.queryParameters['endpoint'] == '/pay').length, 2);
    expect(seen.last.queryParameters['cursor'], 'f:next');
  });

  testWidgets('cache keys differ by filter', (tester) async {
    var calls = 0;
    final api = ScoutApi(client: MockClient((req) async {
      if (req.url.path.endsWith('/friction')) {
        return http.Response(jsonEncode({'ok': true, 'sessions': []}), 200);
      }
      calls++;
      return _page([_session('c$calls')]);
    }));
    await pump(tester, api);
    expect(calls, 1);
    await tester.enterText(find.byType(TextField).at(2), 'abcd');
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(calls, 2);
    await tester.tap(find.text('Clear filters'));
    await tester.pumpAndSettle();
    expect(find.byType(ListTile), findsOneWidget);
  });

  testWidgets('filter error clears rows and shows retry', (tester) async {
    var sessionCalls = 0;
    final api = ScoutApi(client: MockClient((req) async {
      if (req.url.path.endsWith('/friction')) {
        return http.Response(jsonEncode({'ok': true, 'sessions': []}), 200);
      }
      sessionCalls++;
      if (sessionCalls == 1) return _page([_session('keep-1')]);
      return http.Response(
          jsonEncode(
              {'ok': false, 'error': 'Choose a period of 7 days or less'}),
          422);
    }));
    await pump(tester, api);
    expect(find.byType(ListTile), findsOneWidget);
    await tester.enterText(find.byType(TextField).at(0), 'checkout');
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(find.byType(ListTile), findsNothing);
    expect(find.textContaining('Retry'), findsWidgets);
  });

  ScoutApi sessionsApi(void Function(Uri uri) onSessions) =>
      ScoutApi(client: MockClient((req) async {
        if (req.url.path.endsWith('/friction')) {
          return http.Response(jsonEncode({'ok': true, 'sessions': []}), 200);
        }
        if (!req.url.path.endsWith('/sessions')) {
          return http.Response('{"ok":false}', 404);
        }
        onSessions(req.url);
        return _page([_session('s1')]);
      }));

  testWidgets('auto-search then Apply sends one request', (tester) async {
    var calls = 0;
    await pump(tester, sessionsApi((_) => calls++));
    expect(calls, 1);
    await tester.enterText(find.byType(TextField).at(0), 'checkout');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(calls, 2);
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(calls, 2);
  });

  testWidgets('Apply before debounce sends one request', (tester) async {
    var calls = 0;
    await pump(tester, sessionsApi((_) => calls++));
    await tester.enterText(find.byType(TextField).at(0), 'checkout');
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(calls, 2);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(calls, 2);
  });

  testWidgets('refresh sends another request', (tester) async {
    var calls = 0;
    await pump(tester, sessionsApi((_) => calls++));
    expect(calls, 1);
    await tester.tap(find.byIcon(Icons.refresh));
    await tester.pumpAndSettle();
    expect(calls, 2);
  });

  testWidgets('short session id shows a hint and does not request',
      (tester) async {
    var calls = 0;
    await pump(tester, sessionsApi((_) => calls++));
    await tester.enterText(find.byType(TextField).at(2), 'ab');
    await tester.pump();
    expect(find.textContaining('4–64'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(calls, 1);
    await tester.enterText(find.byType(TextField).at(2), 'abcd');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(calls, 2);
  });

  testWidgets('30d loads without filters and blocks filters', (tester) async {
    var calls = 0;
    Uri? last;
    await PeriodState.instance.setPeriod(const PeriodFilter.days(30));
    await pump(
      tester,
      sessionsApi((uri) {
        calls++;
        last = uri;
      }),
      period: const PeriodFilter.days(30),
      router: true,
    );
    expect(calls, 1);
    await tester.enterText(find.byType(TextField).at(0), 'checkout');
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(find.text('Session filters work with periods up to 7 days.'),
        findsOneWidget);
    expect(find.textContaining('Retry'), findsNothing);

    calls = 0;
    await tester.tap(find.text('Use last 7 days'));
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(last?.queryParameters['screen'], 'checkout');
    expect(last?.queryParameters['days'], '7');
  });

  testWidgets('30d hide-empty alone shows the period hint', (tester) async {
    var calls = 0;
    await PeriodState.instance.setPeriod(const PeriodFilter.days(30));
    await pump(tester, sessionsApi((_) => calls++),
        period: const PeriodFilter.days(30));
    expect(calls, 1);
    await tester.tap(find.text('Hide empty / 0s'));
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(find.text('Session filters work with periods up to 7 days.'),
        findsOneWidget);
  });
}
