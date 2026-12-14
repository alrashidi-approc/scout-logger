import 'package:flutter/material.dart';

enum ProjectNavGroup { primary, advanced, footer }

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

List<ProjectNavItem> projectNavItems({
  required bool wafVisible,
  required bool apiHitsVisible,
}) =>
    [
      const ProjectNavItem(
          icon: Icons.dashboard_outlined,
          activeIcon: Icons.dashboard,
          label: 'Overview',
          suffix: '',
          group: ProjectNavGroup.primary),
      const ProjectNavItem(
          icon: Icons.bug_report_outlined,
          activeIcon: Icons.bug_report,
          label: 'Issues',
          suffix: '/issues',
          group: ProjectNavGroup.primary),
      const ProjectNavItem(
          icon: Icons.report_gmailerrorred_outlined,
          activeIcon: Icons.report_gmailerrorred,
          label: 'Friction',
          suffix: '/friction',
          group: ProjectNavGroup.primary),
      const ProjectNavItem(
          icon: Icons.list_alt_outlined,
          activeIcon: Icons.list_alt,
          label: 'Events',
          suffix: '/events',
          group: ProjectNavGroup.primary),
      const ProjectNavItem(
          icon: Icons.people_outline,
          activeIcon: Icons.people,
          label: 'Logged-in users',
          suffix: '/users',
          group: ProjectNavGroup.primary),
      const ProjectNavItem(
          icon: Icons.devices_outlined,
          activeIcon: Icons.devices,
          label: 'Devices',
          suffix: '/devices',
          group: ProjectNavGroup.advanced),
      const ProjectNavItem(
          icon: Icons.play_circle_outline,
          activeIcon: Icons.play_circle,
          label: 'Sessions',
          suffix: '/sessions',
          group: ProjectNavGroup.advanced),
      const ProjectNavItem(
          icon: Icons.insights_outlined,
          activeIcon: Icons.insights,
          label: 'Analytics',
          suffix: '/analytics',
          group: ProjectNavGroup.advanced),
      const ProjectNavItem(
          icon: Icons.inbox_outlined,
          activeIcon: Icons.inbox,
          label: 'Triage inbox',
          suffix: '/triage',
          group: ProjectNavGroup.advanced),
      const ProjectNavItem(
          icon: Icons.science_outlined,
          activeIcon: Icons.science,
          label: 'Problems',
          suffix: '/problems',
          group: ProjectNavGroup.advanced),
      const ProjectNavItem(
          icon: Icons.manage_search_outlined,
          activeIcon: Icons.manage_search,
          label: 'Advanced search',
          suffix: '/search',
          group: ProjectNavGroup.advanced),
      if (wafVisible)
        const ProjectNavItem(
            icon: Icons.security_outlined,
            activeIcon: Icons.security,
            label: 'WAF rejects',
            suffix: '/waf',
            group: ProjectNavGroup.advanced),
      if (apiHitsVisible)
        const ProjectNavItem(
            icon: Icons.query_stats_outlined,
            activeIcon: Icons.query_stats,
            label: 'API hits',
            suffix: '/api-hits',
            group: ProjectNavGroup.advanced),
      const ProjectNavItem(
          icon: Icons.public_outlined,
          activeIcon: Icons.public,
          label: 'Geography',
          suffix: '/geo',
          group: ProjectNavGroup.advanced),
      const ProjectNavItem(
          icon: Icons.terminal_outlined,
          activeIcon: Icons.terminal,
          label: 'UI errors',
          suffix: '/logs',
          group: ProjectNavGroup.advanced),
      const ProjectNavItem(
          icon: Icons.description_outlined,
          activeIcon: Icons.description,
          label: 'Reports',
          suffix: '/reports',
          group: ProjectNavGroup.advanced),
      const ProjectNavItem(
          icon: Icons.monitor_heart_outlined,
          activeIcon: Icons.monitor_heart,
          label: 'Server health',
          suffix: '/health-check',
          group: ProjectNavGroup.advanced),
      const ProjectNavItem(
          icon: Icons.notifications_outlined,
          activeIcon: Icons.notifications,
          label: 'Notifications',
          suffix: '/notifications',
          group: ProjectNavGroup.footer),
      const ProjectNavItem(
          icon: Icons.tune_outlined,
          activeIcon: Icons.tune,
          label: 'Settings',
          suffix: '/settings',
          group: ProjectNavGroup.footer),
    ];

int projectNavIndexForPath(List<ProjectNavItem> items, String path) {
  for (var i = items.length - 1; i >= 0; i--) {
    final suffix = items[i].suffix;
    if (suffix.isEmpty) continue;
    if (path.contains(suffix)) return i;
  }
  return 0;
}

bool projectNavIsAdvanced(List<ProjectNavItem> items, int index) =>
    index >= 0 &&
    index < items.length &&
    items[index].group == ProjectNavGroup.advanced;
