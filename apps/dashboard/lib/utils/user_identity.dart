/// Display helpers on top of the shared identity rules in `scout_models`.
library;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/auth_service.dart';
import '../services/dashboard_log_service.dart';
import '../services/project_access_service.dart';
import 'package:scout_models/scout_models.dart' show installIdFromPayload, isGuestAppUser;

export 'package:scout_models/scout_models.dart'
    show installIdFromPayload, userEmailFromPayload, isIdentifiedAppUser, isGuestAppUser;

bool isGuestEvent(Map<String, dynamic> event) {
  final payload = event['payload'] is Map ? Map<String, dynamic>.from(event['payload'] as Map) : null;
  final userId = event['userId']?.toString() ?? payload?['user']?['id']?.toString();
  return isGuestAppUser(userId: userId, installId: installIdFromPayload(payload));
}

String userDisplayLabel({required String? userId, String? installId, bool? isGuest}) {
  if (userId == null || userId.isEmpty) return 'Guest';
  final guest = isGuest ?? isGuestAppUser(userId: userId, installId: installId);
  return guest ? 'Guest' : userId;
}

/// Short stable id for masked lists (keeps deep-link routing possible).
String shortUserId(String? id) {
  if (id == null || id.isEmpty) return '—';
  if (id.length <= 12) return id;
  return '${id.substring(0, 8)}…${id.substring(id.length - 4)}';
}

/// Masked label: first letter of name/email + •••, else short id.
String maskUserLabel({
  String? displayName,
  String? email,
  String? username,
  String? phone,
  String? userId,
}) {
  final name = displayName?.trim();
  if (name != null && name.isNotEmpty) {
    return '${name[0].toUpperCase()}•••';
  }
  final mail = email?.trim();
  if (mail != null && mail.isNotEmpty) {
    return '${mail[0].toUpperCase()}•••';
  }
  final user = username?.trim();
  if (user != null && user.isNotEmpty) {
    return '${user[0].toUpperCase()}•••';
  }
  final tel = phone?.trim();
  if (tel != null && tel.isNotEmpty) {
    return '•••${tel.length <= 4 ? tel : tel.substring(tel.length - 4)}';
  }
  return shortUserId(userId);
}

String revealUserLabel({
  String? displayName,
  String? email,
  String? username,
  String? phone,
  String? userId,
}) {
  final name = displayName?.trim();
  if (name != null && name.isNotEmpty) return name;
  final mail = email?.trim();
  if (mail != null && mail.isNotEmpty) return mail;
  final user = username?.trim();
  if (user != null && user.isNotEmpty) return user;
  final tel = phone?.trim();
  if (tel != null && tel.isNotEmpty) return tel;
  return userId?.trim().isNotEmpty == true ? userId!.trim() : '—';
}

/// Owner (or platform admin) may reveal only when project Identity = Full.
bool canRevealUserIdentity(String projectId, String? identityMode) {
  if (identityMode != 'full') return false;
  final auth = AuthService.instance;
  if (auth.isAdmin || auth.isPlatformOwner) return true;
  return ProjectAccessService.instance.role(projectId) == 'owner';
}

/// Local audit trail for identity reveals (SharedPreferences + debug log).
Future<void> logIdentityReveal({
  required String projectId,
  required String userId,
  String? route,
}) async {
  final entry = {
    'at': DateTime.now().toUtc().toIso8601String(),
    'projectId': projectId,
    'userId': userId,
    if (route != null) 'route': route,
  };
  debugPrint('[scout-dashboard][identity-reveal] $entry');
  try {
    final prefs = await SharedPreferences.getInstance();
    const key = 'scout_identity_reveals';
    final prev = prefs.getStringList(key) ?? <String>[];
    final next = [...prev, entry.toString()];
    await prefs.setStringList(key, next.length > 200 ? next.sublist(next.length - 200) : next);
  } catch (_) {}
  DashboardLogService.record(
    projectId: projectId,
    message: 'Identity reveal for user ${shortUserId(userId)}',
    level: 'info',
    route: route,
    context: {'userId': userId, 'action': 'identity_reveal'},
  );
}

/// Distinct identified users from issue/session event maps (max [limit]).
List<Map<String, String?>> affectedUsersFromEvents(
  Iterable<Map<String, dynamic>> events, {
  int limit = 10,
}) {
  final seen = <String>{};
  final out = <Map<String, String?>>[];
  for (final e in events) {
    if (out.length >= limit) break;
    final payload = e['payload'] is Map ? Map<String, dynamic>.from(e['payload'] as Map) : null;
    final user = payload?['user'] is Map ? Map<String, dynamic>.from(payload!['user'] as Map) : null;
    final id = e['userId']?.toString() ?? user?['id']?.toString() ?? user?['userId']?.toString();
    if (id == null || id.isEmpty || id == '—') continue;
    if (isGuestAppUser(userId: id, installId: installIdFromPayload(payload))) continue;
    if (!seen.add(id)) continue;
    out.add({
      'userId': id,
      'displayName': user?['displayName']?.toString() ?? user?['name']?.toString(),
      'email': user?['email']?.toString() ?? e['email']?.toString(),
      'username': user?['username']?.toString(),
      'phone': user?['phone']?.toString(),
    });
  }
  return out;
}
