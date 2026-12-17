/// Pure auth / membership redirect rules used by [createRouter].
/// Extracted so unit tests can cover the bugs that UI smoke never hit.
String? resolveAuthRedirect({
  required String matchedLocation,
  required Uri uri,
  required Map<String, String> pathParameters,
  required bool authReady,
  required bool loggedIn,
  required bool isAdmin,
  required bool isPlatformOwner,
  required bool Function(String projectId) accessResolved,
  required bool Function(String projectId) canAccess,
  required bool Function(String projectId) canManageNotifications,
}) {
  final loc = matchedLocation;
  final public = loc.startsWith('/login') ||
      loc.startsWith('/signup') ||
      loc.startsWith('/verify-email') ||
      loc.startsWith('/share/') ||
      loc.startsWith('/access-denied') ||
      loc.startsWith('/link-unavailable');

  if (!authReady) return null;

  if (!loggedIn && !public) {
    final dest = '${uri.path}${uri.hasQuery ? '?${uri.query}' : ''}';
    if (dest.isNotEmpty && dest != '/login') {
      return '/login?from=${Uri.encodeComponent(dest)}';
    }
    return '/login';
  }

  if (loggedIn && (loc.startsWith('/login') || loc.startsWith('/signup') || loc.startsWith('/verify-email'))) {
    final from = uri.queryParameters['from'];
    if (from != null && from.startsWith('/') && !from.startsWith('/login')) return from;
    return '/projects';
  }

  if (loc.startsWith('/admin/users') && !isAdmin) return '/projects';
  if (loc.startsWith('/admin/notifications') && !isPlatformOwner) return '/projects';

  // Leave /access-denied once membership resolves successfully for that project.
  if (loc.startsWith('/access-denied') && loggedIn) {
    final deniedPid = uri.queryParameters['project'];
    if (deniedPid != null && accessResolved(deniedPid) && canAccess(deniedPid)) {
      return '/p/$deniedPid';
    }
  }

  final pid = pathParameters['projectId'];
  if (pid != null && loggedIn && accessResolved(pid)) {
    if (!canAccess(pid)) {
      return '/access-denied?project=${Uri.encodeComponent(pid)}';
    }
    if (loc.contains('/notifications') && !canManageNotifications(pid)) {
      return '/access-denied?project=${Uri.encodeComponent(pid)}&reason=role';
    }
  }
  return null;
}
