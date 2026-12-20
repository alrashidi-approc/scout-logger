import 'package:flutter/material.dart';

import '../../services/environment_state.dart';
import '../../services/period_state.dart';
import '../../utils/date_range.dart';
import '../../utils/issue_view.dart';
import '../../widgets/tab_hub.dart';
import '../friction_screen.dart';
import '../issues_screen.dart';
import '../triage_screen.dart';

/// Issues hub — tabs filled in T-14; scaffold embeds current screens.
class IssuesHubScreen extends StatelessWidget {
  const IssuesHubScreen({
    super.key,
    required this.projectId,
    this.initialTab,
    this.initialPeriod = PeriodState.defaultPeriod,
    this.issuesQuery = const {},
  });

  final String projectId;
  final String? initialTab;
  final PeriodFilter initialPeriod;
  final Map<String, String> issuesQuery;

  static const tabs = [
    (id: 'attention', label: 'Needs attention'),
    (id: 'all', label: 'All'),
    (id: 'friction', label: 'User friction'),
  ];

  @override
  Widget build(BuildContext context) {
    return TabHub(
      tabs: tabs,
      defaultTab: initialTab ?? 'attention',
      builder: (context, tab) => switch (tab) {
        'friction' => FrictionScreen(projectId: projectId, initialPeriod: initialPeriod),
        'all' => IssuesScreen(
            projectId: projectId,
            initialPeriod: initialPeriod,
            initialType: issuesQuery['type'],
            initialStatus: issuesQuery['status'] ?? 'open',
            initialQuery: issuesQuery['q'],
            initialEnvironment: EnvironmentState.instance.resolve(projectId, issuesQuery),
            initialAppVersion: issuesQuery['appVersion'],
            initialDeviceName: issuesQuery['device'] ?? issuesQuery['deviceName'],
            initialHideNoise: issuesHideNoiseFromQuery(issuesQuery),
            initialSort: issuesQuery['sort'],
            initialFirstRelease: issuesQuery['firstRelease'] ?? issuesQuery['release'],
          ),
        _ => TriageScreen(projectId: projectId),
      },
    );
  }
}
