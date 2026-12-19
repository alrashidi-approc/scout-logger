import 'package:flutter/material.dart';

import 'labels.dart';

enum ProjectNavGroup { primary, footer }

class ProjectNavItem {
  const ProjectNavItem({
    required this.icon,
    required this.activeIcon,
    required this.label,
    required this.suffix,
    required this.group,
  });

  final IconData icon;
  final IconData activeIcon;
  final String label;
  final String suffix;
  final ProjectNavGroup group;
}

/// Six primary hubs, plus optional WAF / API hits (settings toggles → drawer/sidebar).
List<ProjectNavItem> projectNavItems({
  required bool wafVisible,
  required bool apiHitsVisible,
}) =>
    [
      ProjectNavItem(
          icon: Icons.dashboard_outlined,
          activeIcon: Icons.dashboard,
          label: Labels.home.label,
          suffix: '',
          group: ProjectNavGroup.primary),
      const ProjectNavItem(
          icon: Icons.bug_report_outlined,
          activeIcon: Icons.bug_report,
          label: 'Issues',
          suffix: '/issues',
          group: ProjectNavGroup.primary),
      const ProjectNavItem(
          icon: Icons.timeline_outlined,
          activeIcon: Icons.timeline,
          label: 'Activity',
          suffix: '/activity',
          group: ProjectNavGroup.primary),
      const ProjectNavItem(
          icon: Icons.insights_outlined,
          activeIcon: Icons.insights,
          label: 'Insights',
          suffix: '/insights',
          group: ProjectNavGroup.primary),
      ProjectNavItem(
          icon: Icons.monitor_heart_outlined,
          activeIcon: Icons.monitor_heart,
          label: Labels.uptime.label,
          suffix: '/uptime',
          group: ProjectNavGroup.primary),
      const ProjectNavItem(
          icon: Icons.tune_outlined,
          activeIcon: Icons.tune,
          label: 'Settings',
          suffix: '/settings',
          group: ProjectNavGroup.primary),
      if (apiHitsVisible)
        const ProjectNavItem(
            icon: Icons.api_outlined,
            activeIcon: Icons.api,
            label: 'API hits',
            suffix: '/api-hits',
            group: ProjectNavGroup.footer),
      if (wafVisible)
        const ProjectNavItem(
            icon: Icons.security_outlined,
            activeIcon: Icons.security,
            label: 'WAF rejects',
            suffix: '/waf',
            group: ProjectNavGroup.footer),
    ];

/// Maps current and legacy paths onto nav items (footer extras win over Insights).
int projectNavIndexForPath(List<ProjectNavItem> items, String path) {
  int indexFor(String suffix) {
    for (var i = 0; i < items.length; i++) {
      if (items[i].suffix == suffix) return i;
    }
    return 0;
  }

  if (path.contains('/settings') || path.contains('/notifications')) return indexFor('/settings');
  if (path.contains('/uptime') || path.contains('/health-check') || path.contains('/health')) {
    return indexFor('/uptime');
  }
  // Prefer dedicated footer entries when the settings toggle added them.
  if (path.contains('/waf')) {
    final waf = indexFor('/waf');
    if (items[waf].suffix == '/waf') return waf;
  }
  if (path.contains('/api-hits')) {
    final api = indexFor('/api-hits');
    if (items[api].suffix == '/api-hits') return api;
  }
  if (path.contains('/insights') ||
      path.contains('/analytics') ||
      path.contains('/api-hits') ||
      path.contains('/waf') ||
      path.contains('/geo') ||
      path.contains('/reports')) {
    return indexFor('/insights');
  }
  if (path.contains('/activity') ||
      path.contains('/events') ||
      path.contains('/sessions') ||
      path.contains('/devices') ||
      path.contains('/users') ||
      path.contains('/search')) {
    return indexFor('/activity');
  }
  if (path.contains('/issues') || path.contains('/triage') || path.contains('/friction')) {
    return indexFor('/issues');
  }

  for (var i = items.length - 1; i >= 0; i--) {
    final suffix = items[i].suffix;
    if (suffix.isEmpty) continue;
    if (path.contains(suffix)) return i;
  }
  return 0;
}

@Deprecated('Advanced nav group removed in T-13')
bool projectNavIsAdvanced(List<ProjectNavItem> items, int index) => false;
