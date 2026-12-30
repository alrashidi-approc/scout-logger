import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:scout_models/scout_models.dart';

import '../services/auth_service.dart';
import '../services/project_access_service.dart';
import '../theme/app_theme.dart';
import '../utils/clipboard.dart';
import '../utils/display_safe.dart';
import '../utils/event_view.dart';
import '../utils/id_mask.dart';
import '../utils/session_screen_groups.dart';
import 'level_badge.dart';

class EventErrorHeader extends StatelessWidget {
  const EventErrorHeader({super.key, required this.view, this.timeLabel});

  final EventView view;
  final String? timeLabel;

  @override
  Widget build(BuildContext context) {
    final accent = _accent(view.type);
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            accent.withValues(alpha: 0.08),
            accent.withValues(alpha: 0.02)
          ],
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: accent.withValues(alpha: 0.2)),
      ),
      child: IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Container(
              width: 5,
              decoration: BoxDecoration(
                  color: accent,
                  borderRadius: const BorderRadius.horizontal(
                      left: Radius.circular(16)))),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          LevelBadge(type: view.type, level: view.level),
                          if (view.category.isNotEmpty)
                            _chip(view.category.toUpperCase(), accent),
                          if (view.environment != '—')
                            _chip(view.environment.toUpperCase(),
                                AppTheme.success),
                          if (view.platform != '—')
                            _chip(view.platform, AppTheme.muted),
                          if (view.release != '—')
                            _chip(view.release, AppTheme.muted),
                          if (view.deviceName != '—')
                            _chip(view.deviceName, AppTheme.muted),
                          if (view.route != '—')
                            _chip(view.route, AppTheme.muted),
                        ]),
                    const SizedBox(height: 14),
                    SelectableText(view.message,
                        style: TextStyle(
                            fontSize: MediaQuery.sizeOf(context).width < 600
                                ? 16
                                : 18,
                            fontWeight: FontWeight.w800,
                            height: 1.35)),
                    if (timeLabel != null) ...[
                      const SizedBox(height: 10),
                      SelectableText(timeLabel!,
                          style: const TextStyle(
                              color: AppTheme.muted, fontSize: 13)),
                    ],
                  ]),
            ),
          ),
        ]),
      ),
    );
  }

  static Color _accent(String type) => switch (type) {
        'crash' => AppTheme.error,
        'network' => AppTheme.warning,
        _ => AppTheme.primary,
      };

  static Widget _chip(String label, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: color.withValues(alpha: 0.25)),
        ),
        child: Text(label,
            style: TextStyle(
                fontSize: 10, fontWeight: FontWeight.w700, color: color)),
      );
}

class EventQuickFacts extends StatelessWidget {
  const EventQuickFacts(
      {super.key,
      required this.view,
      this.onSessionTap,
      this.onUserTap,
      this.onCountryTap});

  final EventView view;
  final VoidCallback? onSessionTap;
  final VoidCallback? onUserTap;
  final VoidCallback? onCountryTap;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 12,
      runSpacing: 12,
      children: [
        if (view.userId != '—')
          _fact(Icons.person_outline, 'User', view.userIdMasked, onUserTap),
        if (view.sessionId != '—')
          _fact(
              Icons.play_circle_outline,
              'Session',
              view.sessionId.length > 12
                  ? '${view.sessionId.substring(0, 12)}…'
                  : view.sessionId,
              onSessionTap),
        if (view.country != '—')
          _fact(Icons.public, 'Location', view.locationLabel, onCountryTap),
        if (view.statusCode.isNotEmpty)
          _fact(Icons.http, 'Status', view.statusCode, null),
        if (view.network.isNotEmpty && view.network['durationMs'] != null)
          _fact(Icons.timer_outlined, 'Duration',
              '${view.network['durationMs']} ms', null),
      ],
    );
  }

  Widget _fact(IconData icon, String label, String value, VoidCallback? onTap) {
    final card = Container(
      constraints: const BoxConstraints(minWidth: 140, maxWidth: 200),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.panelElevated,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(icon, size: 16, color: AppTheme.primary),
          const SizedBox(width: 6),
          Text(label,
              style: const TextStyle(
                  fontSize: 11,
                  color: AppTheme.muted,
                  fontWeight: FontWeight.w600)),
        ]),
        const SizedBox(height: 8),
        Text(value,
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
            maxLines: 2,
            overflow: TextOverflow.ellipsis),
      ]),
    );
    if (onTap == null) return card;
    return Material(
      color: Colors.transparent,
      child: InkWell(
          onTap: onTap, borderRadius: BorderRadius.circular(12), child: card),
    );
  }
}

class EventFlowDiagram extends StatelessWidget {
  const EventFlowDiagram({super.key, required this.view});

  final EventView view;

