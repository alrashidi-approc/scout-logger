import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../services/dashboard_log_service.dart';
import '../services/api_client.dart';
import '../services/screen_cache.dart';
import '../theme/app_theme.dart';
import '../utils/date_range.dart';
import '../utils/responsive.dart';
import '../widgets/filter_bar.dart';
import '../utils/screen_load.dart';
import '../widgets/page_header.dart';
import '../widgets/period_picker.dart';
import '../widgets/stat_card.dart';

/// Users tab: aggregates plus User ID lookup. No name/email/phone search.
class UsersScreen extends StatefulWidget {
  const UsersScreen({super.key, required this.projectId, this.initialPeriod = const PeriodFilter.days(7), this.initialQuery});

  final String projectId;
  final PeriodFilter initialPeriod;
  /// Prefills the User ID lookup field.
  final String? initialQuery;

  @override
  State<UsersScreen> createState() => _UsersScreenState();
}

class _UsersAgg {
  const _UsersAgg({required this.total, required this.newUsers, required this.returning, required this.truncated});
  final int total;
  final int newUsers;
  final int returning;
  final bool truncated;
}

class _UsersScreenState extends State<UsersScreen> {
  static const _pageSize = 100;
  static const _maxPages = 50;

  final _api = ScoutApi();
  _UsersAgg? _agg;
  bool _loading = true;
  bool _refreshing = false;
  bool _hasData = false;
  Object? _error;
  late PeriodFilter _period = widget.initialPeriod;
  late String _userIdQuery = widget.initialQuery ?? '';

  String get _cacheKey => screenCacheKey('users-agg', projectId: widget.projectId, period: _period);

  @override
  void initState() {
    super.initState();
    if (!_restore()) _load();
  }

  bool _restore() {
    final cached = ScreenCache.instance.read<Map<String, dynamic>>(_cacheKey);
    if (cached == null) return false;
    _agg = _UsersAgg(
      total: cached['total'] as int? ?? 0,
      newUsers: cached['newUsers'] as int? ?? 0,
      returning: cached['returning'] as int? ?? 0,
      truncated: cached['truncated'] == true,
    );
    _hasData = true;
    _loading = false;
    _refreshing = false;
    _error = null;
    return true;
  }

  void _syncUrl() {
    context.go(Uri(path: '/p/${widget.projectId}/users', queryParameters: _period.toQuery()).toString());
  }

  DateTime _periodStartUtc() {
    final now = DateTime.now().toUtc();
    if (_period.isHours) return now.subtract(Duration(hours: _period.hours!));
    if (_period.isPreset) return now.subtract(Duration(days: _period.days!));
    return (_period.from ?? now).toUtc();
  }

  Future<_UsersAgg> _fetchAgg() async {
    final since = _periodStartUtc();
    var total = 0;
    var newUsers = 0;
    var returning = 0;
    String? cursor;
    var truncated = false;

    for (var page = 0; page < _maxPages; page++) {
      final res = await _api.fetchUsersPage(
        widget.projectId,
        period: _period,
        limit: _pageSize,
        cursor: cursor,
      );
      final users = (res['users'] as List).cast<Map<String, dynamic>>();
      for (final u in users) {
        total++;
        final first = DateTime.tryParse(u['firstSeenAt'] as String? ?? '')?.toUtc();
        if (first != null && !first.isBefore(since)) {
          newUsers++;
        } else {
          returning++;
        }
      }
      final hasMore = res['hasMore'] == true;
      cursor = res['nextCursor'] as String?;
      if (!hasMore || cursor == null) break;
      if (page == _maxPages - 1) truncated = true;
    }

    return _UsersAgg(total: total, newUsers: newUsers, returning: returning, truncated: truncated);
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
      final agg = await _fetchAgg();
      ScreenCache.instance.write(_cacheKey, {
        'total': agg.total,
        'newUsers': agg.newUsers,
        'returning': agg.returning,
        'truncated': agg.truncated,
      });
      if (mounted) {
        setState(() {
          _agg = agg;
          _hasData = true;
          _loading = false;
          _refreshing = false;
        });
      }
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

  void _setPeriod(PeriodFilter p) {
    _period = p;
    _syncUrl();
    if (_restore()) {
      setState(() {});
    } else {
      _load();
    }
  }

  void _openPeriodPicker() => showPeriodPicker(context, current: _period, onSelected: _setPeriod);

  void _openUser(String raw) {
    final id = raw.trim();
    if (id.isEmpty) return;
    setState(() => _userIdQuery = id);
    context.push('/p/${widget.projectId}/users/${Uri.encodeComponent(id)}');
  }

  @override
  Widget build(BuildContext context) {
    final agg = _agg;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: pageInsets(context, top: pagePad(context)),
        child: PageHeader(
          title: 'Users',
          subtitle: agg == null
              ? 'Identified accounts in this period · open a user by ID'
              : '${agg.total}${agg.truncated ? '+' : ''} identified · paste a user ID to see sessions, requests, and screens',
          period: _period,
          onPeriodTap: _openPeriodPicker,
          actions: [IconButton(onPressed: _load, icon: const Icon(Icons.refresh))],
        ),
      ),
      Padding(
        padding: pageInsets(context, top: 12),
        child: FilterBar(
          period: _period,
          onPeriodChanged: _setPeriod,
          searchHint: 'User ID',
          searchValue: _userIdQuery,
          onSearch: _openUser,
        ),
      ),
      Expanded(
        child: AsyncScreenBody(
          loading: _loading,
          refreshing: _refreshing,
          error: _error,
          onRetry: _load,
          placeholderLayout: PlaceholderLayout.dashboard,
          empty: !_loading && agg != null && agg.total == 0
              ? const EmptyState(
                  icon: Icons.people_outline,
                  title: 'No identified users yet',
                  subtitle: 'When the SDK sends a real user id, counts appear here. Paste a user ID above to open that account.',
                )
              : null,
          builder: (context) {
            final a = agg!;
            return RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                key: PageStorageKey('users-agg-${widget.projectId}'),
                padding: pageInsets(context, top: 12, bottom: pagePad(context)),
                children: [
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      SizedBox(
                        width: 160,
                        child: StatCard(
                          label: 'Identified users',
                          value: '${a.total}${a.truncated ? '+' : ''}',
                          icon: Icons.people_outline,
                          color: AppTheme.primary,
                          hint: _period.displayLabel(),
                        ),
                      ),
                      SizedBox(
                        width: 160,
                        child: StatCard(
                          label: 'New',
                          value: '${a.newUsers}',
                          icon: Icons.person_add_alt_1_outlined,
                          color: AppTheme.success,
                          hint: 'First seen in period',
                        ),
                      ),
                      SizedBox(
                        width: 160,
                        child: StatCard(
                          label: 'Returning',
                          value: '${a.returning}',
                          icon: Icons.history,
                          color: AppTheme.info,
                          hint: 'Seen before this period',
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Paste a user ID above to open that account. Names stay hidden until Reveal (owner + Identity = Full).',
                    style: const TextStyle(fontSize: 12, color: AppTheme.muted, height: 1.4),
                  ),
                  if (a.truncated) ...[
                    const SizedBox(height: 8),
                    Text(
                      'Counts capped after ${_pageSize * _maxPages} users — totals may be higher.',
                      style: const TextStyle(fontSize: 12, color: AppTheme.warning),
                    ),
                  ],
                ],
              ),
            );
          },
        ),
      ),
    ]);
  }
}
