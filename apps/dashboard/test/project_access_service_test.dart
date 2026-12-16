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

  test('fetch failure with empty roles must not mark loaded (avoids false deny)', () {
    expect(accessLoadedAfterFetchFailure(hadRoles: false), isFalse);
    expect(accessLoadedAfterFetchFailure(hadRoles: true), isTrue);
  });

  test('canAccess uses seeded membership; clear wipes it', () {
    final access = ProjectAccessService.instance;
    AuthService.instance.debugPrimeSession(token: 't');
    access.debugReplaceRoles({'pid-1': 'member'}, loaded: true);

    expect(access.loaded, isTrue);
    expect(access.canAccess('pid-1'), isTrue);
    expect(access.canAccess('other'), isFalse);

    access.clear();
    expect(access.loaded, isFalse);
    expect(access.canAccess('pid-1'), isFalse);
  });

  test('admin bypasses membership map', () {
    AuthService.instance.debugPrimeSession(
      token: 't',
      user: {'email': 'a@b.c', 'globalRole': 'admin'},
    );
    ProjectAccessService.instance.debugReplaceRoles({}, loaded: true);
    expect(ProjectAccessService.instance.canAccess('any-project'), isTrue);
  });

  test('logout clears membership cache', () async {
    AuthService.instance.debugPrimeSession(token: 't');
    ProjectAccessService.instance.debugReplaceRoles({'pid-1': 'owner'}, loaded: true);

    await AuthService.instance.logout();

    expect(AuthService.instance.isLoggedIn, isFalse);
    expect(ProjectAccessService.instance.loaded, isFalse);
    expect(ProjectAccessService.instance.canAccess('pid-1'), isFalse);
  });
}
