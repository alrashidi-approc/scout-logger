import 'package:flutter/material.dart';

import '../../services/environment_state.dart';
import '../../services/period_state.dart';
import '../../utils/date_range.dart';
import '../../utils/ui_visibility.dart';
import '../../widgets/hidden_page_banner.dart';
import '../../widgets/tab_hub.dart';
import '../analytics_screen.dart';
import '../api_hits_screen.dart';
import '../geo_screen.dart';
import '../reports_screen.dart';
import '../waf_rejects_screen.dart';

/// Insights hub — Usage · API & WAF · Where · Reports (Reports gated by Labs).
class InsightsHubScreen extends StatefulWidget {
  const InsightsHubScreen({
    super.key,
    required this.projectId,
    this.initialTab,
    this.initialPeriod = PeriodState.defaultPeriod,
  });

  final String projectId;
  final String? initialTab;
  final PeriodFilter initialPeriod;

  @override
  State<InsightsHubScreen> createState() => _InsightsHubScreenState();
}

class _InsightsHubScreenState extends State<InsightsHubScreen> {
  @override
  void initState() {
    super.initState();
    UiVisibilityStore.instance.addListener(_onVis);
  }

  @override
  void dispose() {
    UiVisibilityStore.instance.removeListener(_onVis);
    super.dispose();
  }

  void _onVis() {
    if (mounted) setState(() {});
  }

  List<({String id, String label})> get _tabs => [
        (id: 'usage', label: 'Usage'),
        (id: 'api', label: 'API & WAF'),
        (id: 'where', label: 'Where'),
        if (UiVisibilityStore.instance.isShown(UiVisibilityKeys.reportsPage))
          (id: 'reports', label: 'Reports'),
      ];

  @override
  Widget build(BuildContext context) {
    final showReports = UiVisibilityStore.instance.isShown(UiVisibilityKeys.reportsPage);
    final initial = widget.initialTab == 'reports' && !showReports ? 'usage' : widget.initialTab;

    return TabHub(
      tabs: _tabs,
      defaultTab: initial ?? 'usage',
      builder: (context, tab) => switch (tab) {
        'api' => ListView(
            children: [
              SizedBox(
                height: MediaQuery.sizeOf(context).height * 0.85,
                child: ApiHitsScreen(projectId: widget.projectId, initialPeriod: widget.initialPeriod),
              ),
              const Divider(height: 32),
              SizedBox(
                height: MediaQuery.sizeOf(context).height * 0.85,
                child: WafRejectsScreen(
                  projectId: widget.projectId,
                  initialPeriod: widget.initialPeriod,
                  initialEnvironment: EnvironmentState.instance.resolve(widget.projectId, const {}),
                ),
              ),
            ],
          ),
        'where' => GeoScreen(projectId: widget.projectId, initialPeriod: widget.initialPeriod),
        'reports' => Column(
            children: [
              if (!showReports) HiddenPageBanner(projectId: widget.projectId),
              Expanded(
                child: ReportsScreen(projectId: widget.projectId, initialPeriod: widget.initialPeriod),
              ),
            ],
          ),
        _ => AnalyticsScreen(projectId: widget.projectId, initialPeriod: widget.initialPeriod),
      },
    );
  }
}
