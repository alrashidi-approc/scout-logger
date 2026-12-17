import 'package:flutter/foundation.dart';

import 'api_client.dart';
import 'auth_service.dart';
import '../utils/screen_load.dart';

/// Build membership map from `/api/projects` payload (id may be non-String JSON).
@visibleForTesting
Map<String, String> rolesFromProjects(List<Map<String, dynamic>> projects) {
  final out = <String, String>{};
  for (final p in projects) {
    final id = p['id']?.toString();
    if (id == null || id.isEmpty) continue;
    out[id] = (p['role'] as String?) ?? 'member';
  }
  return out;
}

/// Server returns 404 (or 403) when the user is not a member.
@visibleForTesting
bool isAccessDeniedStatus(int? status) => status == 404 || status == 403;

/// Cached project membership for router guards.
///
/// Prefer [ensureAccess] for a single project (cheap `/access` endpoint).
/// Optional [load] / [mergeFromProjects] warm the cache from the catalog.
class ProjectAccessService extends ChangeNotifier {
  ProjectAccessService._();

  static final instance = ProjectAccessService._();

  final _api = ScoutApi();
  final Map<String, String> _roles = {};
  final Set<String> _denied = {};
  final Set<String> _inflight = {};

  bool isResolved(String projectId) {
    if (AuthService.instance.isAdmin) return true;
    return _roles.containsKey(projectId) || _denied.contains(projectId);
  }

  bool canAccess(String projectId) => AuthService.instance.isAdmin || _roles.containsKey(projectId);

  String? role(String projectId) => AuthService.instance.isAdmin ? 'admin' : _roles[projectId];

  bool canManageNotifications(String projectId) {
    final auth = AuthService.instance;
    if (auth.isAdmin || auth.isPlatformOwner) return true;
    final r = _roles[projectId];
    return r == 'owner' || r == 'admin';
  }

  bool canManageMembers(String projectId) {
    final auth = AuthService.instance;
    if (auth.isAdmin || auth.isPlatformOwner) return true;
    final r = _roles[projectId];
    return r == 'owner' || r == 'admin';
  }

  /// Resolve membership for one project via `GET /api/projects/:id/access`.
  Future<bool> ensureAccess(String projectId, {bool force = false}) async {
    final auth = AuthService.instance;
    if (!auth.isLoggedIn) {
      clear();
      return false;
    }
    if (auth.isAdmin) return true;
    if (!force && isResolved(projectId)) return canAccess(projectId);
    if (_inflight.contains(projectId)) return canAccess(projectId);

    _inflight.add(projectId);
    if (force) {
      _denied.remove(projectId);
      _roles.remove(projectId);
    }
    try {
      final json = await _api.fetchProjectAccess(projectId);
      final role = json['role']?.toString();
      _roles[projectId] = (role == null || role.isEmpty) ? 'member' : role;
      _denied.remove(projectId);
      return true;
    } on ApiException catch (e) {
      if (isAccessDeniedStatus(e.statusCode)) {
        _denied.add(projectId);
        _roles.remove(projectId);
        return false;
      }
      // 401 / 5xx / transport: leave unresolved so the router does not false-deny.
      return false;
    } catch (_) {
      return false;
    } finally {
      _inflight.remove(projectId);
      notifyListeners();
    }
  }

  /// Optional full catalog hydrate (Projects screen / settings). Not used at boot.
  Future<void> load() async {
    final auth = AuthService.instance;
    if (!auth.isLoggedIn) {
      clear();
      return;
    }
    try {
      final projects = await _api.fetchProjects();
      mergeFromProjects(projects);
    } catch (_) {
      // Keep prior roles; never treat a catalog failure as "no membership".
    }
  }

  void mergeFromProjects(List<Map<String, dynamic>> projects) {
    final next = rolesFromProjects(projects);
    _roles
      ..clear()
      ..addAll(next);
    _denied.removeWhere(_roles.containsKey);
    notifyListeners();
  }

  void clear() {
    _roles.clear();
    _denied.clear();
    _inflight.clear();
    notifyListeners();
  }

  @visibleForTesting
  void debugReplaceRoles(Map<String, String> roles) {
    _roles
      ..clear()
      ..addAll(roles);
    _denied.clear();
    _inflight.clear();
  }

  @visibleForTesting
  void debugMarkDenied(String projectId) {
    _roles.remove(projectId);
    _denied.add(projectId);
  }
}
