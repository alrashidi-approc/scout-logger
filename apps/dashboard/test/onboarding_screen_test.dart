import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:scout_dashboard/config/app_config.dart';
import 'package:scout_dashboard/screens/onboarding_screen.dart';
import 'package:scout_dashboard/services/api_client.dart';
import 'package:scout_dashboard/widgets/page_header.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AppConfig.debugInstall();
  });

  http.Response scanResponse(String status, {Object progress = 0, String? error, bool hasReport = false, String? phase}) =>
      http.Response(
        jsonEncode({
          'ok': true,
          'status': status,
          'progress': progress,
          'error': error,
          'hasReport': hasReport,
          if (phase != null) 'cursor': {'phase': phase},
        }),
        200,
      );

  testWidgets('silent poll while queued does not show the refresh shimmer', (tester) async {
    var calls = 0;
    var reportCalls = 0;
    final pending = Completer<http.Response>();
    final api = ScoutApi(
      client: MockClient((req) async {
        if (req.url.path.endsWith('/onboarding/scan')) {
          calls++;
          return calls == 1 ? scanResponse('queued') : pending.future;
        }
        if (req.url.path.endsWith('/onboarding/report')) reportCalls++;
        return http.Response('{"ok":false}', 404);
      }),
    );
    await tester.pumpWidget(MaterialApp(home: OnboardingScreen(projectId: 'p1', api: api)));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();

    expect(calls, 2);
    final body = tester.widget<AsyncScreenBody>(find.byType(AsyncScreenBody));
    expect(body.refreshing, isFalse);
    expect(body.loading, isFalse);
    expect(find.byType(ScoutRefreshShimmer), findsNothing);

    pending.complete(http.Response('{"ok":false}', 500));
    await tester.pump();
    expect(find.text('Waiting to start…'), findsOneWidget);
    expect(reportCalls, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('queued scan without a report shows progress instead of empty sections', (tester) async {
    var response = scanResponse('queued');
    final api = ScoutApi(
      client: MockClient((req) async {
        if (req.url.path.endsWith('/onboarding/scan')) return response;
        return http.Response('{"ok":false}', 404);
      }),
    );
    await tester.pumpWidget(MaterialApp(home: OnboardingScreen(projectId: 'p1', api: api)));
    await tester.pump();

    expect(find.text('Scan in progress'), findsOneWidget);
    expect(find.text('Status: queued · 0%'), findsOneWidget);
    expect(find.text('Waiting to start…'), findsOneWidget);
    expect(find.textContaining('Sessions 0'), findsNothing);

    response = scanResponse('failed', error: 'boom');
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.text('boom'), findsOneWidget);
    expect(find.text('Scan in progress'), findsNothing);
  });

  testWidgets('older report stays below the progress panel during a new scan', (tester) async {
    var status = 'running';
    var reportCalls = 0;
    final api = ScoutApi(
      client: MockClient((req) async {
        if (req.url.path.endsWith('/onboarding/scan')) return scanResponse(status, progress: 0.4, hasReport: true);
        reportCalls++;
        return http.Response(jsonEncode({'ok': true, 'report': {'health': {'sessions': 7}}}), 200);
      }),
    );
    await tester.pumpWidget(MaterialApp(home: OnboardingScreen(projectId: 'p1', api: api)));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();

    expect(find.text('Status: running · 40%'), findsOneWidget);
    expect(find.textContaining('Sessions 7'), findsOneWidget);
    expect(reportCalls, 1);

    status = 'done';
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.text('Scan in progress'), findsNothing);
    expect(find.textContaining('Sessions 7'), findsOneWidget);
    expect(reportCalls, 2);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('onboarding report shows scan CTA and critical screens link', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: OnboardingScreen(
        projectId: 'p1',
        report: const {
          'screens': {'count': 12},
          'candidates': [],
          'noise': [],
          'incidents': [],
          'topProblems': [],
          'health': {'sessions': 0, 'badRate': 0, 'crashFree': 1, 'topFailingRoutes': []},
          'signals': {},
          'flows': [],
          'clusters': {'openIssues': 0, 'clusterCount': 0, 'top': [], 'mergeSuggestions': []},
          'stuckMarkers': [],
        },
        onScan: () {},
      ),
    ));
    expect(find.text('Scan last 30 days'), findsOneWidget);
    expect(find.textContaining('choose which are critical'), findsOneWidget);
  });

  for (final sample in [
    (progress: 0.1, label: '10%'),
    (progress: '0.1', label: '10%'),
    (progress: 10, label: '10%'),
    (progress: 1, label: '100%'),
  ]) {
    testWidgets('progress ${sample.progress} shows ${sample.label} and matching bar', (tester) async {
      final api = ScoutApi(
        client: MockClient((req) async {
          if (req.url.path.endsWith('/onboarding/scan')) {
            return scanResponse('running', progress: sample.progress, phase: 'sessions');
          }
          return http.Response('{"ok":false}', 404);
        }),
      );
      await tester.pumpWidget(MaterialApp(home: OnboardingScreen(projectId: 'p1', api: api)));
      await tester.pump();
      expect(find.textContaining(sample.label), findsWidgets);
      expect(find.textContaining('sessions'), findsWidgets);
      final bar = tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator));
      expect(bar.value, sample.label == '100%' ? 1 : 0.1);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 3));
    });
  }
}
