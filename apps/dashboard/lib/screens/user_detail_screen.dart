import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../services/dashboard_log_service.dart';
import '../services/api_client.dart';
import '../services/period_state.dart';
import '../services/screen_cache.dart';
import '../theme/app_theme.dart';
import '../utils/clipboard.dart';
import '../utils/date_range.dart';
import '../utils/display_safe.dart';
import '../utils/nav.dart';
import '../utils/responsive.dart';
import '../utils/user_identity.dart';
import '../widgets/detail_panel.dart';
import '../widgets/panel.dart';
import '../utils/screen_load.dart';
import '../widgets/page_header.dart';
import '../widgets/period_picker.dart';
import '../widgets/ui/scout_segmented.dart';

enum _UserTable { sessions, requests, screens }

class UserDetailScreen extends StatefulWidget {
  const UserDetailScreen({super.key, required this.projectId, required this.userId});

  final String projectId;
  final String userId;

  @override
  State<UserDetailScreen> createState() => _UserDetailScreenState();
}

class _UserDetailScreenState extends State<UserDetailScreen> {
  static const _pageSize = 50;
  final _api = ScoutApi();
  Map<String, dynamic>? _user;
  List<Map<String, dynamic>> _sessions = [];
  List<Map<String, dynamic>> _requests = [];
  List<Map<String, dynamic>> _screens = [];
  String? _sessionCursor;
  String? _requestCursor;
  bool _sessionsHasMore = false;
  bool _requestsHasMore = false;
  bool _loadingMore = false;
  bool _loading = true;
  bool _refreshing = false;
  bool _hasData = false;
  Object? _error;
  String? _identityMode;
  bool _revealed = false;
  _UserTable _table = _UserTable.requests;
  late PeriodFilter _period = PeriodState.instance.period;
  bool _ignoreGlobalPeriod = false;

  String get _cacheKey => screenCacheKey(
        'user-detail',
        projectId: widget.projectId,
        period: _period,
        extra: {'userId': widget.userId},
      );

  @override
  void initState() {
    super.initState();
    PeriodState.instance.addListener(_onGlobalPeriod);
    if (_period != PeriodState.instance.period) {
      _ignoreGlobalPeriod = true;
      PeriodState.instance.setPeriod(_period);
      _ignoreGlobalPeriod = false;
    }
    _loadIdentity();
    if (!_restore()) _load();
  }

