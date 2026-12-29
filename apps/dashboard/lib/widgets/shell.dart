import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:scout_models/scout_models.dart';
import 'package:url_launcher/link.dart';

import '../services/dashboard_scope.dart';
import '../services/api_client.dart';
import '../services/auth_service.dart';
import '../services/environment_state.dart';
import '../services/period_state.dart';
import '../services/screen_cache.dart';
import '../theme/app_theme.dart';
import '../utils/screen_load.dart';
import '../theme/scout_tokens.dart';
import '../theme/scout_typography.dart';
import '../utils/date_range.dart';
import '../utils/nav.dart';
import '../utils/project_nav.dart';
import '../utils/ui_visibility.dart';
import 'dashboard_footer.dart';
import 'filter_bar.dart';
import 'period_picker.dart';
import 'scout_logo.dart';
import 'ui/count_badge.dart';

final _projectNames = <String, String>{};

String? cachedProjectName(String id) {
  final mem = _projectNames[id];
  if (mem != null && mem.isNotEmpty) return mem;
  final projects = ScreenCache.instance.read<List<Map<String, dynamic>>>(screenCacheKey('projects'));
  if (projects == null) return null;
  for (final p in projects) {
    if ('${p['id']}' == id) {
      final name = p['name']?.toString();
      if (name != null && name.isNotEmpty) {
        _projectNames[id] = name;
        return name;
      }
    }
  }
  return null;
}

void cacheProjectName(String id, String name) {
  if (name.isNotEmpty) _projectNames[id] = name;
}

class DashboardShell extends StatefulWidget {
  const DashboardShell(
      {super.key, required this.projectId, required this.child});

  final String? projectId;
  final Widget child;

  @override
  State<DashboardShell> createState() => _DashboardShellState();
}

class _DashboardShellState extends State<DashboardShell> {
  final _api = ScoutApi();
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final _pageBucket = PageStorageBucket();
  String? _projectName;
  bool _wafVisible = true;
  bool _apiHitsVisible = false;
  String? _lastPath;

  List<ProjectNavItem> _navItems() => projectNavItems(
        wafVisible: _wafVisible,
        apiHitsVisible: _apiHitsVisible,
      );

  @override
  void initState() {
    super.initState();
    _loadProject();
  }

