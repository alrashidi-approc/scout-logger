import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/router/auth_redirect.dart';

void main() {
  String? redirect({
    required String loc,
    String path = '',
    Map<String, String> query = const {},
    Map<String, String> pathParameters = const {},
    bool authReady = true,
    bool loggedIn = false,
    bool isAdmin = false,
    bool isPlatformOwner = false,
    Set<String> resolved = const {},
    Set<String> memberOf = const {},
    Set<String> canNotify = const {},
  }) {
    final uri = Uri(path: path.isEmpty ? loc : path, queryParameters: query.isEmpty ? null : query);
    return resolveAuthRedirect(
      matchedLocation: loc,
      uri: uri,
      pathParameters: pathParameters,
      authReady: authReady,
      loggedIn: loggedIn,
      isAdmin: isAdmin,
      isPlatformOwner: isPlatformOwner,
      accessResolved: resolved.contains,
      canAccess: memberOf.contains,
      canManageNotifications: canNotify.contains,
    );
  }

  test('not ready → no redirect', () {
    expect(redirect(loc: '/projects', authReady: false), isNull);
  });

  test('logged out on private route → login with from=', () {
    expect(
      redirect(loc: '/p/abc', path: '/p/abc'),
      '/login?from=${Uri.encodeComponent('/p/abc')}',
    );
  });

  test('logged in on /login without from → /projects (why Switch account must logout first)', () {
    expect(
      redirect(loc: '/login', loggedIn: true),
      '/projects',
    );
  });

  test('logged in on /login?from=/p/x → deep link', () {
    expect(
      redirect(loc: '/login', path: '/login', query: {'from': '/p/x'}, loggedIn: true),
      '/p/x',
    );
  });

  test('project access not resolved yet → do not deny', () {
    expect(
      redirect(
        loc: '/p/pid-1',
        pathParameters: {'projectId': 'pid-1'},
        loggedIn: true,
        resolved: {},
      ),
      isNull,
    );
  });

  test('resolved + not a member → access-denied', () {
    expect(
      redirect(
        loc: '/p/pid-1',
        pathParameters: {'projectId': 'pid-1'},
        loggedIn: true,
        resolved: {'pid-1'},
      ),
      '/access-denied?project=pid-1',
    );
  });

  test('resolved + member → stay', () {
    expect(
      redirect(
        loc: '/p/pid-1',
        pathParameters: {'projectId': 'pid-1'},
        loggedIn: true,
        resolved: {'pid-1'},
        memberOf: {'pid-1'},
      ),
      isNull,
    );
  });

  test('access-denied recovers when membership arrives', () {
    expect(
      redirect(
        loc: '/access-denied',
        path: '/access-denied',
        query: {'project': 'pid-1'},
        loggedIn: true,
        resolved: {'pid-1'},
        memberOf: {'pid-1'},
      ),
      '/p/pid-1',
    );
  });

  test('access-denied stays when still not a member', () {
    expect(
      redirect(
        loc: '/access-denied',
        path: '/access-denied',
        query: {'project': 'pid-1'},
        loggedIn: true,
        resolved: {'pid-1'},
      ),
      isNull,
    );
  });

  test('notifications require manage role', () {
    expect(
      redirect(
        loc: '/p/pid-1/notifications',
        pathParameters: {'projectId': 'pid-1'},
        loggedIn: true,
        resolved: {'pid-1'},
        memberOf: {'pid-1'},
      ),
      '/access-denied?project=pid-1&reason=role',
    );
    expect(
      redirect(
        loc: '/p/pid-1/notifications',
        pathParameters: {'projectId': 'pid-1'},
        loggedIn: true,
        resolved: {'pid-1'},
        memberOf: {'pid-1'},
        canNotify: {'pid-1'},
      ),
      isNull,
    );
  });
}