  @override
  Widget build(BuildContext context) {
    final nodes = [
      _Node(Icons.phone_android_outlined, 'Device', _deviceLabel(view)),
      _Node(Icons.verified_outlined, 'Release', view.release),
      _Node(Icons.route_outlined, 'Screen', view.route),
      _Node(
          Icons.lan_outlined,
          'Network',
          view.url.isEmpty
              ? '—'
              : '${view.method.isEmpty ? '' : '${view.method} '}${view.url}'),
      _Node(Icons.public, 'Location', view.locationLabel),
    ].where((n) => n.value != '—' && !n.value.endsWith('· —')).toList();

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppTheme.primary.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.border),
      ),
      child: LayoutBuilder(builder: (context, c) {
        if (c.maxWidth < 700) {
          return Column(
            children: [
              for (var i = 0; i < nodes.length; i++) ...[
                if (i > 0)
                  const Icon(Icons.arrow_downward,
                      size: 14, color: AppTheme.muted),
                _nodeBox(nodes[i]),
              ],
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var i = 0; i < nodes.length; i++) ...[
              if (i > 0)
                const Padding(
                    padding: EdgeInsets.only(top: 20, left: 4, right: 4),
                    child: Icon(Icons.arrow_forward,
                        size: 14, color: AppTheme.muted)),
              Expanded(child: _nodeBox(nodes[i])),
            ],
          ],
        );
      }),
    );
  }

  static String _deviceLabel(EventView view) {
    final model = str(view.device['deviceModel']);
    if (model != null && model.isNotEmpty && model != 'unknown') {
      return '$model · ${view.platform}';
    }
    final name = str(view.device['deviceName']);
    if (name != null && name != 'unknown') return '$name · ${view.platform}';
    return '${view.platform} · ${view.appVersionLabel}';
  }

  Widget _nodeBox(_Node n) => Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
            color: AppTheme.panelElevated,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: AppTheme.border)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(n.icon, size: 14, color: AppTheme.primary),
            const SizedBox(width: 6),
            Text(n.title,
                style: const TextStyle(
                    fontSize: 10,
                    color: AppTheme.muted,
                    fontWeight: FontWeight.w700)),
          ]),
          const SizedBox(height: 6),
          Text(n.value,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.text)),
        ]),
      );
}

class _Node {
  _Node(this.icon, this.title, this.value);
  final IconData icon;
  final String title;
  final String value;
}

class InfoSection extends StatelessWidget {
  const InfoSection({
    super.key,
    required this.title,
    required this.icon,
    required this.child,
    this.subtitle,
    this.initiallyExpanded = true,
  });

  final String title;
  final String? subtitle;
  final IconData icon;
  final Widget child;
  final bool initiallyExpanded;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      clipBehavior: Clip.antiAlias,
      color: AppTheme.panel,
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          initiallyExpanded: initiallyExpanded,
          tilePadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          backgroundColor: AppTheme.panel,
          collapsedBackgroundColor: AppTheme.panel,
          iconColor: AppTheme.muted,
          collapsedIconColor: AppTheme.muted,
          shape: const Border(),
          collapsedShape: const Border(),
          leading: Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: AppTheme.primary.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icon, size: 18, color: AppTheme.primary),
          ),
          title: Text(title,
              style:
                  const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
          subtitle: subtitle != null
              ? Text(subtitle!,
                  style: const TextStyle(color: AppTheme.muted, fontSize: 12))
              : null,
          children: [child],
        ),
      ),
    );
  }
}

/// Top-level accordion group (replaces tab panels).
class EventDetailGroup extends StatefulWidget {
  const EventDetailGroup({
    super.key,
    required this.title,
    required this.icon,
    required this.children,
    this.subtitle,
    this.initiallyExpanded = false,
  });

  final String title;
  final String? subtitle;
  final IconData icon;
  final List<Widget> children;
  final bool initiallyExpanded;

  @override
  State<EventDetailGroup> createState() => _EventDetailGroupState();
}

class _EventDetailGroupState extends State<EventDetailGroup> {
  late bool _open = widget.initiallyExpanded;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      clipBehavior: Clip.antiAlias,
      color: AppTheme.panelElevated,
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              onTap: () => setState(() => _open = !_open),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: AppTheme.primary.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child:
                          Icon(widget.icon, size: 20, color: AppTheme.primary),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(widget.title,
                              style: const TextStyle(
                                  fontWeight: FontWeight.w800, fontSize: 16)),
                          if (widget.subtitle != null) ...[
                            const SizedBox(height: 2),
                            Text(widget.subtitle!,
                                style: const TextStyle(
                                    color: AppTheme.muted, fontSize: 12)),
                          ],
                        ],
                      ),
                    ),
                    Icon(
                      _open ? Icons.expand_less : Icons.expand_more,
                      color: AppTheme.muted,
                    ),
                  ],
                ),
              ),
            ),
            AnimatedCrossFade(
              firstChild: const SizedBox.shrink(),
              secondChild: Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: widget.children,
                ),
              ),
              crossFadeState:
                  _open ? CrossFadeState.showSecond : CrossFadeState.showFirst,
              duration: const Duration(milliseconds: 200),
              sizeCurve: Curves.easeOut,
            ),
          ],
        ),
      ),
    );
  }
}

class FieldGrid extends StatelessWidget {
  const FieldGrid({super.key, required this.fields});

  final List<DetailField> fields;

