import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:scout_dashboard/config/app_config.dart';
import 'package:scout_dashboard/screens/user_detail_screen.dart';
import 'package:scout_dashboard/services/api_client.dart';
import 'package:scout_dashboard/services/period_state.dart';
import 'package:scout_dashboard/services/screen_cache.dart';
import 'package:scout_dashboard/utils/screen_load.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    AppConfig.debugInstall();
    ScreenCache.instance.clear();
    await PeriodState.instance.load();
    await PeriodState.instance.setPeriod(PeriodState.defaultPeriod);
  });

  test('fetchUser times out instead of hanging', () {
    fakeAsync((async) {
      final api = ScoutApi(
        client: MockClient((_) async {
          await Future<void>.delayed(const Duration(seconds: 40));
          return http.Response('{"ok":true,"user":{}}', 200);
        }),
      );
      Object? error;
      api.fetchUser('p1', 'u1').then((_) {}, onError: (e) => error = e);
      async.elapse(const Duration(seconds: 26));
      expect(error, isA<ScreenLoadTimeout>());
    });
  });

  testWidgets('shows user requests while the profile call is still pending', (tester) async {
    final profile = Completer<http.Response>();
    final api = ScoutApi(
      client: MockClient((req) async {
        final path = req.url.path;
        if (path.endsWith('/settings')) {
          return http.Response(jsonEncode({'ok': true, 'settings': {'identityMode': 'hashed'}}), 200);
        }
        if (path.endsWith('/users/u1')) return profile.future;
        if (path.endsWith('/sessions')) {
          return http.Response(jsonEncode({'ok': true, 'sessions': [], 'pagination': {'hasMore': false}}), 200);
        }
        if (path.endsWith('/events')) {
          return http.Response(
            jsonEncode({
              'ok': true,
              'events': [
                {
                  'id': 'e1',
                  'occurredAt': '2026-12-24T06:00:00.000Z',
                  'statusCode': '200',
                  'networkUrl': 'https://api.x/pay',
                  'route': '/checkout',
                },
              ],
              'pagination': {'hasMore': false},
            }),
            200,
          );
        }
        if (path.endsWith('/screens')) {
          return http.Response(jsonEncode({'ok': true, 'screens': []}), 200);
        }
        return http.Response('{"ok":false}', 404);
      }),
    );

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: UserDetailScreen(projectId: 'p1', userId: 'u1', api: api)),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.textContaining('https://api.x/pay'), findsOneWidget);
    expect(find.text('Requests'), findsWidgets);

    profile.complete(http.Response(
      jsonEncode({
        'ok': true,
        'user': {'userId': 'u1', 'eventCount': 1, 'errorCount': 0, 'crashCount': 0, 'sessionCount': 0},
      }),
      200,
    ));
    await tester.pump();
  });
}
