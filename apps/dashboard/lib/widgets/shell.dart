import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:scout_models/scout_models.dart';
import 'package:url_launcher/link.dart';

import '../services/dashboard_scope.dart';
import '../services/api_client.dart';
import '../services/auth_service.dart';
import '../services/period_state.dart';
import '../theme/app_theme.dart';
import '../utils/date_range.dart';
import '../utils/project_nav.dart';
import '../utils/responsive.dart';
import '../utils/ui_visibility.dart';
import 'dashboard_footer.dart';
import 'filter_bar.dart';
import 'period_picker.dart';
import 'scout_logo.dart';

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
    try {
      final results = await Future.wait([
        _api.fetchProjects(),
        _api.fetchProjectSettings(id),
      ]);
      final projects = results[0] as List<Map<String, dynamic>>;
      final settings = results[1] as Map<String, dynamic>;
      String? name;
      for (final p in projects) {
        if (p['id'] == id) {
          name = p['name'] as String?;
          break;
        }
      }
      if (mounted) {
        setState(() {
          _projectName = name ?? id;
          _applyNavSettings(settings);
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _projectName = id;
          _wafVisible = true;
        });
      }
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
    return Uri(path: path, queryParameters: periodQ).toString();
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
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: AppTheme.sidebarBorder)),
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
      padding:
          EdgeInsets.fromLTRB(extended ? 16 : 12, 20, extended ? 16 : 12, 16),
      child: ScoutLogo(
        compact: !extended,
        showTagline: false,
        onSidebar: true,
        iconSize: extended ? 38 : 36,
        onTap: onLogoTap ??
            () => context.go(widget.projectId == null
                ? '/projects'
                : '/p/${widget.projectId}'),
      ),
    );
  }

  Widget _sidebarFooter(BuildContext context, {required bool extended}) {
    if (widget.projectId == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.all(12),
      child: extended
          ? OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: AppTheme.onSidebar,
                side: const BorderSide(color: AppTheme.sidebarBorder),
              ),
              onPressed: () => context.go('/projects'),
              icon: const Icon(Icons.swap_horiz, size: 16),
              label: const Text('Switch project'),
            )
          : IconButton(
              onPressed: () => context.go('/projects'),
              icon:
                  const Icon(Icons.swap_horiz, color: AppTheme.onSidebarMuted),
              tooltip: 'Switch project',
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
        DashboardFooter(compact: compact),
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

    final drawerMode = useDrawerNav(context);
    final wide = !drawerMode &&
        MediaQuery.sizeOf(context).width >= Breakpoints.shellDrawer;
    final extended = wide;
    final selected = _selectedIndex(context);
    final compact = isMobile(context);

    final topBar = ListenableBuilder(
      listenable: PeriodState.instance,
      builder: (context, _) => _TopBar(
        compact: compact,
        drawerMode: drawerMode,
        projectName: _projectName,
        period: PeriodState.instance.period,
        onMenu: () => _scaffoldKey.currentState?.openDrawer(),
        onProjects: () => context.go('/projects'),
        onPeriodChanged: (p) async {
          await PeriodState.instance.setPeriod(p);
          if (!context.mounted) return;
          final uri = GoRouterState.of(context).uri;
          if (!uri.path.startsWith('/p/')) return;
          context.go(uri.replace(queryParameters: PeriodFilter.replaceInQuery(uri.queryParameters, p)).toString());
        },
      ),
    );

    final content = DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFF8FAFC), Color(0xFFF1F5F9)],
        ),
      ),
      child: PageStorage(bucket: _pageBucket, child: widget.child),
    );

    if (drawerMode) {
      return Scaffold(
        key: _scaffoldKey,
        backgroundColor: AppTheme.bg,
        drawer: widget.projectId == null
            ? null
            : Drawer(
                backgroundColor: AppTheme.sidebar,
                child: SafeArea(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _sidebarHeader(extended: true),
                      if (_projectName != null)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                          child: Text(
                            _projectName!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 13,
                                color: AppTheme.onSidebar),
                          ),
                        ),
                      Expanded(
                        child: Column(
                          children: [
                            Expanded(
                                child: SingleChildScrollView(
                                    child: _sidebarNav(context,
                                        extended: true, selected: selected))),
                            _pinnedProjectNav(context,
                                extended: true, selected: selected),
                          ],
                        ),
                      ),
                      _sidebarFooter(context, extended: true),
                    ],
                  ),
                ),
              ),
        body: _mainColumn(context,
            topBar: topBar, content: content, compact: compact),
      );
    }

    return Scaffold(
      backgroundColor: AppTheme.bg,
      body: Row(
        children: [
          Container(
            width: extended ? 232 : 76,
            decoration: BoxDecoration(
              color: AppTheme.sidebar,
              border: const Border(
                  right: BorderSide(color: AppTheme.sidebarBorder)),
              boxShadow: [
                BoxShadow(
                    color: Colors.black.withValues(alpha: 0.18),
                    blurRadius: 16,
                    offset: const Offset(2, 0))
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _sidebarHeader(extended: extended),
                if (extended && _projectName != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 8),
                      decoration: BoxDecoration(
                        color: AppTheme.sidebarElevated,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: AppTheme.sidebarBorder),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.folder_outlined,
                              size: 14, color: AppTheme.sidebarActive),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _projectName!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 12,
                                  color: AppTheme.onSidebar),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                Expanded(
                  child: Column(
                    children: [
                      Expanded(
                          child: SingleChildScrollView(
                              child: _sidebarNav(context,
                                  extended: extended, selected: selected))),
                      _pinnedProjectNav(context,
                          extended: extended, selected: selected),
                    ],
                  ),
                ),
                _sidebarFooter(context, extended: extended),
              ],
            ),
          ),
          Expanded(
              child: _mainColumn(context,
                  topBar: topBar, content: content, compact: compact)),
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
    required this.onMenu,
    required this.onProjects,
    required this.onPeriodChanged,
  });

  final bool compact;
  final bool drawerMode;
  final String? projectName;
  final PeriodFilter period;
  final VoidCallback onMenu;
  final VoidCallback onProjects;
  final ValueChanged<PeriodFilter> onPeriodChanged;

  @override
  Widget build(BuildContext context) {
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
            if (projectName != null) ...[
              if (!drawerMode)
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
              if (compact)
                IconButton(
                  tooltip: 'Time range · ${period.label()}',
                  onPressed: () => showPeriodPicker(context, current: period, onSelected: onPeriodChanged),
                  icon: const Icon(Icons.date_range, size: 20),
                )
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: PeriodFilterBar(value: period, onChanged: onPeriodChanged),
                ),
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

class _AdvancedToggle extends StatelessWidget {
  const _AdvancedToggle(
      {required this.extended,
      required this.expanded,
      required this.selected,
      required this.onTap});

  final bool extended;
  final bool expanded;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = selected ? AppTheme.sidebarActive : AppTheme.onSidebarMuted;
    final tile = Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        hoverColor: AppTheme.sidebarHover.withValues(alpha: 0.6),
        child: Container(
          margin:
              EdgeInsets.symmetric(horizontal: extended ? 10 : 8, vertical: 2),
          padding: EdgeInsets.symmetric(
              horizontal: extended ? 12 : 0, vertical: 11),
          decoration: BoxDecoration(
            color: selected
                ? AppTheme.sidebarActive.withValues(alpha: 0.14)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            border: selected
                ? Border.all(color: AppTheme.sidebarActive.withValues(alpha: 0.35))
                : null,
          ),
          child: Row(
            mainAxisAlignment:
                extended ? MainAxisAlignment.start : MainAxisAlignment.center,
            children: [
              Icon(expanded ? Icons.expand_less : Icons.layers_outlined,
                  color: accent, size: 20),
              if (extended) ...[
                const SizedBox(width: 12),
                Expanded(
                    child: Text('Advanced',
                        style: TextStyle(
                            color: accent,
                            fontSize: 13,
                            fontWeight:
                                selected ? FontWeight.w600 : FontWeight.w500))),
                Icon(expanded ? Icons.expand_less : Icons.expand_more,
                    color: accent, size: 18),
              ],
            ],
          ),
        ),
      ),
    );
    return Semantics(
      container: true,
      button: true,
      expanded: expanded,
      label: 'Advanced',
      onTap: onTap,
      child: extended ? tile : Tooltip(message: 'Advanced', child: tile),
    );
  }
}