  @override
  Widget build(BuildContext context) {
    final visible =
        fields.where((f) => f.value.isNotEmpty && f.value != '—').toList();
    if (visible.isEmpty)
      return const Text('No data', style: TextStyle(color: AppTheme.muted));
    return Column(
      children: visible
          .map((f) => Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: f.block ? _blockField(f) : _rowField(f),
              ))
          .toList(),
    );
  }

  Widget _rowField(DetailField f) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
              width: 130,
              child: Text(f.label,
                  style: const TextStyle(color: AppTheme.muted, fontSize: 12))),
          Expanded(child: _valueText(f)),
        ],
      );

  Widget _blockField(DetailField f) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(f.label,
              style: const TextStyle(
                  color: AppTheme.muted,
                  fontSize: 12,
                  fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppTheme.codeBg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppTheme.border),
            ),
            child: _valueText(f),
          ),
        ],
      );

  Widget _valueText(DetailField f) => SelectableText(
        f.value,
        style: TextStyle(
          fontSize: 13,
          fontFamily: f.mono ? 'monospace' : null,
          color: f.highlight ? AppTheme.primary : AppTheme.text,
          fontWeight: f.highlight ? FontWeight.w600 : FontWeight.normal,
          height: f.mono ? 1.45 : null,
        ),
      );
}

class SummaryList extends StatelessWidget {
  const SummaryList({super.key, required this.lines});
  final List<String> lines;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: lines
          .map((line) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(Icons.check_circle_outline,
                          size: 16, color: AppTheme.success),
                      const SizedBox(width: 8),
                      Expanded(
                          child: SelectableText(line,
                              style:
                                  const TextStyle(fontSize: 13, height: 1.45))),
                    ]),
              ))
          .toList(),
    );
  }
}

class DiagnosisPanel extends StatelessWidget {
  const DiagnosisPanel({super.key, required this.view});

  final EventView view;

  @override
  Widget build(BuildContext context) {
    if (!view.hasDiagnosis) return const SizedBox.shrink();

    final confidence = view.diagnosisConfidence?.toLowerCase();
    final accent = switch (confidence) {
      'high' => AppTheme.error,
      'medium' => AppTheme.warning,
      _ => AppTheme.info,
    };
    final chips = <String>[
      if (view.diagnosisOperation != null) view.diagnosisOperation!,
      if (view.diagnosisStage != null) view.diagnosisStage!,
      if (confidence != null) confidence,
    ];

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: accent.withValues(alpha: 0.25)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.troubleshoot_outlined, color: accent, size: 22),
          const SizedBox(width: 12),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (chips.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: chips
                        .map((c) => Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: accent.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(c,
                                  style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w800,
                                      color: accent)),
                            ))
                        .toList(),
                  ),
                ),
              SelectableText(
                view.diagnosisSummary,
                style: const TextStyle(
                    fontSize: 15, fontWeight: FontWeight.w800, height: 1.35),
              ),
              if (view.diagnosisLikelyCause != null &&
                  view.diagnosisLikelyCause != view.diagnosisSummary) ...[
                const SizedBox(height: 8),
                SelectableText(
                  view.diagnosisLikelyCause!,
                  style: TextStyle(fontSize: 13, color: accent, height: 1.45),
                ),
              ],
            ]),
          ),
        ]),
        if (view.diagnosisEvidence.isNotEmpty) ...[
          const SizedBox(height: 12),
          const Text('Evidence',
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.muted)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: view.diagnosisEvidence
                .map((e) => Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: AppTheme.surface,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: AppTheme.border),
                      ),
                      child: RichText(
                        text: TextSpan(
                          style: const TextStyle(
                              fontSize: 12, color: AppTheme.text, height: 1.35),
                          children: [
                            TextSpan(
                                text: '${e['label']}: ',
                                style: const TextStyle(
                                    fontWeight: FontWeight.w700)),
                            TextSpan(text: '${e['value']}'),
                          ],
                        ),
                      ),
                    ))
                .toList(),
          ),
        ],
        if (view.diagnosisNextSteps.isNotEmpty) ...[
          const SizedBox(height: 12),
          const Text('Suggested next steps',
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.muted)),
          const SizedBox(height: 8),
          ...view.diagnosisNextSteps.map((step) => Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.arrow_right_alt, size: 18, color: accent),
                      const SizedBox(width: 4),
                      Expanded(
                          child: SelectableText(step,
                              style:
                                  const TextStyle(fontSize: 13, height: 1.45))),
                    ]),
              )),
        ],
      ]),
    );
  }
}

class StackTracePanel extends StatelessWidget {
  const StackTracePanel({super.key, required this.stack});

  final String stack;