  @override
  void didUpdateWidget(covariant UserDetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.userId != widget.userId || oldWidget.projectId != widget.projectId) {
      _revealed = false;
      _hasData = false;
      _user = null;
      if (!_restore()) _load();
    }
  }

  @override
  void dispose() {
    PeriodState.instance.removeListener(_onGlobalPeriod);
    super.dispose();
  }

  void _onGlobalPeriod() {
    if (!mounted || _ignoreGlobalPeriod) return;
    final next = PeriodState.instance.period;
    if (next == _period) return;
    setState(() => _period = next);
    if (!_restore()) _load();
  }

  Future<void> _loadIdentity() async {
    try {
      final settings = await _api.fetchProjectSettings(widget.projectId);
      final mode = settings['identityMode']?.toString();
      if (!mounted) return;
      setState(() {
        _identityMode = mode == 'off' || mode == 'full' || mode == 'hashed' ? mode : 'hashed';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _identityMode = 'hashed');
    }
  }

  bool get _canReveal => canRevealUserIdentity(widget.projectId, _identityMode);

  Future<void> _reveal() async {
    if (!_canReveal || _revealed) return;
    await logIdentityReveal(projectId: widget.projectId, userId: widget.userId);
    if (!mounted) return;
    setState(() => _revealed = true);
  }

  bool _restore() {
    final cached = ScreenCache.instance.read<Map<String, Object>>(_cacheKey);
    if (cached == null) return false;
    final user = cached['user'];
    final sessions = cached['sessions'];
    final requests = cached['requests'];
    final screens = cached['screens'];
    if (user is! Map || sessions is! List || requests is! List || screens is! List) return false;
    _user = Map<String, dynamic>.from(user);
    _sessions = sessions.cast<Map<String, dynamic>>();
    _requests = requests.cast<Map<String, dynamic>>();
    _screens = screens.cast<Map<String, dynamic>>();
    _sessionCursor = cached['sessionCursor'] as String?;
    _requestCursor = cached['requestCursor'] as String?;
    _sessionsHasMore = cached['sessionsHasMore'] == true;
    _requestsHasMore = cached['requestsHasMore'] == true;
    _hasData = true;
    _loading = false;
    _refreshing = false;
    _error = null;
    return true;
  }

  void _writeCache() {
    final user = _user;
    if (user == null) return;
    ScreenCache.instance.write(_cacheKey, {
      'user': user,
      'sessions': _sessions,
      'requests': _requests,
      'screens': _screens,
      'sessionCursor': _sessionCursor,
      'requestCursor': _requestCursor,
      'sessionsHasMore': _sessionsHasMore,
      'requestsHasMore': _requestsHasMore,
    });
  }

  Future<void> _load() async {
    setState(() {
      _error = null;
      beginScreenLoad(
        hasData: _hasData,
        apply: ({required loading, required refreshing, error}) {
          _loading = loading;
          _refreshing = refreshing;
          _error = error;
        },
      );
    });
    try {
      final results = await Future.wait([
        _api.fetchUser(widget.projectId, widget.userId, period: const PeriodFilter.days(90)),
        _api.fetchSessionsPage(widget.projectId, period: _period, limit: _pageSize, userId: widget.userId),
        _api.fetchEvents(
          widget.projectId,
          type: 'network',
          userId: widget.userId,
          period: _period,
          limit: _pageSize,
          view: 'all',
        ),
        _api.fetchUserScreens(widget.projectId, widget.userId, period: _period),
      ]);
      if (!mounted) return;
      final user = results[0] as Map<String, dynamic>;
      final sessionsPage = results[1] as Map<String, dynamic>;
      final requestsPage = results[2] as Map<String, dynamic>;
      final screens = results[3] as List<Map<String, dynamic>>;
      setState(() {
        _user = user;
        _sessions = (sessionsPage['sessions'] as List).cast<Map<String, dynamic>>();
        _requests = (requestsPage['events'] as List).cast<Map<String, dynamic>>();
        _screens = screens;
        _sessionCursor = sessionsPage['nextCursor'] as String?;
        _requestCursor = requestsPage['nextCursor'] as String?;
        _sessionsHasMore = sessionsPage['hasMore'] == true;
        _requestsHasMore = requestsPage['hasMore'] == true;
        _hasData = true;
        _loading = false;
        _refreshing = false;
      });
      _writeCache();
    } catch (e) {
      DashboardLogService.record(projectId: widget.projectId, message: formatLoadError(e));
      if (mounted) {
        setState(() {
          _error = e;
          _loading = false;
          _refreshing = false;
        });
      }
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore) return;
    final sessions = _table == _UserTable.sessions;
    final cursor = sessions ? _sessionCursor : _requestCursor;
    final hasMore = sessions ? _sessionsHasMore : _requestsHasMore;
    if (_table == _UserTable.screens || !hasMore || cursor == null) return;
    setState(() => _loadingMore = true);
    try {
      if (sessions) {
        final page = await _api.fetchSessionsPage(
          widget.projectId,
          period: _period,
          limit: _pageSize,
          cursor: cursor,
          userId: widget.userId,
        );
        if (!mounted) return;
        setState(() {
          _sessions = [..._sessions, ...(page['sessions'] as List).cast<Map<String, dynamic>>()];
          _sessionsHasMore = page['hasMore'] == true;
          _sessionCursor = page['nextCursor'] as String?;
          _loadingMore = false;
        });
      } else {
        final page = await _api.fetchEvents(
          widget.projectId,
          type: 'network',
          userId: widget.userId,
          period: _period,
          limit: _pageSize,
          cursor: cursor,
          view: 'all',
        );
        if (!mounted) return;
        setState(() {
          _requests = [..._requests, ...(page['events'] as List).cast<Map<String, dynamic>>()];
          _requestsHasMore = page['hasMore'] == true;
          _requestCursor = page['nextCursor'] as String?;
          _loadingMore = false;
        });
      }
      _writeCache();
    } catch (_) {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  void _setPeriod(PeriodFilter p) {
    _period = p;
    PeriodState.instance.setPeriod(p);
    if (_restore()) {
      setState(() {});
    } else {
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    return AsyncScreenBody(
      loading: _loading && _user == null,
      refreshing: _refreshing,
      error: _error,
      onRetry: _load,
      placeholderLayout: PlaceholderLayout.detail,
      builder: _buildContent,
    );
  }

  Widget _buildContent(BuildContext context) {
    final u = _user!;
    final first = DateTime.tryParse(u['firstSeenAt'] as String? ?? '');
    final last = DateTime.tryParse(u['lastSeenAt'] as String? ?? '');
    final name = u['displayName'] as String?;
    final email = u['email'] as String?;
    final phone = u['phone'] as String?;
    final username = u['username'] as String?;
    final title = _revealed
        ? revealUserLabel(displayName: name, email: email, username: username, phone: phone, userId: widget.userId)
        : maskUserLabel(displayName: name, email: email, username: username, phone: phone, userId: widget.userId);
    void copy(String v) => copyWithFeedback(context, v);

    return ListView(
      padding: pageInsets(context, top: 16, bottom: pagePad(context)),
      children: [
        if (!isCompact(context))
          TextButton.icon(
            onPressed: () => popOrGo(context, '/p/${widget.projectId}/users'),
            icon: const Icon(Icons.arrow_back, size: 18),
            label: const Text('Users'),
          ),
        PageHeader(
          title: title,
          subtitle: _revealed
              ? [
                  if (name != null && email != null) email,
                  if (name != null || email != null) widget.userId else 'Logged-in user · merged with pre-login activity on same device',
                ].join(' · ')
              : 'Masked identity · ${shortUserId(widget.userId)}',
          period: _period,
          onPeriodTap: () => showPeriodPicker(context, current: _period, onSelected: _setPeriod),
          actions: [
            IconButton(onPressed: _load, icon: const Icon(Icons.refresh)),
            if (_canReveal && !_revealed)
              TextButton.icon(onPressed: _reveal, icon: const Icon(Icons.visibility_outlined, size: 18), label: const Text('Reveal')),
          ],
        ),
        if (u['includesGuestActivity'] == true) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppTheme.info.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppTheme.info.withValues(alpha: 0.25)),
            ),
            child: Text(
              'Includes ${u['guestEventCount'] ?? 0} pre-login events from the same install (guest id merged into this profile).',
              style: const TextStyle(fontSize: 12, color: AppTheme.text, height: 1.4),
            ),
          ),
        ],
        const SizedBox(height: 16),
        DetailSection(
          title: 'Profile',
          child: Column(children: [
            DetailRow(
              label: 'User ID',
              value: _revealed ? widget.userId : shortUserId(widget.userId),
              mono: true,
              onCopy: _revealed ? () => copy(widget.userId) : null,
            ),
            if (_revealed) ...[
              if (name != null) DetailRow(label: 'Name', value: name),
              if (email != null) DetailRow(label: 'Email', value: email),
              if (phone != null && phone.isNotEmpty) DetailRow(label: 'Phone', value: phone),
              if (username != null && username.isNotEmpty) DetailRow(label: 'Username', value: username),
            ] else
              DetailRow(
                label: 'Identity',
                value: _canReveal ? 'Hidden — Reveal (owner + Identity = Full)' : 'Hidden',
              ),
            if (first != null && last != null)
              DetailRow(label: 'Active', value: '${DateFormat.yMMMd().format(first.toLocal())} – ${DateFormat.yMMMd().add_jm().format(last.toLocal())}'),
          ]),
        ),
        const SizedBox(height: 12),
        DetailSection(
          title: 'Last app version',
          child: Column(children: [
            DetailRow(
              label: 'Version',
              value: '${u['lastAppVersionLabel'] ?? u['lastAppVersion'] ?? u['appVersion'] ?? '—'}',
              mono: true,
              onCopy: () {
                final v = '${u['lastAppVersionLabel'] ?? u['lastAppVersion'] ?? u['appVersion'] ?? ''}';
                if (v.isNotEmpty && v != '—') copy(v);
              },
            ),
            DetailRow(label: 'Build', value: '${u['lastBuildNumber'] ?? ''}'),
            DetailRow(
              label: 'Platform',
              value: [
                if (u['platform'] != null) '${u['platform']}',
                if (u['environment'] != null) '${u['environment']}',
              ].join(' · '),
            ),
            if (u['lastAppVersionSeenAt'] != null)
              DetailRow(
                label: 'Last seen on this version',
                value: DateFormat.yMMMd().add_jm().format(
                      DateTime.parse(u['lastAppVersionSeenAt'] as String).toLocal(),
                    ),
              ),
          ]),
        ),
        if (jsonListMaps(u['appVersions']).length > 1) ...[
          const SizedBox(height: 12),
          DetailSection(
            title: 'Version history',
            child: Column(
              children: [
                for (final v in jsonListMaps(u['appVersions']))
                  DetailRow(
                    label: '${v['label'] ?? v['appVersion'] ?? '—'}',
                    value: _versionHistoryLine(v),
                  ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 12),
        DetailSection(
          title: 'Client context',
          child: Column(children: [
            DetailRow(label: 'Device', value: '${u['deviceName'] ?? ''}'),
            DetailRow(label: 'Country', value: '${u['topCountry'] ?? ''}'),
            DetailRow(label: 'Release', value: '${u['release'] ?? ''}'),
            DetailRow(label: 'Environment', value: '${u['environment'] ?? ''}'),
          ]),
        ),
        const SizedBox(height: 12),
        DetailSection(
          title: 'Technical',
          child: Column(children: [
            DetailRow(label: 'Install ID', value: '${u['installId'] ?? ''}', mono: true, onCopy: u['installId'] != null ? () => copy('${u['installId']}') : null),
            DetailRow(label: 'Locale', value: '${u['locale'] ?? ''}'),
            DetailRow(label: 'Last screen', value: '${u['lastRoute'] ?? ''}'),
          ]),
        ),
        const SizedBox(height: 12),
        Wrap(spacing: 10, runSpacing: 10, children: [
          _chip('Events', '${u['eventCount']}', Icons.show_chart),
          _chip('Errors', '${u['errorCount']}', Icons.error_outline),
          _chip('Crashes', '${u['crashCount']}', Icons.bolt),
          _chip('Sessions', '${u['sessionCount']}', Icons.play_circle_outline),
          _chip('Devices', '${u['deviceCount'] ?? 1}', Icons.devices),
        ]),
        if (jsonListMaps(u['devices']).isNotEmpty) ...[
          const SizedBox(height: 20),
          const Text('Devices', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: AppTheme.text)),
          const SizedBox(height: 10),
          ...jsonListMaps(u['devices']).map((d) {
            final firstD = DateTime.tryParse(d['firstSeenAt'] as String? ?? '');
            final lastD = DateTime.tryParse(d['lastSeenAt'] as String? ?? '');
            final installId = d['installId'] as String?;
            return Container(
              margin: const EdgeInsets.only(bottom: 8),
              decoration: BoxDecoration(color: AppTheme.panel, borderRadius: BorderRadius.circular(10), border: Border.all(color: AppTheme.border)),
              clipBehavior: Clip.antiAlias,
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: installId != null ? () => context.push('/p/${widget.projectId}/devices/${Uri.encodeComponent(installId)}') : null,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(children: [
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(d['deviceName'] as String? ?? 'Device', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                          const SizedBox(height: 4),
                          Text('${d['platform'] ?? '—'} · ${d['eventCount']} events', style: const TextStyle(fontSize: 12, color: AppTheme.muted)),
                          const SizedBox(height: 4),
                          Text(
                            '${d['installId']}',
                            style: const TextStyle(fontSize: 10, color: AppTheme.muted, fontFamily: 'monospace'),
                            maxLines: 1,
                          ),
                          if (firstD != null && lastD != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text(
                                '${DateFormat.MMMd().format(firstD.toLocal())} – ${DateFormat.MMMd().format(lastD.toLocal())}',
                                style: const TextStyle(fontSize: 11, color: AppTheme.muted),
                              ),
                            ),
                        ]),
                      ),
                      if (installId != null) const Icon(Icons.chevron_right, size: 18, color: AppTheme.muted),
                    ]),
                  ),
                ),
              ),
            );
          }),
        ],
        const SizedBox(height: 20),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: ScoutSegmented<_UserTable>(
            value: _table,
            options: [
              ScoutSegmentOption(value: _UserTable.sessions, label: 'Sessions', count: _sessions.length),
              ScoutSegmentOption(value: _UserTable.requests, label: 'Requests', count: _requests.length),
              ScoutSegmentOption(value: _UserTable.screens, label: 'Screens', count: _screens.length),
            ],
            onChanged: (v) => setState(() => _table = v),
          ),
        ),
        const SizedBox(height: 12),
        DashboardPanel(
          title: switch (_table) {
            _UserTable.sessions => 'Sessions',
            _UserTable.requests => 'Requests',
            _UserTable.screens => 'Screens',
          },
          subtitle: _period.displayLabel(),
          child: _tableBody(context),
        ),
      ],
    );
  }

  Widget _tableBody(BuildContext context) {
    final empty = switch (_table) {
      _UserTable.sessions => _sessions.isEmpty,
      _UserTable.requests => _requests.isEmpty,
      _UserTable.screens => _screens.isEmpty,
    };
    if (empty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Text(
          switch (_table) {
            _UserTable.sessions => 'No sessions in this period.',
            _UserTable.requests => 'No requests in this period.',
            _UserTable.screens => 'No screens in this period.',
          },
          style: const TextStyle(fontSize: 13, color: AppTheme.muted),
        ),
      );
    }

    final table = switch (_table) {
      _UserTable.sessions => _sessionsTable(context),
      _UserTable.requests => _requestsTable(context),
      _UserTable.screens => _screensTable(),
    };
    final hasMore = switch (_table) {
      _UserTable.sessions => _sessionsHasMore,
      _UserTable.requests => _requestsHasMore,
      _UserTable.screens => false,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SingleChildScrollView(scrollDirection: Axis.horizontal, child: table),
        if (hasMore)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: _loadingMore ? null : _loadMore,
              child: Text(_loadingMore ? 'Loading…' : 'Load more'),
            ),
          ),
      ],
    );
  }

  DataTable _sessionsTable(BuildContext context) => DataTable(
        showCheckboxColumn: false,
        columnSpacing: 26,
        headingTextStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: AppTheme.muted),
        columns: const [
          DataColumn(label: Text('Started')),
          DataColumn(label: Text('Duration')),
          DataColumn(label: Text('Status')),
          DataColumn(label: Text('Last seen')),
        ],
        rows: [
          for (final s in _sessions)
            DataRow(
              onSelectChanged: (_) {
                final id = s['id']?.toString();
                if (id != null) context.push('/p/${widget.projectId}/sessions/$id');
              },
              cells: [
                DataCell(Text(_fmtTime(s['startedAt']), style: const TextStyle(fontSize: 12))),
                DataCell(Text(_fmtDur(s['durationMs']), style: const TextStyle(fontSize: 12))),
                DataCell(Text(
                  s['isActive'] == true || s['endedAt'] == null ? 'Live' : 'Ended',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: s['isActive'] == true || s['endedAt'] == null ? AppTheme.primary : AppTheme.muted,
                  ),
                )),
                DataCell(Text(_fmtTime(s['lastSeenAt'] ?? s['startedAt']), style: const TextStyle(fontSize: 12))),
              ],
            ),
        ],
      );

  DataTable _requestsTable(BuildContext context) => DataTable(
        showCheckboxColumn: false,
        columnSpacing: 26,
        headingTextStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: AppTheme.muted),
        columns: const [
          DataColumn(label: Text('Time')),
          DataColumn(label: Text('Status')),
          DataColumn(label: Text('URL')),
          DataColumn(label: Text('Screen')),
        ],
        rows: [
          for (final e in _requests)
            DataRow(
              onSelectChanged: (_) {
                final id = e['id']?.toString();
                if (id != null) context.push('/p/${widget.projectId}/events/$id');
              },
              cells: [
                DataCell(Text(_fmtTime(e['occurredAt']), style: const TextStyle(fontSize: 12))),
                DataCell(Text('${e['statusCode'] ?? '—'}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700))),
                DataCell(Text(
                  safeText(e['networkUrl']?.toString() ?? e['message']?.toString() ?? '—', maxLen: 80),
                  style: const TextStyle(fontSize: 12),
                )),
                DataCell(Text(safeText(e['route']?.toString() ?? '—'), style: const TextStyle(fontSize: 12))),
              ],
            ),
        ],
      );

  DataTable _screensTable() => DataTable(
        columnSpacing: 26,
        headingTextStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: AppTheme.muted),
        columns: const [
          DataColumn(label: Text('Screen')),
          DataColumn(label: Text('Events'), numeric: true),
          DataColumn(label: Text('Requests'), numeric: true),
          DataColumn(label: Text('Errors'), numeric: true),
          DataColumn(label: Text('Last seen')),
        ],
        rows: [
          for (final s in _screens)
            DataRow(cells: [
              DataCell(Text(safeText(s['route']?.toString() ?? '—'), style: const TextStyle(fontSize: 12))),
              DataCell(Text('${s['eventCount'] ?? 0}', style: const TextStyle(fontSize: 12))),
              DataCell(Text('${s['requestCount'] ?? 0}', style: const TextStyle(fontSize: 12))),
              DataCell(Text(
                '${s['errorCount'] ?? 0}',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: (jsonInt(s['errorCount']) ?? 0) > 0 ? FontWeight.w700 : FontWeight.w400,
                  color: (jsonInt(s['errorCount']) ?? 0) > 0 ? AppTheme.error : AppTheme.text,
                ),
              )),
              DataCell(Text(_fmtTime(s['lastSeenAt']), style: const TextStyle(fontSize: 12))),
            ]),
        ],
      );

  Widget _chip(String label, String value, IconData icon) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(color: AppTheme.panel, borderRadius: BorderRadius.circular(10), border: Border.all(color: AppTheme.border)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 16, color: AppTheme.primary),
          const SizedBox(width: 8),
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: const TextStyle(fontSize: 10, color: AppTheme.muted, fontWeight: FontWeight.w600)),
            Text(value, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
          ]),
        ]),
      );

  static String _fmtTime(dynamic raw) {
    final t = DateTime.tryParse(raw?.toString() ?? '');
    return t == null ? '—' : DateFormat('MMM d · HH:mm:ss').format(t.toLocal());
  }

  static String _fmtDur(dynamic ms) {
    if (ms == null) return '—';
    final sec = ((ms is num ? ms.toInt() : int.tryParse('$ms')) ?? 0) ~/ 1000;
    if (sec < 60) return '${sec}s';
    return '${sec ~/ 60}m ${sec % 60}s';
  }

  static String _versionHistoryLine(Map<String, dynamic> v) {
    final lastV = DateTime.tryParse(v['lastSeenAt'] as String? ?? '');
    return [
      if (lastV != null) 'last ${DateFormat.MMMd().add_jm().format(lastV.toLocal())}',
      if (v['eventCount'] != null) '${v['eventCount']} events',
      if (v['platform'] != null) '${v['platform']}',
    ].join(' · ');
  }
}
