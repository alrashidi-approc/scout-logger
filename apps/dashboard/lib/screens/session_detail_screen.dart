import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'package:go_router/go_router.dart';

import '../services/dashboard_log_service.dart';
import '../services/api_client.dart';
import '../services/screen_cache.dart';
import '../theme/app_theme.dart';
import '../widgets/grouped_session_timeline.dart';
import '../utils/friction_view.dart';
import '../utils/responsive.dart';
import '../utils/screen_load.dart';
import '../utils/user_identity.dart';
import '../widgets/affected_users_panel.dart';
import '../widgets/page_header.dart';

class SessionDetailScreen extends StatefulWidget {
  const SessionDetailScreen(
      {super.key, required this.projectId, required this.sessionId});

  final String projectId;
  final String sessionId;

  @override
  State<SessionDetailScreen> createState() => _SessionDetailScreenState();
}

class _SessionDetailScreenState extends State<SessionDetailScreen> {
  final _api = ScoutApi();
  Map<String, dynamic>? _session;
  bool _loading = true;
  bool _refreshing = false;
  bool _hasData = false;
  Object? _error;

  String get _cacheKey => screenCacheKey(
        'session-detail',
        projectId: widget.projectId,
        extra: {'sessionId': widget.sessionId},
      );

  @override
  void initState() {
    super.initState();
    if (!_restore()) _load();
  }

  bool _restore() {
    final cached = ScreenCache.instance.read<Map<String, dynamic>>(_cacheKey);
    if (cached == null) return false;
    _session = cached;
    _hasData = true;
    _loading = false;
    _refreshing = false;
    _error = null;
    return true;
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
      final session =
          await _api.fetchSessionTimeline(widget.projectId, widget.sessionId);
      ScreenCache.instance.write(_cacheKey, session);
      if (mounted)
        setState(() {
          _session = session;
          _hasData = true;
          _loading = false;
          _refreshing = false;
        });
    } catch (e) {
      DashboardLogService.record(
          projectId: widget.projectId, message: formatLoadError(e));
      if (mounted)
        setState(() {
          _error = e;
          _loading = false;

          _refreshing = false;
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AsyncScreenBody(
      loading: _loading && _session == null,
      refreshing: _refreshing,
      error: _error,
      onRetry: _load,
      placeholderLayout: PlaceholderLayout.detail,
      builder: _buildContent,
    );
  }

  Widget _buildContent(BuildContext context) {
    final s = _session!;
    final timeline = jsonListMaps(s['timeline']);
    final events = jsonListMaps(s['events']);
    final friction = jsonListMaps(s['friction']);
    final started = DateTime.tryParse(s['startedAt'] as String? ?? '');
    final lastSeen = sessionLastActive(s);
    final storedEnd = DateTime.tryParse(s['endedAt'] as String? ?? '');
    final isActive = s['isActive'] == true || s['endedAt'] == null;
    final ended =
        isActive ? storedEnd : _closedEnd(storedEnd, lastSeen, started);
    final durationMs = isActive
        ? s['durationMs']
        : _closedDuration(s['durationMs'], started, ended);
    final pid = widget.projectId;
    final sessionUserId = s['userId']?.toString();
    var affected = affectedUsersFromEvents(events);
    if (affected.isEmpty &&
        sessionUserId != null &&
        sessionUserId.isNotEmpty &&
        sessionUserId != 'anonymous') {
      affected = [
        {
          'userId': sessionUserId,
          'displayName': s['displayName']?.toString(),
          'email': s['email']?.toString(),
          'username': s['username']?.toString(),
          'phone': s['phone']?.toString(),
        },
      ];
    }

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: pageInsets(context, top: 16, bottom: pagePad(context)),
        children: [
          PageHeader(
            title: 'Session replay',
            subtitle: started != null
                ? DateFormat('EEEE, MMM d · HH:mm').format(started.toLocal())
                : widget.sessionId,
          ),
          const SizedBox(height: 20),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Wrap(
                spacing: 24,
                runSpacing: 12,
                children: [
                  _meta('Duration', _fmtDur(durationMs)),
                  _meta(
                    'User',
                    sessionUserId == null || sessionUserId.isEmpty
                        ? 'anonymous'
                        : maskUserLabel(userId: sessionUserId),
                  ),
                  _meta(
                      'Started',
                      started != null
                          ? DateFormat.Hms().format(started.toLocal())
                          : '—'),
                  _meta(
                      'Ended',
                      ended != null
                          ? DateFormat.Hms().format(ended.toLocal())
                          : 'still open'),
                  if (isActive && lastSeen != null)
                    _meta('Last active',
                        DateFormat.Hms().format(lastSeen.toLocal())),
                  _meta('Trail steps', '${timeline.length}'),
                  _meta('Events', '${s['eventCount'] ?? events.length}'),
                ],
              ),
            ),
          ),
          if (affected.isNotEmpty) ...[
            const SizedBox(height: 16),
            AffectedUsersPanel(
              key: ValueKey('affected-$pid-${widget.sessionId}'),
              projectId: pid,
              users: affected,
            ),
          ],
          if (friction.isNotEmpty) ...[
            const SizedBox(height: 16),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Friction',
                          style: TextStyle(
                              fontWeight: FontWeight.w700, fontSize: 16)),
                      const SizedBox(height: 8),
                      const Text(
                          'Session-level technical friction derived from navigation and network events.',
                          style:
                              TextStyle(color: AppTheme.muted, fontSize: 13)),
                      const SizedBox(height: 12),
                      for (final signal in friction)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Text(
                            [
                              frictionKindLabel(signal['kind']?.toString()),
                              if (signal['route'] != null) '${signal['route']}',
                              if (frictionEvidenceLine(signal).isNotEmpty)
                                frictionEvidenceLine(signal),
                              if (signal['traceId'] != null)
                                'trace ${signal['traceId']}',
                            ].join(' · '),
                            style: const TextStyle(
                                fontSize: 13, fontWeight: FontWeight.w600),
                          ),
                        ),
                    ]),
              ),
            ),
          ],
          const SizedBox(height: 16),
          GroupedSessionTimeline(
            session: s,
            onEventTap: (e) => context.push('/p/$pid/events/${e['id']}'),
          ),
        ],
      ),
    );
  }

  Widget _meta(String label, String value) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label,
              style: const TextStyle(
                  fontSize: 11,
                  color: AppTheme.muted,
                  fontWeight: FontWeight.w600)),
          const SizedBox(height: 2),
          Text(value, style: const TextStyle(fontWeight: FontWeight.w700)),
        ],
      );

  String _fmtDur(dynamic ms) {
    if (ms == null) return '—';
    final v = ms is num ? ms.toInt() : int.tryParse('$ms');
    if (v == null) return '—';
    if (v < 0) return '—';
    if (v == 0) return '0s';
    final sec = v ~/ 1000;
    if (sec < 60) return '${sec}s';
    return '${sec ~/ 60}m ${sec % 60}s';
  }
}