  @override
  Widget build(BuildContext context) {
    if (stack.trim().isEmpty) return const SizedBox.shrink();
    final lines = stack.split('\n').where((l) => l.trim().isNotEmpty).toList();
    return Container(
      decoration: BoxDecoration(
        color: AppTheme.codeBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppTheme.border),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
              color: AppTheme.codeHeader,
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(9))),
          child: Row(children: [
            Icon(Icons.terminal, size: 16, color: AppTheme.muted),
            const SizedBox(width: 8),
            Text('${lines.length} frame${lines.length == 1 ? '' : 's'}',
                style: TextStyle(
                    color: AppTheme.muted,
                    fontSize: 12,
                    fontWeight: FontWeight.w600)),
            const Spacer(),
            TextButton.icon(
              onPressed: () => copyWithFeedback(context, stack,
                  message: 'Stack trace copied'),
              icon: Icon(Icons.copy, size: 14, color: AppTheme.muted),
              label: Text('Copy',
                  style: TextStyle(color: AppTheme.muted, fontSize: 12)),
            ),
          ]),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.all(14),
          child: SelectableText(
            lines
                .asMap()
                .entries
                .map((e) => '#${e.key}  ${e.value}')
                .join('\n'),
            style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 12,
                color: AppTheme.text,
                height: 1.55),
          ),
        ),
      ]),
    );
  }
}

class JsonPanel extends StatelessWidget {
  const JsonPanel({super.key, required this.data});

  final dynamic data;

  @override
  Widget build(BuildContext context) {
    final text = prettyJson(data);
    if (text.isEmpty)
      return const Text('—', style: TextStyle(color: AppTheme.muted));
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppTheme.panelElevated,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppTheme.border),
      ),
      child: SelectableText(text,
          style: const TextStyle(
              fontFamily: 'monospace',
              fontSize: 12,
              color: AppTheme.text,
              height: 1.5)),
    );
  }
}

class SimpleTimelineEntry {
  const SimpleTimelineEntry({
    required this.title,
    this.subtitle,
    this.meta,
    this.highlight = false,
    this.onTap,
  });

  final String title;
  final String? subtitle;
  final String? meta;
  final bool highlight;
  final VoidCallback? onTap;
}

class SimpleTimeline extends StatelessWidget {
  const SimpleTimeline(
      {super.key, required this.entries, this.empty = 'Nothing recorded'});

  final List<SimpleTimelineEntry> entries;
  final String empty;

  @override
  Widget build(BuildContext context) {
    if (entries.isEmpty) {
      return Text(empty,
          style: const TextStyle(color: AppTheme.muted, fontSize: 13));
    }
    return Column(
      children: [
        for (var i = 0; i < entries.length; i++)
          _TimelineRow(entry: entries[i], isLast: i == entries.length - 1),
      ],
    );
  }
}

class _TimelineRow extends StatelessWidget {
  const _TimelineRow({required this.entry, required this.isLast});

  final SimpleTimelineEntry entry;
  final bool isLast;

  @override
  Widget build(BuildContext context) {
    final dot = entry.highlight ? AppTheme.primary : AppTheme.muted;
    return InkWell(
      onTap: entry.onTap,
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 18,
                child: Column(
                  children: [
                    Container(
                      width: entry.highlight ? 10 : 7,
                      height: entry.highlight ? 10 : 7,
                      margin: const EdgeInsets.only(top: 5),
                      decoration:
                          BoxDecoration(shape: BoxShape.circle, color: dot),
                    ),
                    if (!isLast)
                      Expanded(
                          child: Container(width: 1.5, color: AppTheme.border)),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Padding(
                  padding: EdgeInsets.only(bottom: isLast ? 0 : 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: entry.highlight
                              ? FontWeight.w800
                              : FontWeight.w600,
                          height: 1.3,
                        ),
                      ),
                      if (entry.subtitle != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          entry.subtitle!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 11,
                              color: AppTheme.muted,
                              fontFamily: 'monospace'),
                        ),
                      ],
                      if (entry.meta != null) ...[
                        const SizedBox(height: 3),
                        Text(entry.meta!,
                            style: const TextStyle(
                                fontSize: 11, color: AppTheme.muted)),
                      ],
                    ],
                  ),
                ),
              ),
              if (entry.onTap != null)
                const Padding(
                  padding: EdgeInsets.only(top: 4),
                  child: Icon(Icons.chevron_right,
                      size: 16, color: AppTheme.muted),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

String _timelineTime(String? iso) {
  if (iso == null) return '—';
  try {
    return DateFormat('HH:mm:ss').format(DateTime.parse(iso).toLocal());
  } catch (_) {
    return iso;
  }
}

SimpleTimelineEntry eventTimelineEntry(Map<String, dynamic> e,
    {bool highlight = false, VoidCallback? onTap}) {
  final url = str(e['networkUrl']);
  final route = str(e['route']);
  final status = str(e['statusCode']);
  final type = str(e['type']) ?? 'event';
  final level = str(e['level']);
  final fault = type == 'network' && status != null && status.isNotEmpty
      ? classifyNetworkFault({'statusCode': int.tryParse(status)})
      : null;
  return SimpleTimelineEntry(
    title: e['previousSessionEnd'] == true
        ? 'Previous session recovered end'
        : safeText(str(e['message']) ?? type),
    subtitle: url != null
        ? safeText(url)
        : (route != null && route != '—' ? safeText(route) : null),
    meta: [
      _timelineTime(str(e['occurredAt'])),
      if (fault != null && fault.faultClass != NetworkFaultClass.success)
        fault.label
      else
        level ?? type,
      if (status != null) 'HTTP $status',
    ].join(' · '),
    highlight: highlight,
    onTap: onTap,
  );
}

class BreadcrumbTrail extends StatelessWidget {
  const BreadcrumbTrail({super.key, required this.items});

  final List<Map<String, dynamic>> items;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) {
      return const Text('No screen trail recorded',
          style: TextStyle(color: AppTheme.muted, fontSize: 13));
    }
    final missingNav = items.any((s) => s['hasNavigationType'] != true);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (missingNav)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(
              'Navigation type missing on some steps — update screenTrail in the SDK.',
              style: TextStyle(
                  color: AppTheme.warning.withValues(alpha: 0.95),
                  fontSize: 11,
                  height: 1.35),
            ),
          ),
        SimpleTimeline(
          entries: items.map((step) {
            final route = str(step['route']);
            final rawLabel = str(step['label']) ??
                str(step['name']) ??
                str(step['screenName']) ??
                str(step['route']) ??
                str(step['message']) ??
                'Screen';
            final label = safeText(rawLabel);
            final time =
                str(step['timestamp']) ?? str(step['at']) ?? str(step['time']);
            final nav = parseNavTransition(step);
            final meta = [
              if (time != null) _timelineTime(time),
              if (nav.isKnown) nav.label.toLowerCase(),
              if (step['durationMs'] is num) '${step['durationMs']}ms',
            ].join(' · ');
            return SimpleTimelineEntry(
              title: label,
              subtitle:
                  route != null && route != rawLabel ? safeText(route) : null,
              meta: meta.isEmpty ? null : meta,
              highlight: identical(step, items.last),
            );
          }).toList(),
        ),
      ],
    );
  }
}

