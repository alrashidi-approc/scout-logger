import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:scout_dashboard/config/app_config.dart';
import 'package:scout_dashboard/screens/problems_screen.dart';
import 'package:scout_dashboard/services/api_client.dart';
import 'package:scout_dashboard/utils/project_nav.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AppConfig.debugInstall();
  });

  test('Problems is not a primary nav item (Labs / route only after T-13)', () {
    final items = projectNavItems(wafVisible: true, apiHitsVisible: true);
    expect(items.any((e) => e.suffix == '/problems'), isFalse);
    expect(items.map((e) => e.label).toList(),
        containsAll(['Issues', 'Settings']));
  });

  testWidgets('label buttons mark real, false alarm, duplicate, not actionable',
      (tester) async {
    String? labeled;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ProblemLabelBar(
          onLabel: (label) => labeled = label,
        ),
      ),
    ));

    expect(find.textContaining('Shadow'), findsWidgets);
    await tester.tap(find.text('Useful'));
    expect(labeled, 'real');
    await tester.tap(find.text('Not useful'));
    expect(labeled, 'false_alarm');
    await tester.tap(find.text('Duplicate'));
    expect(labeled, 'duplicate');
    await tester.tap(find.text('Not actionable'));
    expect(labeled, 'not_actionable');
  });

  testWidgets('selected label uses a filled button', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ProblemLabelBar(selected: 'real', onLabel: (_) {}),
      ),
    ));
    expect(find.widgetWithText(FilledButton, 'Useful'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, 'Not useful'), findsOneWidget);
  });

  testWidgets('unlabeled filter and patterns tab show precision progress',
      (tester) async {
    final api = ScoutApi(
      client: MockClient((req) async {
        if (req.url.path.endsWith('/problems')) {
          return http.Response(
            jsonEncode({
              'ok': true,
              'problems': [
                {
                  'id': 'a',
                  'detector': 'repeat_request',
                  'title': 'Repeat A',
                  'severity': 'medium',
                  'status': 'open',
                  'patternVer': 2,
                  'firstDetectedAt': '2026-12-31T08:00:00Z',
                  'lastDetectedAt': '2026-12-31T09:00:00Z',
                  'payload': {},
                },
                {
                  'id': 'b',
                  'detector': 'repeat_request',
                  'title': 'Repeat B',
                  'severity': 'medium',
                  'label': 'real',
                  'status': 'open',
                  'patternVer': 2,
                  'payload': {},
                },
              ],
            }),
            200,
          );
        }
        if (req.url.path.endsWith('/patterns')) {
          return http.Response(
            jsonEncode({
              'ok': true,
              'patterns': [
                {
                  'id': 'repeat_request',
                  'status': 'shadow',
                  'precision': 0.5,
                  'labeled': 4,
                  'useful': 2,
                  'notUseful': 1,
                  'notActionable': 1,
                  'duplicate': 0,
                  'daysOnVersion': 3,
                  'missing': [
                    'needs 6 more labels',
                    'needs 0.8 precision',
                    'needs 11 more days'
                  ],
                },
              ],
            }),
            200,
          );
        }
        return http.Response('{"ok":false}', 404);
      }),
    );
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: ProblemsScreen(projectId: 'p1', api: api))));
    await tester.pump();
    expect(find.text('Labeled 1 of 2'), findsOneWidget);
    expect(find.textContaining('Repeat A'), findsOneWidget);
    expect(find.textContaining('Repeat B'), findsOneWidget);
    expect(find.textContaining('First seen'), findsWidgets);
    expect(find.text('v2'), findsWidgets);
    expect(find.text('open'), findsWidgets);
    await tester.tap(find.text('Unlabeled'));
    await tester.pump();
    expect(find.textContaining('Repeat A'), findsOneWidget);
    expect(find.textContaining('Repeat B'), findsNothing);
    await tester.tap(find.text('Patterns'));
    await tester.pump();
    expect(find.textContaining('precision 0.50'), findsOneWidget);
    expect(find.textContaining('labeled 4 / 10'), findsOneWidget);
    expect(find.textContaining('needs 6 more labels'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpWidget(const SizedBox());
  });
}
