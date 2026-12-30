import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:scout_models/scout_models.dart';

import '../services/api_client.dart' show jsonListMaps, jsonMap;
import '../theme/app_theme.dart';
import '../theme/scout_tokens.dart';
import '../theme/scout_typography.dart';
import '../utils/display_safe.dart';
import 'event_detail_widgets.dart' show BreadcrumbTrail, SessionTimeline;
import 'panel.dart';
import 'ui/scout_chip.dart';
import 'ui/scout_segmented.dart';
import 'ui/search_field.dart';

const _t = ScoutTokens.light;

typedef _Shown = ({
  ScreenVisit visit,
  List<SessionTimelineEntry> entries,
  List<SessionTimelineItem> background
});

/// Session story as Screen Visits and Action Bursts, with a Raw fallback.
class GroupedSessionTimeline extends StatefulWidget {
  const GroupedSessionTimeline(
      {super.key, required this.session, required this.onEventTap});

  final Map<String, dynamic> session;
  final void Function(Map<String, dynamic> event) onEventTap;

  @override
  State<GroupedSessionTimeline> createState() => _GroupedSessionTimelineState();
}

class _GroupedSessionTimelineState extends State<GroupedSessionTimeline> {
  late List<Map<String, dynamic>> _events;
  late List<Map<String, dynamic>> _timeline;
  late List<ScreenVisit> _visits;
  final _search = TextEditingController();
  var _expanded = <String>{};
  final _filterToggled = <String>{};
  var _raw = false;
  var _problemsOnly = false;
  var _hideBackground = false;