class SessionTimeline extends StatelessWidget {
  const SessionTimeline({
    super.key,
    required this.events,
    this.screens = const [],
    this.activity = const [],
    this.onEventTap,
  });

  final List<Map<String, dynamic>> events;
  final List<Map<String, dynamic>> screens;
  final List<Map<String, dynamic>> activity;
  final void Function(Map<String, dynamic> event)? onEventTap;

  @override
  Widget build(BuildContext context) => SessionScreenTimeline(
        events: events,
        screens: screens,
        activity: activity,
        onEventTap: onEventTap,
      );
}

class SessionScreenTimeline extends StatefulWidget {
  const SessionScreenTimeline({
    super.key,
    required this.events,
    this.screens = const [],
    this.activity = const [],
    this.onEventTap,
  });

  final List<Map<String, dynamic>> events;
  final List<Map<String, dynamic>> screens;
  final List<Map<String, dynamic>> activity;
  final void Function(Map<String, dynamic> event)? onEventTap;

  @override
  State<SessionScreenTimeline> createState() => _SessionScreenTimelineState();
}

class _SessionScreenTimelineState extends State<SessionScreenTimeline> {
  late Set<String> _expanded;

  @override
  void initState() {
    super.initState();
    _expanded = _initialExpanded();
  }

  @override
  void didUpdateWidget(covariant SessionScreenTimeline oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.events != widget.events ||
        oldWidget.screens != widget.screens ||
        oldWidget.activity != widget.activity) {
      _expanded = _initialExpanded();
    }
  }

  List<SessionScreenGroup> get _groups => groupSessionByScreens(
        screens: widget.screens,
        activity: widget.activity,
        events: widget.events,
      );

  Set<String> _initialExpanded() {
    final groups = _groups;
    for (final g in groups) {
      if (g.items.any((e) => e['isCurrent'] == true)) return {g.route};
    }
    // Expand the last screen that has activity (usually where the error happened).
    for (var i = groups.length - 1; i >= 0; i--) {
      if (groups[i].items.isNotEmpty) return {groups[i].route};
    }
    return groups.isNotEmpty ? {groups.last.route} : {};
  }

  @override
  Widget build(BuildContext context) {
    final groups = _groups;
    if (groups.isEmpty) {
      return const Text('No session events',
          style: TextStyle(color: AppTheme.muted, fontSize: 13));
    }

    return Column(
      children: [
        for (final g in groups)
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              side: const BorderSide(color: AppTheme.border),
            ),
            child: Theme(
              data:
                  Theme.of(context).copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                key: PageStorageKey('screen-${g.route}'),
                initiallyExpanded: _expanded.contains(g.route),
                onExpansionChanged: (open) => setState(() {
                  if (open) {
                    _expanded.add(g.route);
                  } else {
                    _expanded.remove(g.route);
                  }
                }),
                tilePadding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 0),
                childrenPadding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                leading: const Icon(Icons.smartphone_outlined,
                    size: 18, color: AppTheme.primary),
                title: Text(
                  g.label,
                  style: const TextStyle(
                      fontWeight: FontWeight.w700, fontSize: 13),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  g.items.isEmpty
                      ? 'No activity on this screen'
                      : '${g.items.length} step${g.items.length == 1 ? '' : 's'}',
                  style: const TextStyle(fontSize: 11, color: AppTheme.muted),
                ),
                children: [
                  if (g.items.isEmpty)
                    const Padding(
                      padding: EdgeInsets.fromLTRB(8, 4, 8, 8),
                      child: Text(
                        'Visited — nothing else recorded here',
                        style: TextStyle(fontSize: 12, color: AppTheme.muted),
                      ),
                    )
                  else
                    SimpleTimeline(
                      entries: [
                        for (final e in g.items)
                          _timelineItemEntry(
                            e,
                            onEventTap: widget.onEventTap,
                          ),
                      ],
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

SimpleTimelineEntry _timelineItemEntry(
  Map<String, dynamic> e, {
  void Function(Map<String, dynamic> event)? onEventTap,
}) {
  final hasId = str(e['id']) != null;
  final isCurrent = e['isCurrent'] == true;
  if (hasId) {
    return eventTimelineEntry(
      e,
      highlight: isCurrent,
      onTap: isCurrent || onEventTap == null ? null : () => onEventTap(e),
    );
  }
  return activityTimelineEntry(e, highlight: isCurrent);
}

SimpleTimelineEntry activityTimelineEntry(Map<String, dynamic> step,
    {bool highlight = false}) {
  final type = str(step['type']);
  final method = str(step['method']);
  final status = str(step['statusCode']);
  final url = str(step['url']) ?? str(step['path']);
  final title = safeText(str(step['message']) ??
      str(step['label']) ??
      str(step['name']) ??
      (method != null && url != null ? '$method $url' : null) ??
      type ??
      'step');
  final time =
      str(step['timestamp']) ?? str(step['at']) ?? str(step['occurredAt']);
  final meta = [
    if (time != null) _timelineTime(time),
    if (type != null && type != 'network') type,
    if (status != null) 'HTTP $status',
    if (step['durationMs'] is num) '${step['durationMs']}ms',
  ].join(' · ');
  return SimpleTimelineEntry(
    title: title,
    subtitle: url != null && !(title.contains(url)) ? safeText(url) : null,
    meta: meta.isEmpty ? null : meta,
    highlight: highlight,
  );
}

class RelatedEventTile extends StatelessWidget {
  const RelatedEventTile(
      {super.key, required this.event, this.onTap, this.highlight = false});

  final Map<String, dynamic> event;
  final VoidCallback? onTap;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    return SimpleTimeline(entries: [
      eventTimelineEntry(event, highlight: highlight, onTap: onTap)
    ]);
  }
}

class NetworkReadablePanel extends StatefulWidget {
  const NetworkReadablePanel({super.key, required this.view, this.projectId});

  final EventView view;
  final String? projectId;

  @override
  State<NetworkReadablePanel> createState() => _NetworkReadablePanelState();
}

class _NetworkReadablePanelState extends State<NetworkReadablePanel> {
  bool _showRaw = false;

  bool get _canShowRaw {
    final pid = widget.projectId;
    if (pid == null || pid.isEmpty) return false;
    final auth = AuthService.instance;
    if (auth.isAdmin || auth.isPlatformOwner) return true;
    final role = ProjectAccessService.instance.role(pid);
    return role == 'owner' || role == 'admin';
  }

  @override
  Widget build(BuildContext context) {
    final view = widget.view;
    final readable = _showRaw ? view.networkReadableRaw : view.networkReadable;
    if (readable.isEmpty && view.network.isEmpty)
      return const SizedBox.shrink();

    final fault = view.networkFault;
    final faultClass =
        fault?.faultClass.name ?? str(readable['faultClass']) ?? 'unknown';
    final outcome = str(readable['outcome']) ?? 'failed';
    final accent = switch (faultClass) {
      'critical' => AppTheme.error,
      'user' => AppTheme.info,
      'auth' => AppTheme.warning,
      'success' => AppTheme.success,
      _ => switch (outcome) {
          'success' => AppTheme.success,
          'no_response' => AppTheme.error,
          _ => AppTheme.warning,
        },
    };
    final request = asMap(readable['request']);
    final response = asMap(readable['response']);
    final lines = readable['lines'];
    final curlRaw = str(view.network['curl']);
    final curl = curlRaw == null
        ? null
        : (_showRaw ? curlRaw : maskIdentifiers(curlRaw));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_canShowRaw)
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () => setState(() => _showRaw = !_showRaw),
              child: Text(_showRaw ? 'Hide raw' : 'Show raw'),
            ),
          ),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: accent.withValues(alpha: 0.25)),
          ),
          child: Row(children: [
            Icon(_outcomeIcon(outcome), color: accent, size: 22),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(spacing: 6, runSpacing: 6, children: [
                      if (fault != null &&
                          fault.faultClass != NetworkFaultClass.success)
                        NetworkFaultBadge(
                            faultClass: fault.faultClass.name,
                            label: fault.label),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                            color: accent.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(6)),
                        child: Text(str(readable['outcomeLabel']) ?? outcome,
                            style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                                color: accent)),
                      ),
                    ]),
                    const SizedBox(height: 8),
                    SelectableText(str(readable['title']) ?? view.message,
                        style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            height: 1.35)),
                    if (str(readable['actionHint'])?.isNotEmpty == true)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: SelectableText(str(readable['actionHint'])!,
                            style: TextStyle(
                                fontSize: 12, color: accent, height: 1.4)),
                      ),
                    if (str(readable['duration']) != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text('Duration: ${readable['duration']}',
                            style: const TextStyle(
                                fontSize: 12, color: AppTheme.muted)),
                      ),
                    if (readable['slow'] == true)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          'Slow request (≥ ${readable['slowThresholdMs'] ?? '—'} ms)',
                          style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: AppTheme.warning),
                        ),
                      ),
                  ]),
            ),
          ]),
        ),
        const SizedBox(height: 12),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
              child: _flowBox(Icons.upload_outlined, 'Request',
                  str(request['summary']) ?? '—', str(request['url']))),
          const Padding(
              padding: EdgeInsets.only(top: 28, left: 8, right: 8),
              child:
                  Icon(Icons.arrow_forward, size: 16, color: AppTheme.muted)),
          Expanded(
              child: _flowBox(
                  Icons.download_outlined,
                  'Response',
                  str(response['summary']) ?? '—',
                  response['hasResponse'] == true
                      ? 'HTTP ${response['statusCode'] ?? '—'}'
                      : null)),
        ]),
        if (lines is List && lines.isNotEmpty) ...[
          const SizedBox(height: 14),
          const Text('What happened',
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.muted)),
          const SizedBox(height: 8),
          ...lines.whereType<String>().map(
                (line) => Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('• ',
                            style: TextStyle(
                                color: AppTheme.primary,
                                fontWeight: FontWeight.w700)),
                        Expanded(
                            child: SelectableText(line,
                                style: const TextStyle(
                                    fontSize: 13, height: 1.45))),
                      ]),
                ),
              ),
        ],
        const SizedBox(height: 14),
        ..._postmanFacts(view, readable, showRaw: _showRaw),
        if (curl != null) ...[
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () =>
                  copyWithFeedback(context, curl, message: 'cURL copied'),
              icon: const Icon(Icons.terminal, size: 16),
              label: const Text('Copy cURL'),
            ),
          ),
        ],
      ],
    );
  }

  static List<Widget> _postmanFacts(EventView view, Map readable,
      {required bool showRaw}) {
    final network = view.network;
    final failure = asMap(network['failure']);
    final kind = str(readable['failureKind']) ??
        str(failure['kind']) ??
        inferNetworkFailureKind(network);
    final status = int.tryParse('${network['statusCode'] ?? ''}');
    final label = kind == null || kind.isEmpty
        ? str(readable['failureLabel']) ?? str(readable['faultLabel'])
        : networkFailureLabel(kind,
            statusCode: status, reason: str(failure['reason']));
    final phase = str(failure['phase']);
    final method = str(network['method']) ?? 'GET';
    final urlRaw = str(network['url']) ?? str(network['path']) ?? '';
    final url = showRaw ? urlRaw : maskIdentifiers(urlRaw);
    final host = str(failure['host']) ?? Uri.tryParse(urlRaw)?.host ?? '';
    final routeRaw = str(asMap(readable['request'])['path']) ?? urlRaw;
    final route = showRaw ? routeRaw : maskIdentifiers(routeRaw);
    final headers = asMap(failure['responseHeaders']).isNotEmpty
        ? asMap(failure['responseHeaders'])
        : asMap(asMap(network['response'])['headers']);
    final request = asMap(network['request']);
    final requestHeaders = asMap(request['headers']).isNotEmpty
        ? asMap(request['headers'])
        : asMap(network['headers']);
    final requestBody = request['body'];
    final body = asMap(network['response'])['body'] ?? network['responseBody'];
    final failed = network['hasResponse'] != true ||
        (status != null && status >= 400) ||
        (str(network['error'])?.isNotEmpty ?? false);
    final timings = asMap(failure['timings']);
    final conn = asMap(failure['connectivity']);
    final connectivity = str(conn['type']) ?? str(view.device['connectivity']);
    final online = conn['isOnline'] ?? view.device['isOnline'];
    final masked = network['bodyMasked'] == true || network['masked'] == true;
    final showRequestDetails = showRaw && method.toUpperCase() != 'GET';
    final facts = <(String, String)>[
      ('Request', '$method $url'),
      if (host.isNotEmpty) ('Host', host),
      if (route.isNotEmpty) ('Route', route),
      if (label != null && label.isNotEmpty)
        ('Status', phase == null || phase.isEmpty ? label : '$label · $phase'),
      if (kind != null && kind.isNotEmpty) ('Failure', kind),
      if (str(failure['exception']) != null)
        ('Exception', str(failure['exception'])!),
      if (failure['osErrno'] != null)
        (
          'Errno',
          '${failure['osErrno']}${str(failure['osMessage']) == null ? '' : ' · ${failure['osMessage']}'}'
        ),
      if (showRequestDetails && requestHeaders.isNotEmpty)
        (
          'Request headers',
          requestHeaders.entries.map((e) => '${e.key}: ${e.value}').join('\n')
        ),
      if (headers.isNotEmpty)
        (
          'Headers',
          headers.entries.map((e) => '${e.key}: ${e.value}').join('\n')
        ),
      if (connectivity != null)
        (
          'Connectivity',
          '$connectivity${online == null ? '' : ' · online=$online'}'
        ),
    ];
    return [
      const Text('Network',
          style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: AppTheme.muted)),
      const SizedBox(height: 8),
      if (label != null && label.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                  color: AppTheme.error.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(6)),
              child: Text(
                phase == null || phase.isEmpty ? label : '$label · $phase',
                style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: AppTheme.error),
              ),
            ),
          ),
        ),
      for (final fact in facts)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(
                width: 112,
                child: Text(fact.$1,
                    style: const TextStyle(
                        fontSize: 11,
                        color: AppTheme.muted,
                        fontWeight: FontWeight.w700))),
            Expanded(
                child: SelectableText(fact.$2,
                    style: const TextStyle(fontSize: 12, height: 1.4))),
          ]),
        ),
      if (showRequestDetails)
        ..._bodySection('Request body', requestBody,
            masked: masked, clip: false, emptyNote: 'No request body captured'),
      if ((failed || showRaw) && body != null)
        ..._bodySection(showRaw ? 'Response body' : 'Body', body,
            masked: masked, clip: !showRaw),
      if (timings.isNotEmpty) ...[
        const SizedBox(height: 8),
        Text(
          [
            for (final key in [
              'dnsMs',
              'connectMs',
              'tlsMs',
              'ttfbMs',
              'totalMs'
            ])
              if (timings[key] != null) '$key ${timings[key]}',
          ].join(' · '),
          style: const TextStyle(fontSize: 12, color: AppTheme.muted),
        ),
      ],
    ];
  }

  static List<Widget> _bodySection(
    String label,
    Object? body, {
    required bool masked,
    required bool clip,
    String? emptyNote,
  }) {
    final empty = body == null || (body is String && body.trim().isEmpty);
    return [
      Row(children: [
        Text(label,
            style: const TextStyle(
                fontSize: 11,
                color: AppTheme.muted,
                fontWeight: FontWeight.w700)),
        if (masked && !empty) ...[
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
                color: AppTheme.warning.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(4)),
            child: const Text('masked',
                style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    color: AppTheme.warning)),
          ),
        ],
      ]),
      const SizedBox(height: 4),
      if (empty)
        Text(emptyNote ?? '—',
            style: const TextStyle(fontSize: 12, color: AppTheme.muted))
      else
        SelectableText(_formatBody(body, clip: clip),
            style: const TextStyle(
                fontSize: 12, fontFamily: 'monospace', height: 1.4)),
      const SizedBox(height: 8),
    ];
  }

  static String _formatBody(Object body, {required bool clip}) {
    var text = body is String ? body : prettyJson(body);
    if (!clip && body is String) {
      final trimmed = body.trim();
      if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
        try {
          text = prettyJson(jsonDecode(trimmed));
        } catch (_) {}
      }
    }
    if (!clip || text.length <= 2048) return text;
    return '${text.substring(0, 2048)}…';
  }

  static IconData _outcomeIcon(String outcome) => switch (outcome) {
        'success' => Icons.check_circle_outline,
        'no_response' => Icons.cloud_off_outlined,
        _ => Icons.error_outline,
      };

  static Widget _flowBox(
          IconData icon, String title, String summary, String? sub) =>
      Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
            color: AppTheme.panelElevated,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: AppTheme.border)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(icon, size: 14, color: AppTheme.primary),
            const SizedBox(width: 6),
            Text(title,
                style: const TextStyle(
                    fontSize: 10,
                    color: AppTheme.muted,
                    fontWeight: FontWeight.w700)),
          ]),
          const SizedBox(height: 8),
          Text(summary,
              style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.text),
              maxLines: 3,
              overflow: TextOverflow.ellipsis),
          if (sub != null) ...[
            const SizedBox(height: 4),
            Text(sub,
                style: const TextStyle(fontSize: 11, color: AppTheme.muted),
                maxLines: 2,
                overflow: TextOverflow.ellipsis),
          ],
        ]),
      );
}

