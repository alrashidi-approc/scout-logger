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
import 'package:scout_dashboard/utils/date_range.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('user profile loads with the selected period', (tester) async {
    SharedPreferences.setMockInitialValues({});
    AppConfig.debugInstall();
    ScreenCache.instance.clear();
    await PeriodState.instance.setPeriod(const PeriodFilter.days(1));

    String? days;
    final api = ScoutApi(
      client: MockClient((req) async {
        if (req.url.path.endsWith('/users/u1')) days = req.url.queryParameters['days'];
        return http.Response(
          jsonEncode({
            'ok': true,
            'user': {'userId': 'u1', 'eventCount': 0, 'errorCount': 0, 'crashCount': 0, 'sessionCount': 0},
            'sessions': [],
            'events': [],
            'screens': [],
            'settings': {},
            'pagination': {'hasMore': false},
          }),
          200,
        );
      }),
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: UserDetailScreen(projectId: 'p1', userId: 'u1', api: api)),
    ));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(days, '1');
  });
}
