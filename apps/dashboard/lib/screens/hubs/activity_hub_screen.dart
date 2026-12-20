import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../services/api_client.dart';
import '../../services/environment_state.dart';
import '../../services/period_state.dart';
import '../../theme/app_theme.dart';
import '../../utils/date_range.dart';
import '../../utils/ui_visibility.dart';
import '../../widgets/hidden_page_banner.dart';
import '../../widgets/tab_hub.dart';
import '../advanced_search_screen.dart';
import '../devices_screen.dart';
import '../events_screen.dart';
import '../sessions_screen.dart';
import '../users_screen.dart';

/// Activity hub: Events · Sessions · Devices · Users (gated by Labs + Identity).
/// Advanced search opens as an end drawer from Events when Labs allows it.
class ActivityHubScreen extends StatefulWidget {
  const ActivityHubScreen({
    super.key,
    required this.projectId,
    this.initialTab,
    this.initialPeriod = PeriodState.defaultPeriod,
    this.eventsQuery = const {},
    this.openAdvanced = false,
  });

  final String projectId;
  final String? initialTab;
  final PeriodFilter initialPeriod;
  final Map<String, String> eventsQuery;
  final bool openAdvanced;

  @override
  State<ActivityHubScreen> createState() => _ActivityHubScreenState();
}

class _ActivityHubScreenState extends State<ActivityHubScreen> {
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  String? _identityMode;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    UiVisibilityStore.instance.addListener(_onVisibility);
    _loadIdentity();
    if (widget.openAdvanced) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (UiVisibilityStore.instance.isShown(UiVisibilityKeys.advancedSearch)) {
          _scaffoldKey.currentState?.openEndDrawer();
        }
      });
    }
  }

  @override
  void dispose() {
    UiVisibilityStore.instance.removeListener(_onVisibility);
    super.dispose();
  }

  void _onVisibility() {
    if (mounted) setState(() {});
  }

  Future<void> _loadIdentity() async {
    try {
      final settings = await ScoutApi().fetchProjectSettings(widget.projectId);
      UiVisibilityStore.instance.applySettings(widget.projectId, settings);
      final mode = settings['identityMode']?.toString();
      if (!mounted) return;
      setState(() {
        _identityMode = mode == 'off' || mode == 'full' || mode == 'hashed' ? mode : 'hashed';
        _ready = true;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _identityMode = 'hashed';
        _ready = true;
      });
    }
  }

  List<({String id, String label})> get _tabs {
    final vis = UiVisibilityStore.instance;
    return [
      (id: 'events', label: 'Events'),
      (id: 'sessions', label: 'Sessions'),
      if (vis.isShown(UiVisibilityKeys.devicesPage)) (id: 'devices', label: 'Devices'),
      if (vis.isShown(UiVisibilityKeys.usersPage) && _identityMode != 'off') (id: 'users', label: 'Users'),
    ];
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) {
      return const Center(child: CircularProgressIndicator());
    }
    final q = widget.eventsQuery;
    final vis = UiVisibilityStore.instance;
    final tabFromUrl = GoRouterState.of(context).uri.queryParameters['tab'];
    final showAdvanced = vis.isShown(UiVisibilityKeys.advancedSearch);
    var initial = widget.initialTab == 'search' ? 'events' : widget.initialTab;
    if (tabFromUrl == 'users' && (_identityMode == 'off' || !vis.isShown(UiVisibilityKeys.usersPage))) {
      initial = 'events';
    }
    if (tabFromUrl == 'devices' && !vis.isShown(UiVisibilityKeys.devicesPage)) {
      initial = 'events';
    }

    // Nested under DashboardShell — primary: false avoids a second app-bar /
    // geometry layer fighting the shell chrome on mobile.
    return Scaffold(
      key: _scaffoldKey,
      primary: false,
      backgroundColor: Colors.transparent,
      endDrawer: showAdvanced
          ? Drawer(
              width: MediaQuery.sizeOf(context).width.clamp(320, 520).toDouble(),
              child: AdvancedSearchScreen(
                projectId: widget.projectId,
                initialPeriod: widget.initialPeriod,
                initialQuery: q['q'],
              ),
            )
          : null,
      body: TabHub(
        tabs: _tabs,
        defaultTab: initial ?? 'events',
        builder: (context, tab) {
          if (tab == 'sessions') {
            return SessionsScreen(
              projectId: widget.projectId,
              initialPeriod: widget.initialPeriod,
              frictionOnly: q['friction'] == '1',
            );
          }
          if (tab == 'devices') {
            return Column(
              children: [
                if (!vis.isShown(UiVisibilityKeys.devicesPage))
                  HiddenPageBanner(projectId: widget.projectId),
                Expanded(
                  child: DevicesScreen(
                    projectId: widget.projectId,
                    initialPeriod: widget.initialPeriod,
                    initialQuery: q['q'],
                  ),
                ),
              ],
            );
          }
          if (tab == 'users' && _identityMode != 'off') {
            return Column(
              children: [
                if (!vis.isShown(UiVisibilityKeys.usersPage))
                  HiddenPageBanner(projectId: widget.projectId),
                Expanded(
                  child: UsersScreen(
                    projectId: widget.projectId,
                    initialPeriod: widget.initialPeriod,
                    initialQuery: q['q'],
                  ),
                ),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (showAdvanced)
                Material(
                  color: AppTheme.panel,
                  child: ListTile(
                    dense: true,
                    leading: const Icon(Icons.manage_search_outlined, size: 20),
                    title: const Text('Advanced query'),
                    subtitle: const Text('Full-text search across events'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => _scaffoldKey.currentState?.openEndDrawer(),
                  ),
                ),
              if (showAdvanced) const Divider(height: 1),
              Expanded(
                child: EventsScreen(
                  projectId: widget.projectId,
                  initialPeriod: widget.initialPeriod,
                  initialType: q['type'],
                  initialLevel: q['level'],
                  initialCategory: q['category'],
                  initialQuery: q['q'],
                  initialCountry: q['country'],
                  initialEnvironment: EnvironmentState.instance.resolve(widget.projectId, q),
                  initialAppVersion: q['appVersion'],
                  initialDeviceName: q['device'] ?? q['deviceName'],
                  initialView: q['view'] ?? 'focus',
                  initialGroupKey: q['group'],
                  initialOffset: int.tryParse(q['offset'] ?? '') ?? 0,
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