class _NavTile extends StatelessWidget {
  const _NavTile(
      {required this.icon,
      required this.activeIcon,
      required this.label,
      required this.selected,
      required this.extended,
      required this.location,
      required this.onTap});

  final IconData icon;
  final IconData activeIcon;
  final String label;
  final bool selected;
  final bool extended;
  final String location;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = selected ? AppTheme.sidebarActive : AppTheme.onSidebarMuted;
    return Link(
      uri: Uri.parse(location),
      builder: (context, _) => Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          hoverColor: AppTheme.sidebarHover.withValues(alpha: 0.6),
          child: Container(
            margin: EdgeInsets.symmetric(
                horizontal: extended ? 10 : 8, vertical: 2),
            padding: EdgeInsets.symmetric(
                horizontal: extended ? 12 : 0, vertical: 11),
            decoration: BoxDecoration(
              color: selected
                  ? AppTheme.sidebarActive.withValues(alpha: 0.14)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(10),
              border: selected
                  ? Border.all(
                      color: AppTheme.sidebarActive.withValues(alpha: 0.35))
                  : null,
            ),
            child: Row(
              mainAxisAlignment:
                  extended ? MainAxisAlignment.start : MainAxisAlignment.center,
              children: [
                Icon(selected ? activeIcon : icon, color: accent, size: 20),
                if (extended) ...[
                  const SizedBox(width: 12),
                  Expanded(
                      child: Text(label,
                          style: TextStyle(
                              color: accent,
                              fontSize: 13,
                              fontWeight: selected
                                  ? FontWeight.w600
                                  : FontWeight.w500))),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
