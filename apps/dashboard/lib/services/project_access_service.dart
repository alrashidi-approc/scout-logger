import 'package:flutter/foundation.dart';

import 'api_client.dart';
import 'auth_service.dart';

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

/// Whether [loaded] should stay true after a membership fetch failure.
@visibleForTesting
bool accessLoadedAfterFetchFailure({required bool hadRoles}) => hadRoles;

/// Cached project membership for router guards.
class ProjectAccessService extends ChangeNotifier {
  ProjectAccessService._();

  static final instance = ProjectAccessService._();

  final _api = ScoutApi();
  final Map<String, String> _roles = {};
  bool _loaded = false;
  bool _loading = false;

  bool get loaded => _loaded;
  bool get loading => _loading;

  Future<void> load() async {
    final auth = AuthService.instance;
    if (!auth.isLoggedIn) {
      _roles.clear();
      _loaded = true;
      _loading = false;
      notifyListeners();
      return;
    }
    if (_loading) return;
    _loading = true;
    try {
      final projects = await _api.fetchProjects();
      _roles
        ..clear()
        ..addAll(rolesFromProjects(projects));
      _loaded = true;
    } catch (_) {
      // Keep prior roles if any; never treat a fetch failure as "no membership".
      // Router only denies when loaded==true and canAccess==false.
      if (!accessLoadedAfterFetchFailure(hadRoles: _roles.isNotEmpty)) {
        _loaded = false;
      }
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  void clear() {
    _roles.clear();
    _loaded = false;
    _loading = false;
    notifyListeners();
  }

  @visibleForTesting
  void debugReplaceRoles(Map<String, String> roles, {required bool loaded}) {
    _roles
      ..clear()
      ..addAll(roles);
    _loaded = loaded;
    _loading = false;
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
}