  @override
  void didUpdateWidget(covariant DashboardShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.projectId != widget.projectId) _loadProject();
  }

  Future<void> _loadProject() async {
    final id = widget.projectId;
    EnvironmentState.instance.bindProject(id);
    if (id == null) {
      if (mounted) {
        setState(() {
          _projectName = null;
          _wafVisible = false;
          _apiHitsVisible = false;
        });
      }
      return;
    }
    unawaited(_loadEnvFacets(id));
    try {
      final settings = await withScreenLoadTimeout(_api.fetchProjectSettings(id));
      if (!mounted || widget.projectId != id) return;
      final name = settings['projectName'] as String?;
      if (name != null && name.isNotEmpty) cacheProjectName(id, name);
      setState(() {
        _projectName = (name != null && name.isNotEmpty) ? name : (cachedProjectName(id) ?? id);
        _applyNavSettings(settings);
      });
    } catch (_) {
      if (!mounted || widget.projectId != id) return;
      var name = cachedProjectName(id);
      if (name == null) {
        try {
          final projects = await withScreenLoadTimeout(_api.fetchProjects());
          if (!mounted || widget.projectId != id) return;
          ScreenCache.instance.write(screenCacheKey('projects'), projects);
          for (final p in projects) {
            final pid = '${p['id']}';
            final n = p['name']?.toString();
            if (n != null && n.isNotEmpty) cacheProjectName(pid, n);
          }
          name = cachedProjectName(id);
        } catch (_) {}
      }
      if (!mounted || widget.projectId != id) return;
      setState(() {
        _projectName = name ?? id;
        _wafVisible = true;
      });
    }
  }

  Future<void> _loadEnvFacets(String projectId) async {
    try {
      final facets = await _api.fetchFilterFacets(
        projectId,
        period: PeriodState.instance.period,
      );
      final envs = (facets['environments'] as List?)
              ?.map((e) => e.toString())
              .where((e) => e.trim().isNotEmpty)
              .toList() ??
          [];
      if (EnvironmentState.instance.projectId != projectId) return;
      await EnvironmentState.instance.setOptions(envs);
    } catch (_) {
      // Keep saved selection; options fill in on the next successful facets load.
    }
  }

  void _applyNavSettings(Map<String, dynamic> settings) {
    Map<String, dynamic>? section(String key) =>
        settings[key] is Map ? Map<String, dynamic>.from(settings[key] as Map) : null;
    _wafVisible = WafRejectConfig.fromJson(section('waf')).visible ?? WafRejectConfig.defaultVisible;
    _apiHitsVisible = ApiHitsConfig.fromJson(section('apiHits')).visible ?? ApiHitsConfig.defaultVisible;
    final id = widget.projectId;
    if (id != null) UiVisibilityStore.instance.applySettings(id, settings);
  }

  Future<void> _refreshNavVisibility() async {
    final id = widget.projectId;
    if (id == null) return;
    try {
      final settings = await _api.fetchProjectSettings(id);
      if (mounted) setState(() => _applyNavSettings(settings));
    } catch (_) {}
  }

  int _selectedIndex(BuildContext context) {
    final path = GoRouterState.of(context).uri.path;
    if (widget.projectId == null) return 0;
    return projectNavIndexForPath(_navItems(), path);
  }

  String _locationFor(int i, BuildContext context) {
    final id = widget.projectId;
    final uriQ = GoRouterState.of(context).uri.queryParameters;
    final periodQ = PeriodFilter.queryFromUri(uriQ) ?? PeriodState.instance.period.toQuery();
    if (id == null) return '/projects';
    final items = _navItems();
    if (i < 0 || i >= items.length) return '/projects';
    final suffix = items[i].suffix;
    final path = suffix.isEmpty ? '/p/$id' : '/p/$id$suffix';
    final q = EnvironmentState.replaceInQuery(
      Map<String, String>.from(periodQ),
      EnvironmentState.instance.environment,
    );
    return Uri(path: path, queryParameters: q.isEmpty ? null : q).toString();
  }

  void _onNav(int i, BuildContext context) {
    if (i > 0 && widget.projectId == null) return;
    context.go(_locationFor(i, context));
    if (_scaffoldKey.currentState?.isDrawerOpen ?? false) {
      Navigator.of(context).pop();
    }
  }

  Widget _sidebarNav(BuildContext context, {required bool extended, required int selected}) {
    if (widget.projectId == null) {
      final path = GoRouterState.of(context).uri.path;
      final onAlerts = path.startsWith('/alerts');
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _NavTile(
            icon: Icons.folder_outlined,
            activeIcon: Icons.folder,
            label: 'Projects',
            selected: !onAlerts,
            extended: extended,
            location: '/projects',
            onTap: () => context.go('/projects'),
          ),
          _NavTile(
            icon: Icons.notifications_outlined,
            activeIcon: Icons.notifications,
            label: 'Alerts',
            selected: onAlerts,
            extended: extended,
            location: '/alerts',
            onTap: () => context.go('/alerts'),
          ),
        ],
      );
    }

    final items = _navItems();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < items.length; i++)
          if (items[i].group == ProjectNavGroup.primary)
            _NavTile(
              icon: items[i].icon,
              activeIcon: items[i].activeIcon,
              label: items[i].label,
              selected: selected == i,
              extended: extended,
              location: _locationFor(i, context),
              onTap: () => _onNav(i, context),
            ),
      ],
    );
  }

  Widget _pinnedProjectNav(BuildContext context,
      {required bool extended, required int selected}) {
    if (widget.projectId == null) return const SizedBox.shrink();
    final items = _navItems();
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: ScoutTokens.light.line)),
      ),
      child: Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < items.length; i++)
              if (items[i].group == ProjectNavGroup.footer)
                _NavTile(
                  icon: items[i].icon,
                  activeIcon: items[i].activeIcon,
                  label: items[i].label,
                  selected: selected == i,
                  extended: extended,
                  location: _locationFor(i, context),
                  onTap: () => _onNav(i, context),
                ),
          ],
        ),
      ),
    );
  }

  Widget _sidebarHeader({required bool extended, VoidCallback? onLogoTap}) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        extended ? ScoutSpace.s16 : ScoutSpace.s12,
        ScoutSpace.s24,
        extended ? ScoutSpace.s16 : ScoutSpace.s12,
        ScoutSpace.s16,
      ),
      child: ScoutLogo(
        compact: !extended,
        showTagline: false,
        onSidebar: false,
        iconSize: 40,
        onTap: onLogoTap ??
            () => context.go(widget.projectId == null
                ? '/projects'
                : '/p/${widget.projectId}'),
      ),
    );
  }

  Widget _sidebarFooter(BuildContext context, {required bool extended}) {
    if (widget.projectId == null) return const SizedBox.shrink();
    const t = ScoutTokens.light;
    return Padding(
      padding: const EdgeInsets.all(ScoutSpace.s16),
      child: extended
          ? Container(
              padding: const EdgeInsets.all(ScoutSpace.s12),
              decoration: BoxDecoration(
                color: t.soft,
                borderRadius: BorderRadius.circular(ScoutRadii.r16),
              ),
              child: InkWell(
                onTap: () => context.go('/projects'),
                borderRadius: BorderRadius.circular(ScoutRadii.r16),
                child: Row(
                  children: [
                    Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        gradient: t.brandGradient,
                        borderRadius: BorderRadius.circular(ScoutRadii.r12),
                      ),
                      child: const Icon(Icons.apps_rounded, color: Colors.white, size: 16),
                    ),
                    const SizedBox(width: ScoutSpace.s8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _projectName ?? 'Project',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ScoutType.uiLabel(color: t.ink),
                          ),
                          Text('Production', style: ScoutType.small(color: t.muted).copyWith(fontSize: 12)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            )
          : IconButton(
              onPressed: () => context.go('/projects'),
              icon: Icon(Icons.swap_horiz_rounded, color: t.muted),
              tooltip: 'Switch project',
            ),
    );
  }

  Widget _sidebarChrome({required bool extended, required Widget child}) {
    const t = ScoutTokens.light;
    return Container(
      width: extended ? 208 : 72,
      margin: const EdgeInsets.all(ScoutSpace.s16),
      decoration: BoxDecoration(
        color: t.card,
        borderRadius: BorderRadius.circular(ScoutRadii.r24),
        boxShadow: t.sh2,
      ),
      child: child,
    );
  }

  Widget _bottomNav(BuildContext context, {required int selected}) {
    const t = ScoutTokens.light;
    final items = widget.projectId == null
        ? const <({IconData icon, IconData active, String label})>[
            (icon: Icons.folder_outlined, active: Icons.folder, label: 'Projects'),
            (icon: Icons.notifications_outlined, active: Icons.notifications, label: 'Alerts'),
          ]
        : [
            for (final item in _navItems())
              if (item.group == ProjectNavGroup.primary)
                (icon: item.icon, active: item.activeIcon, label: item.label),
          ];

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        child: Container(
          height: 72,
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.92),
            borderRadius: BorderRadius.circular(ScoutRadii.r24),
            boxShadow: const [
              BoxShadow(color: Color(0x0F0F1222), offset: Offset(0, 1), blurRadius: 2),
              BoxShadow(color: Color(0x470F1222), offset: Offset(0, 16), blurRadius: 40, spreadRadius: -12),
            ],
          ),
          child: Row(
            children: [
              for (var i = 0; i < items.length; i++)
                Expanded(
                  child: Material(
                    color: selected == i ? t.blueTint : Colors.transparent,
                    borderRadius: BorderRadius.circular(ScoutRadii.r16),
                    child: InkWell(
                      onTap: () {
                        if (widget.projectId == null) {
                          context.go(i == 0 ? '/projects' : '/alerts');
                        } else {
                          _onNav(i, context);
                        }
                      },
                      borderRadius: BorderRadius.circular(ScoutRadii.r16),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            selected == i ? items[i].active : items[i].icon,
                            size: 22,
                            color: selected == i ? t.blueInk : t.muted,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            items[i].label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontFamily: ScoutFonts.body,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: selected == i ? t.blueInk : t.muted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _mainColumn(BuildContext context,
      {required Widget topBar,
      required Widget content,
      required bool compact}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        topBar,
        Expanded(child: content),
        // Brand footer is desktop-only. On compact, bottom nav already owns
        // the chrome — stacking both leaves almost no scroll viewport.
        if (!compact) DashboardFooter(compact: compact),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    DashboardScope.projectId = widget.projectId;
    final path = GoRouterState.of(context).uri.path;
    DashboardScope.route = path;
    if (_lastPath != null && _lastPath!.contains('/settings') && !path.contains('/settings')) {
      _refreshNavVisibility();
    }
    _lastPath = path;

    final compact = isCompact(context);
    final extended = isExpanded(context);
    final selected = _selectedIndex(context);
    final projectId = widget.projectId;
    final crumb = dashboardBackCrumb(path, projectId);

    final topBar = ListenableBuilder(
      listenable: Listenable.merge([PeriodState.instance, EnvironmentState.instance]),
      builder: (context, _) {
        final env = EnvironmentState.instance.environment;
        final envOpts = EnvironmentState.instance.options;
        final envChoices = [
          ...envOpts,
          if (env != null && !envOpts.contains(env)) env,
        ];
        return _TopBar(
        compact: compact,
        // Compact: menu drawer for switch-project (not a second "Back to Projects").
        // Every nested page keeps one contextual back in this bar, including errors.
        drawerMode: compact,
        projectName: _projectName,
        period: PeriodState.instance.period,
        environment: env,
        environmentOptions: envChoices,
        detailBackLabel: crumb?.label,
        onDetailBack: crumb == null
            ? null
            : () => popOrGo(context, crumb.location),
        onMenu: () async {
          // Settings toggles (WAF / API hits) may have changed since last load.
          await _refreshNavVisibility();
          if (!mounted) return;
          _scaffoldKey.currentState?.openDrawer();
        },
        onProjects: () => context.go('/projects'),
        onPeriodChanged: (p) async {
          await PeriodState.instance.setPeriod(p);
          final id = widget.projectId;
          if (id != null) unawaited(_loadEnvFacets(id));
          if (!context.mounted) return;
          final uri = GoRouterState.of(context).uri;
          if (!uri.path.startsWith('/p/')) return;
          context.go(uri.replace(queryParameters: PeriodFilter.replaceInQuery(uri.queryParameters, p)).toString());
        },
        onEnvironmentChanged: (next) async {
          await EnvironmentState.instance.setEnvironment(next);
          if (!context.mounted) return;
          final uri = GoRouterState.of(context).uri;
          if (!uri.path.startsWith('/p/')) return;
          context.go(
            uri
                .replace(
                  queryParameters: EnvironmentState.replaceInQuery(uri.queryParameters, next),
                )
                .toString(),
          );
        },
      );
      },
    );

    final content = ColoredBox(
      color: ScoutTokens.light.bg,
      child: PageStorage(bucket: _pageBucket, child: widget.child),
    );

    final sidebarColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _sidebarHeader(extended: extended),
        Expanded(
          child: Column(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  child: _sidebarNav(context, extended: extended, selected: selected),
                ),
              ),
              _pinnedProjectNav(context, extended: extended, selected: selected),
            ],
          ),
        ),
        _sidebarFooter(context, extended: extended),
      ],
    );

    if (compact) {
      // Floating bottom nav overlays the body; keep one clearance pad so
      // scroll content is not trapped under the pill (no second sticky footer).
      return Scaffold(
        key: _scaffoldKey,
        backgroundColor: ScoutTokens.light.bg,
        extendBody: true,
        drawer: Drawer(
          child: SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _sidebarHeader(
                  extended: true,
                  onLogoTap: () {
                    Navigator.of(context).pop();
                    context.go(projectId == null ? '/projects' : '/p/$projectId');
                  },
                ),
                Expanded(
                  child: ListView(
                    children: [
                      _sidebarNav(context, extended: true, selected: selected),
                      _pinnedProjectNav(context, extended: true, selected: selected),
                    ],
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.swap_horiz_rounded),
                  title: const Text('Switch project'),
                  subtitle: _projectName == null ? null : Text(_projectName!),
                  onTap: () {
                    Navigator.of(context).pop();
                    context.go('/projects');
                  },
                ),
              ],
            ),
          ),
        ),
        body: _mainColumn(
          context,
          topBar: topBar,
          content: Padding(
            padding: const EdgeInsets.only(bottom: 96),
            child: content,
          ),
          compact: true,
        ),
        bottomNavigationBar: _bottomNav(context, selected: selected),
      );
    }

    return Scaffold(
      backgroundColor: ScoutTokens.light.bg,
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _sidebarChrome(extended: extended, child: sidebarColumn),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(0, ScoutSpace.s16, ScoutSpace.s16, ScoutSpace.s16),
              child: _mainColumn(context, topBar: topBar, content: content, compact: false),
            ),
          ),
        ],
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.compact,
    required this.drawerMode,
    required this.projectName,
    required this.period,
    required this.environment,
    required this.environmentOptions,
    required this.onMenu,
    required this.onProjects,
    required this.onPeriodChanged,
    required this.onEnvironmentChanged,
    this.detailBackLabel,
    this.onDetailBack,
  });

  final bool compact;
  final bool drawerMode;
  final String? projectName;
  final PeriodFilter period;
  final String? environment;
  final List<String> environmentOptions;
  final VoidCallback onMenu;
  final VoidCallback onProjects;
  final ValueChanged<PeriodFilter> onPeriodChanged;
  final ValueChanged<String?> onEnvironmentChanged;
  final String? detailBackLabel;
  final VoidCallback? onDetailBack;

  @override
  Widget build(BuildContext context) {
    final showDetailBack = detailBackLabel != null && onDetailBack != null;
    return Material(
      color: AppTheme.panel,
      elevation: 0,
      child: Container(
        padding: EdgeInsets.symmetric(
            horizontal: compact ? 12 : 20, vertical: compact ? 10 : 12),
        decoration: BoxDecoration(
          color: AppTheme.panel,
          border: const Border(bottom: BorderSide(color: AppTheme.border)),
          boxShadow: [
            BoxShadow(
                color: Colors.black.withValues(alpha: 0.03),
                blurRadius: 8,
                offset: const Offset(0, 2))
          ],
        ),
        child: Row(
          children: [
            if (drawerMode && projectName != null)
              IconButton(
                  onPressed: onMenu,
                  icon: const Icon(Icons.menu, size: 22),
                  tooltip: 'Menu')
            else if (drawerMode)
              const Padding(
                  padding: EdgeInsets.only(right: 4),
                  child: ScoutLogo(compact: true, iconSize: 32)),
            if (showDetailBack)
              TextButton.icon(
                onPressed: onDetailBack,
                icon: const Icon(Icons.arrow_back, size: 18),
                label: Text(detailBackLabel!),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  visualDensity: VisualDensity.compact,
                ),
              ),
            if (projectName != null) ...[
              if (!drawerMode && !showDetailBack)
                TextButton.icon(
                  onPressed: onProjects,
                  icon: const Icon(Icons.arrow_back, size: 16),
                  label: Text(compact ? 'Back' : 'Projects'),
                ),
              if (!compact)
                const Text(' / ', style: TextStyle(color: AppTheme.muted)),
              Expanded(
                child: Text(
                  projectName!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: compact ? 13 : 15,
                      color: AppTheme.text),
                ),
              ),
              if (compact) ...[
                PopupMenuButton<String?>(
                  tooltip: 'Environment · ${environment ?? 'All'}',
                  initialValue: environment,
                  onSelected: onEnvironmentChanged,
                  itemBuilder: (_) => [
                    const PopupMenuItem<String?>(value: null, child: Text('All')),
                    for (final e in environmentOptions)
                      PopupMenuItem<String?>(value: e, child: Text(e)),
                  ],
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 4),
                    child: Icon(Icons.layers_outlined, size: 20),
                  ),
                ),
                IconButton(
                  tooltip: 'Time range · ${period.label()}',
                  onPressed: () => showPeriodPicker(context, current: period, onSelected: onPeriodChanged),
                  icon: const Icon(Icons.date_range, size: 20),
                ),
              ] else ...[
                SizedBox(
                  width: 160,
                  child: FacetDropdown(
                    label: 'Environment',
                    options: environmentOptions,
                    selected: environment,
                    onSelected: onEnvironmentChanged,
                  ),
                ),
                const SizedBox(width: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: PeriodFilterBar(value: period, onChanged: onPeriodChanged),
                ),
              ],
            ] else ...[
              if (!drawerMode) ...[
                ScoutLogo(
                    compact: compact,
                    iconSize: 32,
                    onTap: () => context.go('/projects')),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Text(
                  compact ? 'Projects' : 'Your projects',
                  style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: compact ? 14 : 16,
                      color: AppTheme.text),
                ),
              ),
            ],
            if (AuthService.instance.isAdmin && projectName == null)
              TextButton.icon(
                onPressed: () => context.go('/admin/users'),
                icon: const Icon(Icons.admin_panel_settings_outlined, size: 18),
                label: Text(compact ? '' : 'Team'),
              ),
            PopupMenuButton<String>(
              tooltip: 'Account',
              onSelected: (v) async {
                if (v == 'logout') {
                  await AuthService.instance.logout();
                  if (context.mounted) context.go('/login');
                } else if (v == 'alerts') {
                  context.go('/alerts');
                } else if (v == 'admin') {
                  context.go('/admin/users');
                } else if (v == 'notifications') {
                  context.go('/admin/notifications');
                }
              },
              itemBuilder: (_) => [
                PopupMenuItem(
                    enabled: false,
                    child: Text(AuthService.instance.email,
                        style: const TextStyle(
                            fontSize: 12, color: AppTheme.muted))),
                const PopupMenuItem(value: 'alerts', child: Text('Alerts')),
                if (AuthService.instance.isAdmin)
                  const PopupMenuItem(
                      value: 'admin', child: Text('Team & permissions')),
                if (AuthService.instance.isPlatformOwner)
                  const PopupMenuItem(
                      value: 'notifications',
                      child: Text('Notification channels')),
                const PopupMenuItem(value: 'logout', child: Text('Sign out')),
              ],
              child: Padding(
                padding: const EdgeInsets.only(left: 8),
                child: CircleAvatar(
                  radius: compact ? 14 : 16,
                  backgroundColor: AppTheme.primarySoft,
                  child: Text(
                    AuthService.instance.email.isNotEmpty
                        ? AuthService.instance.email[0].toUpperCase()
                        : '?',
                    style: const TextStyle(
                        color: AppTheme.primary,
                        fontWeight: FontWeight.w700,
                        fontSize: 13),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: EdgeInsets.symmetric(
                  horizontal: compact ? 8 : 12, vertical: compact ? 4 : 6),
              decoration: BoxDecoration(
                color: AppTheme.success.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(20),
                border:
                    Border.all(color: AppTheme.success.withValues(alpha: 0.25)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                      width: 6,
                      height: 6,
                      decoration: const BoxDecoration(
                          color: AppTheme.success, shape: BoxShape.circle)),
                  if (!compact) ...[
                    const SizedBox(width: 8),
                    const Text('Live',
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: AppTheme.success)),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NavTile extends StatelessWidget {
  const _NavTile({
    required this.icon,
    required this.activeIcon,
    required this.label,
    required this.selected,
    required this.extended,
    required this.location,
    required this.onTap,
    this.badgeCount,
  });

  final IconData icon;
  final IconData activeIcon;
  final String label;
  final bool selected;
  final bool extended;
  final String location;
  final VoidCallback onTap;
  final int? badgeCount;

  @override
  Widget build(BuildContext context) {
    const t = ScoutTokens.light;
    final accent = selected ? t.blueInk : t.muted;
    final tile = Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(ScoutRadii.r16),
        hoverColor: t.soft,
        child: Tooltip(
          message: extended ? '' : label,
          child: Semantics(
            label: label,
            selected: selected,
            button: true,
            child: Container(
              height: extended ? 48 : 48,
              margin: EdgeInsets.symmetric(
                horizontal: extended ? ScoutSpace.s16 : ScoutSpace.s12,
                vertical: 2,
              ),
              padding: EdgeInsets.symmetric(horizontal: extended ? ScoutSpace.s16 : 0),
              decoration: BoxDecoration(
                color: selected ? t.blueTint : Colors.transparent,
                borderRadius: BorderRadius.circular(ScoutRadii.r16),
              ),
              child: extended
                  ? Row(
                      children: [
                        Icon(selected ? activeIcon : icon, color: accent, size: 20),
                        const SizedBox(width: ScoutSpace.s12),
                        Expanded(
                          child: Text(
                            label,
                            style: ScoutType.body(color: accent).copyWith(fontWeight: FontWeight.w600),
                          ),
                        ),
                        if (badgeCount != null && badgeCount! > 0) CountBadge(count: badgeCount!),
                      ],
                    )
                  : Stack(
                      alignment: Alignment.center,
                      children: [
                        Icon(selected ? activeIcon : icon, color: accent, size: 22),
                        if (badgeCount != null && badgeCount! > 0)
                          Positioned(
                            top: 6,
                            right: 6,
                            child: CountBadge(count: badgeCount!),
                          ),
                      ],
                    ),
            ),
          ),
        ),
      ),
    );

    return Link(uri: Uri.parse(location), builder: (context, _) => tile);
  }
}
