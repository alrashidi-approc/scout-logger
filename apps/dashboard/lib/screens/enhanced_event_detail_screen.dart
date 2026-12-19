import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../services/api_client.dart';
import '../services/dashboard_log_service.dart';
import '../services/screen_cache.dart';
import '../theme/app_theme.dart';
import '../utils/enhanced_event_brief.dart';
import '../utils/event_view.dart';
import '../utils/nav.dart';
import '../utils/responsive.dart';
import '../utils/screen_load.dart';
import '../widgets/event_detail_widgets.dart';
import '../widgets/page_header.dart';

/// Plain-language diagnostic view: verdict → what failed → evidence → timeline → next.
class EnhancedEventDetailScreen extends StatefulWidget {
  const EnhancedEventDetailScreen({
    super.key,
    required this.projectId,
    required this.eventId,
    this.initialEvent,
  });

  final String projectId;
  final String eventId;
  final Map<String, dynamic>? initialEvent;

  @override
  State<EnhancedEventDetailScreen> createState() =>
      _EnhancedEventDetailScreenState();
}

class _EnhancedEventDetailScreenState extends State<EnhancedEventDetailScreen> {
  final _api = ScoutApi();
  Map<String, dynamic>? _event;
  bool _loading = true;
  bool _refreshing = false;
  bool _hasData = false;
  Object? _error;

  String get _cacheKey => screenCacheKey(
        'event-detail',
        projectId: widget.projectId,
        extra: {'eventId': widget.eventId},
      );

  @override
  void initState() {
    super.initState();
    if (widget.initialEvent != null) {
      _event = widget.initialEvent;
      _loading = false;
      _hasData = true;
    } else if (!_restore()) {
      _load();
    }
  }

  bool _restore() {
    final cached = ScreenCache.instance.read<Map<String, dynamic>>(_cacheKey);
    if (cached == null) return false;
    _event = cached;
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
      final event = await _api.fetchEvent(widget.projectId, widget.eventId);
      ScreenCache.instance.write(_cacheKey, event);
      if (mounted) {
        setState(() {
          _event = event;
          _hasData = true;
          _loading = false;
          _refreshing = false;
        });
      }
    } catch (e) {
      DashboardLogService.record(
          projectId: widget.projectId, message: formatLoadError(e));
      if (mounted) {
        setState(() {
          _error = e;
          _loading = false;
          _refreshing = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AsyncScreenBody(
      loading: _loading && _event == null,
      refreshing: _refreshing,
      error: _error,
      onRetry: _load,
      placeholderLayout: PlaceholderLayout.detail,
      builder: _buildContent,
    );
  }

  Widget _buildContent(BuildContext context) {
    final v = EventView(_event!);
    final brief = EnhancedEventBrief.fromEvent(v);
    final pad = pagePad(context);
    final backPath = '/p/${widget.projectId}/events/${widget.eventId}';

    return Material(
      color: AppTheme.bg,
      child: ListView(
        padding: pageInsets(context, top: 16).copyWith(bottom: pad + 24),
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (!isCompact(context))
                TextButton.icon(
                  onPressed: () => popOrGo(context, backPath),
                  icon: const Icon(Icons.arrow_back, size: 18),
                  label: const Text('Event details'),
                ),
              IconButton(
                onPressed: _load,
                icon: const Icon(Icons.refresh),
                tooltip: 'Refresh',
              ),
            ],
          ),
          const SizedBox(height: 8),
          PageHeader(
            title: 'Enhanced details',
            subtitle: 'What matters for this event — direct and scannable',
            actions: [
              OutlinedButton.icon(
                onPressed: () => context.go(backPath),
                icon: const Icon(Icons.list_alt_outlined, size: 16),
                label: const Text('Full inspector'),
              ),
            ],
          ),
          const SizedBox(height: 16),
          _VerdictBanner(brief: brief),
          if (brief.caveat != null) ...[
            const SizedBox(height: 12),
            _CaveatNote(text: brief.caveat!),
          ],
          if (brief.meta.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final m in brief.meta) _metaChip(m),
              ],
            ),
          ],
          if (brief.whatFailed.isNotEmpty) ...[
            const SizedBox(height: 16),
            InfoSection(
              title: 'What failed',
              icon: Icons.bolt_outlined,
              subtitle: 'Where the hang or error was observed',
              child: _FactList(facts: brief.whatFailed),
            ),
          ],
          if (brief.evidence.isNotEmpty) ...[
            const SizedBox(height: 12),
            InfoSection(
              title: 'Evidence that matters',
              icon: Icons.fact_check_outlined,
              subtitle: 'Signals that help narrow the cause',
              child: _FactList(facts: brief.evidence),
            ),
          ],
          if (brief.timeline.isNotEmpty) ...[
            const SizedBox(height: 12),
            InfoSection(
              title: 'Session story',
              icon: Icons.timeline,
              subtitle: '${brief.timeline.length} key steps',
              child: _TimelineList(beats: brief.timeline),
            ),
          ],
          if (brief.nextChecks.isNotEmpty) ...[
            const SizedBox(height: 12),
            InfoSection(
              title: 'What to check next',
              icon: Icons.checklist_outlined,
              subtitle: 'Concrete next steps',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < brief.nextChecks.length; i++)
                    Padding(
                      padding: EdgeInsets.only(
                          bottom: i == brief.nextChecks.length - 1 ? 0 : 10),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            width: 22,
                            height: 22,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: AppTheme.primarySoft,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              '${i + 1}',
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w800,
                                color: AppTheme.primary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: SelectableText(
                              brief.nextChecks[i],
                              style: const TextStyle(fontSize: 14, height: 1.45),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  static Widget _metaChip(String label) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: AppTheme.panel,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: AppTheme.border),
        ),
        child: Text(
          label,
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: AppTheme.muted,
          ),
        ),
      );
}

