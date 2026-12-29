import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:scout_dashboard/config/app_config.dart';
import 'package:scout_dashboard/screens/session_detail_screen.dart';
import 'package:scout_dashboard/services/api_client.dart';
import 'package:scout_dashboard/services/screen_cache.dart';
import 'package:scout_dashboard/utils/identity_mode_cache.dart';
import 'package:scout_dashboard/widgets/affected_users_panel.dart';
import 'package:scout_dashboard/widgets/shell.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    AppConfig.debugInstall();
    ScreenCache.instance.clear();
    invalidateIdentityMode();
  });

  test('sessionLastActive uses the latest valid timestamp', () {
    final last = sessionLastActive({
      'startedAt': '2026-01-01T10:00:00.000Z',
      'lastSeenAt': '2026-01-01T10:00:05.000Z',
      'events': [
        {'occurredAt': '2026-01-01T10:00:20.000Z'},
      ],
      'timeline': [
        {'at': '2026-01-01T09:00:00.000Z'},
        {'timestamp': '2026-01-01T10:00:25.000Z'},
      ],
      'screenTrail': [
        {'time': 'not-a-date'},
      ],
    });
    expect(last, DateTime.parse('2026-01-01T10:00:25.000Z'));
  });

  test('cachedProjectName reads the projects list', () {
    ScreenCache.instance.write(screenCacheKey('projects'), [
      {'id': 'p1', 'name': 'Alpha'},
    ]);
    expect(cachedProjectName('p1'), 'Alpha');
    expect(cachedProjectName('missing'), isNull);
  });

  testWidgets('affected users settle to masked view on timeout', (tester) async {
    final hang = Completer<http.Response>();
    final api = ScoutApi(
      client: MockClient((_) => hang.future),
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: AffectedUsersPanel(
          projectId: 'p-timeout',
          api: api,
          users: const [
            {'userId': 'user-123456', 'email': 'hidden@example.com'},
          ],
        ),
      ),
    ));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.pump(const Duration(seconds: 11));
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Reveal'), findsNothing);
    expect(find.textContaining('hidden@example.com'), findsNothing);
  });

  testWidgets('affected users stay masked when settings fail', (tester) async {
    final api = ScoutApi(
      client: MockClient((_) async => http.Response('{"ok":false}', 500)),
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: AffectedUsersPanel(
          projectId: 'p-fail',
          api: api,
          users: const [
            {'userId': 'user-123456', 'email': 'hidden@example.com'},
          ],
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Reveal'), findsNothing);
    expect(find.textContaining('hidden@example.com'), findsNothing);
  });
}
