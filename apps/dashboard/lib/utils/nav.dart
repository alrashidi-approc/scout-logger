import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

void popOrGo(BuildContext context, String fallback) {
  if (context.canPop()) {
    context.pop();
  } else {
    context.go(fallback);
  }
}

/// Parent crumb for any project page below Home — used by the shell top bar so
/// every page, including load-error states, keeps a way back.
({String label, String location})? detailParentCrumb(String path, String projectId) {
  final base = '/p/$projectId';
  if (!path.startsWith(base)) return null;
  final rest = path.substring(base.length);
  if (rest.isEmpty || rest == '/') return null;

  final issue = RegExp(r'^/issues/([^/]+)/?$').firstMatch(rest);
  if (issue != null) {
    return (label: 'Issues', location: '$base/issues');
  }

  final enhanced = RegExp(r'^/events/([^/]+)/enhanced/?$').firstMatch(rest);
  if (enhanced != null) {
    return (label: 'Event', location: '$base/events/${enhanced.group(1)}');
  }

  final event = RegExp(r'^/events/([^/]+)/?$').firstMatch(rest);
  if (event != null) {
    return (
      label: 'Events',
      location: Uri(path: '$base/activity', queryParameters: {'tab': 'events'}).toString(),
    );
  }

  final session = RegExp(r'^/sessions/([^/]+)/?$').firstMatch(rest);
  if (session != null) {
    return (
      label: 'Sessions',
      location: Uri(path: '$base/activity', queryParameters: {'tab': 'sessions'}).toString(),
    );
  }

  final device = RegExp(r'^/devices/([^/]+)/?$').firstMatch(rest);
  if (device != null) {
    return (
      label: 'Devices',
      location: Uri(path: '$base/activity', queryParameters: {'tab': 'devices'}).toString(),
    );
  }

  final user = RegExp(r'^/users/([^/]+)/?$').firstMatch(rest);
  if (user != null) {
    return (
      label: 'Users',
      location: Uri(path: '$base/activity', queryParameters: {'tab': 'users'}).toString(),
    );
  }

  if (RegExp(r'^/labs/(logs|problems|onboarding)/?$').hasMatch(rest)) {
    return (
      label: 'Labs',
      location: Uri(path: '$base/settings', queryParameters: {'tab': 'labs'}).toString(),
    );
  }

  if (RegExp(r'^/notifications/manage/?$').hasMatch(rest)) {
    return (
      label: 'Notifications',
      location: Uri(path: '$base/settings', queryParameters: {'tab': 'notifications'}).toString(),
    );
  }

  return (label: 'Home', location: base);
}

/// Shell Back target for any dashboard page that is not a root list.
({String label, String location})? dashboardBackCrumb(String path, String? projectId) {
  if (projectId != null && projectId.isNotEmpty) {
    return detailParentCrumb(path, projectId);
  }
  final normalized = path.endsWith('/') && path.length > 1
      ? path.substring(0, path.length - 1)
      : path;
  if (normalized == '/alerts' || normalized.startsWith('/admin/')) {
    return (label: 'Projects', location: '/projects');
  }
  return null;
}