class ProductReadablePanel extends StatelessWidget {
  const ProductReadablePanel({super.key, required this.view});

  final EventView view;

  @override
  Widget build(BuildContext context) {
    final readable = view.productReadable;
    if (readable.isEmpty) return const SizedBox.shrink();

    final chips = readable['chips'];
    final lines = readable['lines'];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AppTheme.info.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: AppTheme.info.withValues(alpha: 0.25)),
          ),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (chips is List && chips.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final c in chips.whereType<Map>())
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: AppTheme.info.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          '${c['label']}: ${c['value']}',
                          style: const TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w800,
                              color: AppTheme.info),
                        ),
                      ),
                  ],
                ),
              ),
            SelectableText(
              str(readable['title']) ?? 'Product context',
              style: const TextStyle(
                  fontSize: 15, fontWeight: FontWeight.w800, height: 1.35),
            ),
          ]),
        ),
        if (lines is List && lines.isNotEmpty) ...[
          const SizedBox(height: 14),
          const Text('What this means',
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.muted)),
          const SizedBox(height: 8),
          ...lines.whereType<String>().map(
                (line) => Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('• ',
                            style: TextStyle(
                                color: AppTheme.primary,
                                fontWeight: FontWeight.w700)),
                        Expanded(
                            child: SelectableText(line,
                                style: const TextStyle(
                                    fontSize: 13, height: 1.45))),
                      ]),
                ),
              ),
        ],
      ],
    );
  }
}