class _VerdictBanner extends StatelessWidget {
  const _VerdictBanner({required this.brief});

  final EnhancedEventBrief brief;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppTheme.error.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppTheme.error.withValues(alpha: 0.28)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.priority_high_rounded,
                color: AppTheme.error, size: 22),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Verdict',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: AppTheme.error,
                      letterSpacing: 0.3,
                    ),
                  ),
                  const SizedBox(height: 6),
                  SelectableText(
                    brief.verdict,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CaveatNote extends StatelessWidget {
  const _CaveatNote({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.warning.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppTheme.warning.withValues(alpha: 0.25)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.info_outline, size: 18, color: AppTheme.warning),
          const SizedBox(width: 10),
          Expanded(
            child: SelectableText(
              text,
              style: const TextStyle(fontSize: 13, height: 1.45),
            ),
          ),
        ],
      ),
    );
  }
}

class _FactList extends StatelessWidget {
  const _FactList({required this.facts});

  final List<EnhancedFact> facts;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        for (var i = 0; i < facts.length; i++) ...[
          if (i > 0) const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 140,
                  child: Text(
                    facts[i].label,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.muted,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: SelectableText(
                    facts[i].value,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      height: 1.35,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _TimelineList extends StatelessWidget {
  const _TimelineList({required this.beats});

  final List<EnhancedTimelineBeat> beats;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        for (var i = 0; i < beats.length; i++)
          _TimelineRow(
            beat: beats[i],
            isLast: i == beats.length - 1,
          ),
      ],
    );
  }
}

class _TimelineRow extends StatelessWidget {
  const _TimelineRow({required this.beat, required this.isLast});

  final EnhancedTimelineBeat beat;
  final bool isLast;

  @override
  Widget build(BuildContext context) {
    final color = switch (beat.kind) {
      EnhancedBeatKind.error => AppTheme.error,
      EnhancedBeatKind.network => AppTheme.info,
      EnhancedBeatKind.nav => AppTheme.primary,
      EnhancedBeatKind.info => AppTheme.muted,
    };
    final time = _fmtTime(beat.at);

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 18,
            child: Column(
              children: [
                Container(
                  width: 10,
                  height: 10,
                  margin: const EdgeInsets.only(top: 4),
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                  ),
                ),
                if (!isLast)
                  Expanded(
                    child: Container(
                      width: 2,
                      margin: const EdgeInsets.symmetric(vertical: 2),
                      color: AppTheme.border,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: isLast ? 0 : 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (time != null)
                    Text(
                      time,
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.muted,
                      ),
                    ),
                  SelectableText(
                    beat.label,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.4,
                      fontWeight: beat.kind == EnhancedBeatKind.error
                          ? FontWeight.w700
                          : FontWeight.w500,
                      color: beat.kind == EnhancedBeatKind.error
                          ? AppTheme.error
                          : AppTheme.text,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  static String? _fmtTime(String? iso) {
    if (iso == null || iso.isEmpty) return null;
    final dt = DateTime.tryParse(iso);
    if (dt == null) return iso;
    return DateFormat('HH:mm:ss').format(dt.toLocal());
  }
}
