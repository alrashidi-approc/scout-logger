import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/services/auth_service.dart';
import 'package:scout_dashboard/services/project_access_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AuthService.instance.logout(silent: true);
    ProjectAccessService.instance.clear();
  });

  test('rolesFromProjects coerces id to string and defaults role', () {
    final roles = rolesFromProjects([
      {'id': 'abc', 'role': 'owner'},
      {'id': 42}, // non-String JSON id
      {'id': '', 'role': 'member'},
      {'name': 'no-id'},
    ]);
    expect(roles, {'abc': 'owner', '42': 'member'});
  });

  test('isAccessDeniedStatus treats 404/403 as no membership', () {
    expect(isAccessDeniedStatus(404), isTrue);
    expect(isAccessDeniedStatus(403), isTrue);
    expect(isAccessDeniedStatus(401), isFalse);
    expect(isAccessDeniedStatus(500), isFalse);
    expect(isAccessDeniedStatus(null), isFalse);
  });

  test('canAccess uses seeded membership; clear wipes it', () {
    final access = ProjectAccessService.instance;
    AuthService.instance.debugPrimeSession(token: 't');
    access.debugReplaceRoles({'pid-1': 'member'});

    expect(access.isResolved('pid-1'), isTrue);
    expect(access.canAccess('pid-1'), isTrue);
    expect(access.isResolved('other'), isFalse);
    expect(access.canAccess('other'), isFalse);

    access.clear();
    expect(access.isResolved('pid-1'), isFalse);
    expect(access.canAccess('pid-1'), isFalse);
  });

  test('denied project is resolved but not accessible', () {
    final access = ProjectAccessService.instance;
    AuthService.instance.debugPrimeSession(token: 't');
    access.debugMarkDenied('pid-1');

    expect(access.isResolved('pid-1'), isTrue);
    expect(access.canAccess('pid-1'), isFalse);
  });

  test('admin bypasses membership map and is always resolved', () {
    AuthService.instance.debugPrimeSession(
      token: 't',
      user: {'email': 'a@b.c', 'globalRole': 'admin'},
    );
    ProjectAccessService.instance.clear();
    expect(ProjectAccessService.instance.isResolved('any-project'), isTrue);
    expect(ProjectAccessService.instance.canAccess('any-project'), isTrue);
  });

  test('logout clears membership cache', () async {
    AuthService.instance.debugPrimeSession(token: 't');
    ProjectAccessService.instance.debugReplaceRoles({'pid-1': 'owner'});

    await AuthService.instance.logout();

    expect(AuthService.instance.isLoggedIn, isFalse);
    expect(ProjectAccessService.instance.isResolved('pid-1'), isFalse);
    expect(ProjectAccessService.instance.canAccess('pid-1'), isFalse);
  });

  test('mergeFromProjects warms role cache without marking others denied', () {
    final access = ProjectAccessService.instance;
    AuthService.instance.debugPrimeSession(token: 't');
    access.mergeFromProjects([
      {'id': 'a', 'role': 'owner'},
      {'id': 'b', 'role': 'member'},
    ]);

    expect(access.canAccess('a'), isTrue);
    expect(access.role('a'), 'owner');
    expect(access.isResolved('missing'), isFalse);
  });
}
