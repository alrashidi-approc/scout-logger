import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:scout_dashboard/screens/access_denied_screen.dart';
import 'package:scout_dashboard/services/auth_service.dart';
import 'package:scout_dashboard/services/project_access_service.dart';
import 'package:scout_dashboard/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({'scout_auth_token': 'tok'});
    AuthService.instance.debugPrimeSession(
      token: 'tok',
      user: {'email': 'user@example.com', 'globalRole': 'user'},
    );
    ProjectAccessService.instance.debugReplaceRoles({'other': 'member'}, loaded: true);
  });

  tearDown(() async {
    await AuthService.instance.logout(silent: true);
    ProjectAccessService.instance.clear();
  });

  testWidgets('Switch account logs out then lands on /login (not /projects)', (tester) async {
    final router = GoRouter(
      initialLocation: '/access-denied?project=pid-1',
      routes: [
        GoRoute(
          path: '/access-denied',
          builder: (_, state) => AccessDeniedScreen(
            projectId: state.uri.queryParameters['project'],
          ),
        ),
        GoRoute(path: '/login', builder: (_, __) => const Text('LOGIN_PAGE')),
        GoRoute(path: '/projects', builder: (_, __) => const Text('PROJECTS_PAGE')),
      ],
      // Mirror production: logged-in users hitting /login bounce to /projects
      // unless logout ran first.
      redirect: (context, state) {
        if (AuthService.instance.isLoggedIn && state.matchedLocation.startsWith('/login')) {
          return '/projects';
        }
        return null;
      },
    );

    await tester.pumpWidget(
      MaterialApp.router(
        theme: AppTheme.light(),
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();

    expect(AuthService.instance.isLoggedIn, isTrue);
    expect(find.text('Switch account'), findsOneWidget);

    await tester.tap(find.text('Switch account'));
    await tester.pumpAndSettle();

    expect(AuthService.instance.isLoggedIn, isFalse);
    expect(ProjectAccessService.instance.loaded, isFalse);
    expect(find.text('LOGIN_PAGE'), findsOneWidget);
    expect(find.text('PROJECTS_PAGE'), findsNothing);
  });
}