DateTime? _closedEnd(DateTime? stored, DateTime? last, DateTime? started) {
  var end = stored;
  if (last != null && (end == null || last.isAfter(end))) end = last;
  if (started != null && end != null && end.isBefore(started)) end = started;
  return end ?? stored;
}

dynamic _closedDuration(dynamic stored, DateTime? started, DateTime? ended) {
  final storedMs =
      stored is num ? stored.toInt() : int.tryParse('${stored ?? ''}');
  if (started == null || ended == null) return storedMs ?? stored;
  final computed = ended.difference(started).inMilliseconds;
  if (storedMs == null || storedMs <= 0) return computed < 0 ? 0 : computed;
  return storedMs > computed ? storedMs : computed;
}

DateTime? sessionLastActive(Map<String, dynamic> session) {
  DateTime? last;
  void consider(Object? raw) {
    final t = DateTime.tryParse('$raw');
    if (t == null) return;
    if (last == null || t.isAfter(last!)) last = t;
  }

  consider(session['lastSeenAt']);
  consider(session['startedAt']);
  for (final e in jsonListMaps(session['events'])) {
    consider(e['occurredAt']);
  }
  for (final step in [
    ...jsonListMaps(session['timeline']),
    ...jsonListMaps(session['screenTrail'])
  ]) {
    consider(step['at'] ?? step['timestamp'] ?? step['time']);
  }
  return last;
}
