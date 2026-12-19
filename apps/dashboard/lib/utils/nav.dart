import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

void popOrGo(BuildContext context, String fallback) {
  if (context.canPop()) {
    context.pop();
  } else {
    context.go(fallback);
  }
}

/// Parent list crumb for detail URLs — used by compact shell top bar so pages
/// don't stack a second "back" row under "Back to Projects".
({String label, String location})? detailParentCrumb(String path, String projectId) {
  final base = '/p/$projectId';
  if (!path.startsWith(base)) return null;
  final rest = path.substring(base.length);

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

  return null;
}