  String get _query => _search.text.trim().toLowerCase();
  bool get _filtering => _problemsOnly || _hideBackground || _query.isNotEmpty;
  bool get _autoOpen => _problemsOnly || _query.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _group();
    _resetExpansion();
  }

  @override
  void didUpdateWidget(covariant GroupedSessionTimeline old) {
    super.didUpdateWidget(old);
    if (identical(old.session, widget.session)) return;
    _group();
    if (old.session['id'] != widget.session['id']) {
      _raw = false;
      _clearFilters();
      _resetExpansion();
    }
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _group() {
    final s = widget.session;
    _events = jsonListMaps(s['events']);
    _timeline = jsonListMaps(s['timeline']);
    final trail = s.containsKey('screenTrail')
        ? jsonListMaps(s['screenTrail'])
        : [
            for (final c in _timeline)
              if (c['type'] == 'navigation') c,
          ];
    _visits = groupSessionTimeline(
      events: _events,
      screenTrail: trail,
      screens: jsonListMaps(s['screens']),
      config: SessionTimelineConfig.fromJson(jsonMap(s['timelineConfig'])),
      sessionStartedAt: DateTime.tryParse('${s['startedAt'] ?? ''}'),
    );
  }

  void _resetExpansion() {
    _expanded = {
      for (final v in _visits)
        if (v.rollup.hasProblems) ...[
          v.id,
          for (final b in v.bursts)
            if (b.rollup.hasProblems) b.id,
        ],
    };
    if (_expanded.isEmpty) {
      for (final v in _visits) {
        if (v.entries.isNotEmpty || v.background.isNotEmpty) {
          _expanded.add(v.id);
          break;
        }
      }
    }
  }

  void _clearFilters() {
    _problemsOnly = false;
    _hideBackground = false;
    _search.clear();
    _filterToggled.clear();
  }

  void _filter(VoidCallback change) => setState(() {
        change();
        _filterToggled.clear();
      });

  bool _isOpen(String id, {bool autoOpen = true}) => _autoOpen && autoOpen
      ? !_filterToggled.contains(id)
      : _expanded.contains(id);

  void _toggle(String id, {bool autoOpen = true}) => setState(() {
        final set = _autoOpen && autoOpen ? _filterToggled : _expanded;
        if (!set.remove(id)) set.add(id);
      });

  bool _matches(Iterable<Object?> fields) => fields
      .any((f) => f != null && f.toString().toLowerCase().contains(_query));

  bool _keep(SessionTimelineItem i, bool parentMatch) {
    if (_problemsOnly && !i.isProblem) return false;
    if (_hideBackground && i.isBackground && !i.isProblem) return false;
    if (_query.isEmpty || parentMatch) return true;
    return _matches([
      i.method,
      i.path,
      if (i.url != null) safePathQuery(i.url!),
      _itemTitle(i),
      i.statusCode,
      i.actionName,
      i.event['message'] == null ? null : safeText('${i.event['message']}'),
      i.event['error'] == null ? null : safeText('${i.event['error']}'),
      i.event['errorType'],
    ]);
  }

  List<_Shown> _visible() {
    if (!_filtering) {
      return [
        for (final v in _visits)
          (visit: v, entries: v.entries, background: v.background)
      ];
    }
    final out = <_Shown>[];
    for (final v in _visits) {
      final screenMatch = _query.isNotEmpty && _matches([v.label, v.route]);
      final entries = <SessionTimelineEntry>[];
      for (final e in v.entries) {
        switch (e) {
          case SessionTimelineItem i:
            if (_keep(i, screenMatch)) entries.add(i);
          case ActionBurst b:
            final match =
                screenMatch || (_query.isNotEmpty && _matches([b.label]));
            final items = [
              for (final i in b.items)
                if (_keep(i, match)) i
            ];
            if (items.isNotEmpty) {
              entries.add(ActionBurst(
                  id: b.id,
                  kind: b.kind,
                  label: b.label,
                  items: items,
                  rollup: b.rollup));
            }
        }
      }
      final background = [
        for (final i in v.background)
          if (_keep(i, screenMatch)) i
      ];
      if (entries.isNotEmpty || background.isNotEmpty) {
        out.add((visit: v, entries: entries, background: background));
      }
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    if (_events.isEmpty) return _breadcrumbs();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _toolbar(),
        if (widget.session['eventsTruncated'] == true) ...[
          const SizedBox(height: ScoutSpace.s8),
          Text('Showing the first ${_events.length} events of this session.',
              style: ScoutType.small(color: AppTheme.warning)),
        ],
        const SizedBox(height: ScoutSpace.s16),
        if (_raw) ...[
          Card(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('All events in session',
                        style: TextStyle(
                            fontWeight: FontWeight.w700, fontSize: 16)),
                    const SizedBox(height: 8),
                    const Text(
                        'Errors, network, logs, and sessions in chronological order.',
                        style: TextStyle(color: AppTheme.muted, fontSize: 13)),
                    const SizedBox(height: 12),
                    SessionTimeline(
                        events: _events, onEventTap: widget.onEventTap),
                  ]),
            ),
          ),
          const SizedBox(height: 16),
          _breadcrumbs(),
        ] else
          _grouped(),
      ],
    );
  }

  Widget _breadcrumbs() => Card(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Breadcrumb timeline',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
            const SizedBox(height: 8),
            const Text(
                'Navigation, actions, network, and errors during this visit.',
                style: TextStyle(color: AppTheme.muted, fontSize: 13)),
            const SizedBox(height: 16),
            BreadcrumbTrail(items: _timeline),
          ]),
        ),
      );

  Widget _toolbar() => Wrap(
        spacing: ScoutSpace.s8,
        runSpacing: ScoutSpace.s8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          ScoutSegmented<bool>(
            options: const [
              ScoutSegmentOption(value: false, label: 'Grouped'),
              ScoutSegmentOption(value: true, label: 'Raw'),
            ],
            value: _raw,
            onChanged: (v) => setState(() => _raw = v),
          ),
          if (!_raw) ...[
            FilterChip(
              label: const Text('Errors & Slow only'),
              selected: _problemsOnly,
              onSelected: (v) => _filter(() => _problemsOnly = v),
            ),
            FilterChip(
              label: const Text('Hide background'),
              selected: _hideBackground,
              onSelected: (v) => _filter(() => _hideBackground = v),
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 320),
              child: ScoutSearchField(
                hint: 'Search timeline',
                controller: _search,
                onSubmitted: (_) => _filter(() {}),
                onChanged: (_) => _filter(() {}),
              ),
            ),
          ],
        ],
      );

  Widget _grouped() {
    final shown = _visible();
    return DashboardPanel(
      title: 'Session timeline',
      subtitle: 'Screen visits and the actions taken on each.',
      child: shown.isEmpty
          ? Column(children: [
              Text('No matching events',
                  style: ScoutType.body(color: _t.muted)),
              TextButton(
                  onPressed: () => setState(_clearFilters),
                  child: const Text('Clear filters')),
            ])
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [for (final s in shown) _visitCard(s)],
            ),
    );
  }

  Widget _visitCard(_Shown s) {
    final v = s.visit;
    final empty = v.entries.isEmpty && v.background.isEmpty;
    if (empty) {
      return Container(
        key: ValueKey(v.id),
        margin: const EdgeInsets.only(bottom: ScoutSpace.s8),
        padding: const EdgeInsets.all(ScoutSpace.s12),
        decoration: BoxDecoration(
          border: Border.all(color: AppTheme.border),
          borderRadius: BorderRadius.circular(ScoutRadii.r12),
        ),
        child: Row(children: [
          Icon(
            switch (v.kind) {
              ScreenVisitKind.screen => Icons.smartphone_outlined,
              ScreenVisitKind.startup => Icons.rocket_launch_outlined,
              ScreenVisitKind.activity => Icons.timeline,
            },
            size: 18,
            color: _t.blue,
          ),
          const SizedBox(width: ScoutSpace.s8),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Wrap(
                spacing: ScoutSpace.s8,
                runSpacing: ScoutSpace.s4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(v.label,
                      style: ScoutType.uiLabel(color: _t.ink)
                          .copyWith(fontWeight: FontWeight.w700)),
                  if (v.visitLabel case final n?) _chip(n),
                ],
              ),
              _summary(v.rollup, v.startedAt),
            ]),
          ),
        ]),
      );
    }
    final open = _isOpen(v.id);
    final bgId = '${v.id}-bg';
    final bgAuto = _query.isNotEmpty;
    final bgOpen = _isOpen(bgId, autoOpen: bgAuto);
    return Container(
      key: ValueKey(v.id),
      margin: const EdgeInsets.only(bottom: ScoutSpace.s8),
      decoration: BoxDecoration(
        border: Border.all(
            color: v.rollup.hasProblems
                ? _statusColor(v.rollup.status)
                : AppTheme.border),
        borderRadius: BorderRadius.circular(ScoutRadii.r12),
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              onTap: () => _toggle(v.id),
              child: Padding(
                padding: const EdgeInsets.all(ScoutSpace.s12),
                child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        switch (v.kind) {
                          ScreenVisitKind.screen => Icons.smartphone_outlined,
                          ScreenVisitKind.startup =>
                            Icons.rocket_launch_outlined,
                          ScreenVisitKind.activity => Icons.timeline,
                        },
                        size: 18,
                        color: _t.blue,
                      ),
                      const SizedBox(width: ScoutSpace.s8),
                      Expanded(
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Wrap(
                                spacing: ScoutSpace.s8,
                                runSpacing: ScoutSpace.s4,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Tooltip(
                                    message: v.route ?? v.label,
                                    child: Text(v.label,
                                        style: ScoutType.uiLabel(color: _t.ink)
                                            .copyWith(
                                                fontWeight: FontWeight.w700)),
                                  ),
                                  if (v.visitLabel case final n?) _chip(n),
                                  if (v.continued) _chip('continued'),
                                  ..._outcomeChips(v),
                                ],
                              ),
                              _summary(v.rollup, v.startedAt,
                                  items: v.items, visit: true),
                            ]),
                      ),
                      Icon(open ? Icons.expand_less : Icons.expand_more,
                          color: _t.muted),
                    ]),
              ),
            ),
            if (open)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                    ScoutSpace.s8, 0, ScoutSpace.s8, ScoutSpace.s8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (s.entries.isEmpty && s.background.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(ScoutSpace.s8),
                        child: Text('No activity recorded',
                            style: ScoutType.small(color: _t.muted)),
                      ),
                    for (final e in s.entries)
                      switch (e) {
                        SessionTimelineItem i => _itemRow(i),
                        ActionBurst b => _burst(b),
                      },
                    if (s.background.isNotEmpty) ...[
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: ActionChip(
                          avatar: Icon(
                              bgOpen ? Icons.expand_less : Icons.expand_more,
                              size: 16),
                          label: Text(
                              'Background / media (${s.background.length})'),
                          onPressed: () => _toggle(bgId, autoOpen: bgAuto),
                        ),
                      ),
                      if (bgOpen)
                        for (final i in s.background) _itemRow(i),
                    ],
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _burst(ActionBurst b) {
    final open = _isOpen(b.id);
    return Container(
      key: ValueKey(b.id),
      margin: const EdgeInsets.only(bottom: ScoutSpace.s4),
      decoration: BoxDecoration(
          color: _t.soft, borderRadius: BorderRadius.circular(ScoutRadii.r8)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(ScoutRadii.r8),
            onTap: () => _toggle(b.id),
            child: Padding(
              padding: const EdgeInsets.all(ScoutSpace.s8),
              child: Row(children: [
                Icon(
                  switch (b.kind) {
                    ActionBurstKind.screenLoad => Icons.downloading_outlined,
                    ActionBurstKind.action => Icons.touch_app_outlined,
                    ActionBurstKind.read => Icons.sync_alt,
                  },
                  size: 16,
                  color: _t.slate,
                ),
                const SizedBox(width: ScoutSpace.s8),
                Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(safeText(b.label),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: ScoutType.uiLabel(color: _t.ink)),
                        _summary(b.rollup, b.first.startTime, items: b.items),
                      ]),
                ),
                Icon(open ? Icons.expand_less : Icons.expand_more,
                    size: 18, color: _t.muted),
              ]),
            ),
          ),
          if (open)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                  ScoutSpace.s4, 0, ScoutSpace.s4, ScoutSpace.s4),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final i in b.items) _itemRow(i),
                  ]),
            ),
        ],
      ),
    );
  }

  Widget _summary(
    SessionTimelineRollup r,
    DateTime? at, {
    Iterable<SessionTimelineItem> items = const [],
    bool visit = false,
  }) {
    final union = sessionRequestUnionMs(items);
    final missingTiming = items.any((i) => i.isHttp && i.timingUnavailable);
    return Wrap(
      spacing: ScoutSpace.s8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Tooltip(
          message: visit
              ? 'From screen open to the last recorded activity, including idle time'
              : '',
          child: Text(
            [
              if (at != null) _clock(at),
              if (r.requestCount > 0)
                '${r.requestCount} request${r.requestCount == 1 ? '' : 's'}',
              if (r.durationMs > 0) '${_duration(r.durationMs)} elapsed',
              if (union != null) 'requests ${_duration(union)}',
            ].join(' · '),
            style: ScoutType.small(color: _t.muted),
          ),
        ),
        if (missingTiming && union != null)
          Tooltip(
            message:
                'Some requests have no timing, so request time may be incomplete',
            child: Text('·', style: ScoutType.small(color: _t.muted)),
          ),
        if (r.errorCount > 0)
          _badge('${r.errorCount} error${r.errorCount == 1 ? '' : 's'}',
              AppTheme.error),
        if (r.slowCount > 0) _badge('${r.slowCount} slow', AppTheme.warning),
      ],
    );
  }

  String _itemTitle(SessionTimelineItem i) {
    final e = i.event;
    final message = e['message']?.toString();
    if (i.isHttp) {
      final shown = i.url != null
          ? safePathQuery(i.url!)
          : (i.path ?? message ?? 'request');
      return [i.method, shown].whereType<String>().join(' ');
    }
    return i.actionName ?? e['errorType']?.toString() ?? message ?? i.type;
  }

  Widget _itemRow(SessionTimelineItem i) {
    final e = i.event;
    final error = e['error']?.toString();
    final title = _itemTitle(i);
    final color = i.isError
        ? AppTheme.error
        : i.isSlow
            ? AppTheme.warning
            : _t.muted;
    final duration = i.durationMs;
    final end = i.endTime;
    return InkWell(
      key: ValueKey('item-${i.index}'),
      borderRadius: BorderRadius.circular(ScoutRadii.r8),
      onTap: e['id'] == null ? null : () => widget.onEventTap(e),
      child: Padding(
        padding: const EdgeInsets.symmetric(
            horizontal: ScoutSpace.s8, vertical: ScoutSpace.s4 + 2),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Icon(Icons.circle,
                size: 8, color: i.isProblem ? color : _t.line),
          ),
          const SizedBox(width: ScoutSpace.s8),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Tooltip(
                message: i.isHttp && i.url != null
                    ? safePathQuery(i.url!)
                    : safeText(title),
                child: Text(safeText(title),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: i.isHttp
                        ? ScoutType.mono(color: _t.ink, size: 12)
                        : ScoutType.small(color: _t.ink)),
              ),
              if (i.isHttp && error != null)
                Text(safeText(error, maxLen: 200),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: ScoutType.small(color: color)),
              Wrap(
                spacing: ScoutSpace.s8,
                runSpacing: 2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    [
                      if (i.startTime case final s?) _clock(s),
                      if (!i.isHttp) i.type,
                      if (i.statusCode != null) 'HTTP ${i.statusCode}',
                      if (duration != null) _duration(duration),
                    ].join(' · '),
                    style: ScoutType.small(color: color).copyWith(fontSize: 12),
                  ),
                  if (i.isError) _badge('Error', AppTheme.error),
                  if (i.isSlow) _badge('Slow', AppTheme.warning),
                  if (i.isExpected)
                    _badge(
                        i.expectedLabel == null
                            ? 'Expected'
                            : 'Expected · ${i.expectedLabel}',
                        _t.slate),
                  if (i.sameProblemAs != null)
                    _badge('Same problem as related request', _t.slate),
                  if (i.finishedOnScreen case final screen?)
                    Tooltip(
                      message: end == null ? '' : 'Completed at ${_clock(end)}',
                      child: _badge(
                          'Finished after leaving → $screen', _t.blueInk),
                    ),
                ],
              ),
            ]),
          ),
        ]),
      ),
    );
  }

  List<Widget> _outcomeChips(ScreenVisit v) {
    final chips = sessionVisitOutcomeChips(v);
    if (chips.isEmpty) return const [];
    final shown = chips.take(2);
    final extra = chips.skip(2).toList();
    return [
      for (final c in shown) _outcomeChip(c),
      if (extra.isNotEmpty)
        Tooltip(
          message: [for (final c in extra) safeText(c.label)].join('\n'),
          child: _chip('+${extra.length}'),
        ),
    ];
  }

  Widget _outcomeChip(SessionVisitOutcomeChip c) {
    final label = safeText(c.label);
    final chip = c.failed ? _badge(label, AppTheme.error) : _chip(label);
    final tip = c.tooltip;
    return tip == null ? chip : Tooltip(message: tip, child: chip);
  }

  Widget _chip(String label) => IntrinsicWidth(child: ScoutChip(label: label));

  Widget _badge(String label, Color color) => Container(
        padding:
            const EdgeInsets.symmetric(horizontal: ScoutSpace.s8, vertical: 1),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(ScoutRadii.pill),
        ),
        child: Text(label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: ScoutType.small(color: color)
                .copyWith(fontSize: 12, fontWeight: FontWeight.w600)),
      );
}

Color _statusColor(SessionTimelineStatus s) => switch (s) {
      SessionTimelineStatus.error => AppTheme.error,
      SessionTimelineStatus.slow => AppTheme.warning,
      SessionTimelineStatus.ok => AppTheme.success,
    };

String _clock(DateTime t) => DateFormat.Hms().format(t.toLocal());

String _duration(int ms) {
  if (ms < 1000) return '${ms}ms';
  if (ms < 60000) return '${(ms / 1000).toStringAsFixed(1)}s';
  final s = ms ~/ 1000;
  return '${s ~/ 60}m ${s % 60}s';
}
