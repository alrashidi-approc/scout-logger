import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'package:scout_models/scout_models.dart';

import '../theme/app_theme.dart';
import '../utils/event_view.dart';
import '../utils/display_safe.dart';
import '../utils/id_mask.dart';
import '../utils/issue_view.dart';
import '../utils/user_identity.dart';
import 'level_badge.dart';

class EventCard extends StatelessWidget {
  const EventCard({super.key, required this.event, this.onTap});

  final Map<String, dynamic> event;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final type = event['type'] as String? ?? 'error';
    final level = (event['level'] as String?)?.toLowerCase();
    final category = event['category'] as String?;
    final effectiveLevel =
        level ?? (type == 'log' || type == 'span' ? 'info' : 'error');
    final occurred = DateTime.tryParse(event['occurredAt'] as String? ?? '');
    final time = occurred != null
        ? DateFormat('MMM d, yyyy · HH:mm:ss').format(occurred.toLocal())
        : '—';
    final title = safeText(event['message']?.toString() ?? type, maxLen: 120);
    final release = event['release']?.toString() ?? '—';
    final appVer = EventView(event).appVersionLabel;
    final device =
        event['deviceName']?.toString() ?? event['platform']?.toString() ?? '—';
    final routeRaw = event['route']?.toString() ?? '—';
    final route = routeRaw == '—' ? routeRaw : safeText(routeRaw);
    final url = safeText(event['networkUrl']?.toString() ?? '');
    final status = event['statusCode']?.toString() ?? '';
    final serverFault = event['faultClass']?.toString();
    final networkFault = type == 'network' && status.isNotEmpty
        ? classifyNetworkFault({'statusCode': int.tryParse(status)})
        : null;
    final env = event['environment']?.toString() ?? '—';
    final guest = event['isGuest'] == true || isGuestEvent(event);
    final networkish = type == 'network' || type == 'span';
    final expectedNet = networkish &&
        (event['isExpected'] == true ||
            event['isIgnored'] == true ||
            isExpectedOrNonOperationalNetwork(event));
    final ignoredNet =
        networkish && event['isIgnored'] == true && event['isExpected'] != true;
    final faultClass = serverFault ?? networkFault?.faultClass.name;
    final faultLabel = event['faultLabel']?.toString() ?? networkFault?.label;
    final isCriticalNet =
        !expectedNet && faultClass == NetworkFaultClass.critical.name;
    final errorFocus = !expectedNet &&
        (effectiveLevel == 'error' || type == 'crash' || isCriticalNet);
    final compact = MediaQuery.sizeOf(context).width < 720;

    final endpointLabel = url.isEmpty
        ? null
        : (status.isNotEmpty
            ? '$status · ${_shortLabel(url)}'
            : _shortLabel(url));

    return Container(
      margin: EdgeInsets.only(bottom: compact ? 10 : 12),
      decoration: BoxDecoration(
        color: errorFocus
            ? AppTheme.error.withValues(alpha: 0.06)
            : AppTheme.panel,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: errorFocus
              ? AppTheme.error.withValues(alpha: 0.55)
              : AppTheme.border,
          width: errorFocus ? 1.5 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          child: Stack(
            children: [
              Padding(
                padding: EdgeInsets.only(left: errorFocus ? 4 : 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 12, 14, 0),
                      child: Row(children: [
                        Text(time,
                            style: const TextStyle(
                                fontSize: 11,
                                color: AppTheme.muted,
                                fontWeight: FontWeight.w600)),
                        const Spacer(),
                        const Icon(Icons.chevron_right,
                            size: 18, color: AppTheme.muted),
                      ]),
                    ),
                    Container(
                      margin: const EdgeInsets.fromLTRB(10, 8, 10, 0),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: errorFocus
                            ? AppTheme.error.withValues(alpha: 0.1)
                            : AppTheme.panelElevated,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: errorFocus
                              ? AppTheme.error.withValues(alpha: 0.25)
                              : AppTheme.border,
                        ),
                      ),
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(spacing: 6, runSpacing: 6, children: [
                              if (expectedNet)
                                _pill(ignoredNet ? 'Ignored' : 'Expected',
                                    AppTheme.muted)
                              else
                                LevelBadge(
                                    level: effectiveLevel,
                                    type: type,
                                    compact: true),
                              LevelBadge(
                                  type: type,
                                  compact: true,
                                  transportOnly: true),
                              if (!expectedNet &&
                                  faultClass != null &&
                                  faultClass !=
                                      NetworkFaultClass.success.name &&
                                  faultLabel != null)
                                NetworkFaultBadge(
                                  faultClass: faultClass,
                                  label: faultLabel,
                                  compact: true,
                                ),
                              if (guest) const GuestBadge(compact: true),
                              if (category != null && category.isNotEmpty)
                                _pill(category.toUpperCase(), AppTheme.muted),
                            ]),
                            const SizedBox(height: 10),
                            Text(
                              title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w800,
                                color:
                                    errorFocus ? AppTheme.error : AppTheme.text,
                                height: 1.3,
                              ),
                            ),
                            if (device != '—' ||
                                appVer != '—' ||
                                release != '—' ||
                                route != '—' ||
                                endpointLabel != null) ...[
                              const SizedBox(height: 8),
                              Wrap(spacing: 5, runSpacing: 5, children: [
                                if (device != '—')
                                  _metaTag(
                                      Icons.phone_android_outlined, device),
                                if (appVer != '—')
                                  _metaTag(Icons.layers_outlined, appVer),
                                if (release != '—')
                                  _metaTag(Icons.verified_outlined, release),
                                if (route != '—')
                                  _metaTag(Icons.route_outlined, route),
                                if (endpointLabel != null)
                                  _metaTag(Icons.lan_outlined, endpointLabel,
                                      max: 40),
                              ]),
                            ],
                          ]),
                    ),
                    if (env != '—' && env.trim().isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                        child: Text('Environment: $env',
                            style: const TextStyle(
                                fontSize: 11, color: AppTheme.muted)),
                      )
                    else
                      const SizedBox(height: 12),
                  ],
                ),
              ),
              if (errorFocus)
                const Positioned(
                    left: 0,
                    top: 0,
                    bottom: 0,
                    child: SizedBox(
                        width: 4, child: ColoredBox(color: AppTheme.error))),
            ],
          ),
        ),
      ),
    );
  }

  static String _shortLabel(String raw, {int max = 28}) {
    final s = raw.trim();
    if (s.length <= max) return s;
    return '${s.substring(0, max - 1)}…';
  }

  static Widget _metaTag(IconData icon, String text, {int max = 28}) {
    final short = _shortLabel(text, max: max);
    final truncated = short != text;
    final tag = Container(
      constraints: const BoxConstraints(maxWidth: 148),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: AppTheme.bg,
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: AppTheme.border.withValues(alpha: 0.75)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 11, color: AppTheme.muted),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              short,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.muted),
            ),
          ),
        ],
      ),
    );
    if (!truncated) return tag;
    return Tooltip(
      message: text,
      waitDuration: const Duration(milliseconds: 250),
      child: tag,
    );
  }

  static Widget _pill(String label, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: AppTheme.panelElevated,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: AppTheme.border),
        ),
        child: Text(label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
                fontSize: 10, fontWeight: FontWeight.w600, color: color)),
      );
}

class IssueCard extends StatelessWidget {
  const IssueCard({
    super.key,
    required this.issue,
    required this.onTap,
    this.sinceLastVisit = false,
    this.attentionReason,
    this.plainLanguage = false,
  });

  final Map<String, dynamic> issue;
  final VoidCallback onTap;

  /// Triage inbox: first seen / regressed / spiking after the user's previous visit.
  final bool sinceLastVisit;
  final String? attentionReason;
  final bool plainLanguage;

  @override
  Widget build(BuildContext context) {
    final type = issue['type'] as String? ?? 'error';
    final level = issueLevel(issue);
    final priority = issue['priority'] as int?;
    final reasons =
        (issue['priorityReasons'] as List?)?.cast<String>() ?? const [];
    final noise = issue['noiseReason'] as String?;
    final subtitle =
        issue['summary'] as String? ?? issue['likelyCause'] as String?;
    final last = DateTime.tryParse(issue['lastSeenAt'] as String? ?? '');
    final lastLabel =
        last != null ? DateFormat.yMMMd().add_jm().format(last.toLocal()) : '—';
    final status = issue['status'] as String? ?? 'open';
    final compact = MediaQuery.sizeOf(context).width < 600;
    final resolved = status == 'resolved';
    final errorFocus = !resolved && issueErrorFocus(issue);
    final warningFocus = !resolved && !errorFocus && issueWarningFocus(issue);
    final accent = errorFocus
        ? AppTheme.error
        : warningFocus
            ? AppTheme.warning
            : level == 'success'
                ? AppTheme.success
                : null;
    final users = (issue['affectedUsers'] as num?)?.toInt() ?? 0;
    final events = (issue['eventCount'] as num?)?.toInt() ?? 0;

    return Container(
      margin: EdgeInsets.only(bottom: compact ? 8 : 10),
      decoration: BoxDecoration(
        color: errorFocus
            ? AppTheme.error.withValues(alpha: 0.06)
            : warningFocus
                ? AppTheme.warning.withValues(alpha: 0.06)
                : AppTheme.panel,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: resolved
              ? AppTheme.success.withValues(alpha: 0.35)
              : accent?.withValues(alpha: 0.55) ?? AppTheme.border,
          width: errorFocus ? 1.5 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Stack(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(errorFocus || warningFocus ? 14 : 0,
                  compact ? 12 : 14, compact ? 12 : 14, compact ? 12 : 14),
              child:
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    if (plainLanguage)
                      _badge(issueTypeTag(issue), accent ?? AppTheme.primary)
                    else ...[
                      LevelBadge(level: level, type: type, compact: compact),
                      if (type == 'network')
                        LevelBadge(
                            type: type, compact: compact, transportOnly: true),
                    ],
                    _badge(
                        issueSeverityLabel(issue),
                        issueSeverityLabel(issue) == 'High'
                            ? AppTheme.error
                            : issueSeverityLabel(issue) == 'Medium'
                                ? AppTheme.warning
                                : AppTheme.muted),
                    if (!plainLanguage && priority != null && priority > 0)
                      Tooltip(
                        message: reasons.isEmpty
                            ? 'Priority $priority'
                            : reasons.join('\n'),
                        child: _badge(
                          switch (priority) {
                            1 => 'Critical',
                            2 => 'High',
                            3 => 'Medium',
                            _ => 'Low',
                          },
                          priorityColor(priority),
                        ),
                      ),
                    if (!plainLanguage && issue['spike'] == true)
                      _badge('SPIKE', AppTheme.error),
                    if (sinceLastVisit)
                      _badge('SINCE LAST VISIT', AppTheme.primary),
                  ],
                ),
                SizedBox(width: compact ? 10 : 12),
                Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          safeText(issue['title'] as String? ?? 'Unknown',
                              maxLen: 120),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: compact ? 14 : 15,
                            color: errorFocus ? AppTheme.error : AppTheme.text,
                          ),
                        ),
                        if (plainLanguage) ...[
                          const SizedBox(height: 4),
                          Text(
                            '$users users affected · $events events',
                            style: const TextStyle(
                                fontSize: 12,
                                color: AppTheme.muted,
                                fontWeight: FontWeight.w600),
                          ),
                          if (attentionReason != null) ...[
                            const SizedBox(height: 2),
                            Text(attentionReason!,
                                style: const TextStyle(
                                    fontSize: 12, color: AppTheme.text)),
                          ],
                          const SizedBox(height: 4),
                          Text('Last $lastLabel',
                              style: const TextStyle(
                                  fontSize: 11, color: AppTheme.muted)),
                        ] else ...[
                          if (subtitle != null && subtitle.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(maskUrlOrPath(subtitle),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontSize: 12, color: AppTheme.muted)),
                          ],
                          SizedBox(height: compact ? 6 : 8),
                          Wrap(spacing: 12, runSpacing: 4, children: [
                            _meta(Icons.repeat, _eventCountLabel(issue)),
                            if (users > 0)
                              _meta(Icons.people_outline,
                                  '$users users affected'),
                            if (issue['topDevice'] != null)
                              _meta(Icons.devices, '${issue['topDevice']}'),
                            _meta(Icons.public,
                                issue['topCountry'] as String? ?? '—'),
                            _meta(Icons.schedule, lastLabel),
                            _meta(Icons.flag_outlined, status,
                                color: resolved
                                    ? AppTheme.success
                                    : AppTheme.muted),
                            if (noise != null)
                              _badge('noise · ${noise.replaceAll('_', ' ')}',
                                  AppTheme.muted),
                            for (final s in suspectLabels(issue))
                              _badge(s, AppTheme.muted),
                          ]),
                        ],
                      ]),
                ),
                const Icon(Icons.chevron_right, color: AppTheme.muted),
              ]),
            ),
            if (errorFocus)
              const Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  child: SizedBox(
                      width: 4, child: ColoredBox(color: AppTheme.error)))
            else if (warningFocus)
              const Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  child: SizedBox(
                      width: 4, child: ColoredBox(color: AppTheme.warning))),
          ],
        ),
      ),
    );
  }

  String _eventCountLabel(Map<String, dynamic> issue) {
    final count = issue['eventCount'] as int? ?? 0;
    final total = issue['totalEventCount'] as int?;
    if (total != null && total != count) return '$count events · $total total';
    return '$count events';
  }

  Widget _badge(String label, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
            color: color.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(6)),
        child: Text(label,
            style: TextStyle(
                color: color,
                fontWeight: FontWeight.w700,
                fontSize: 10,
                letterSpacing: 0.4)),
      );

  Widget _meta(IconData icon, String text, {Color? color}) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color ?? AppTheme.muted),
          const SizedBox(width: 4),
          Text(text,
              style: TextStyle(fontSize: 12, color: color ?? AppTheme.muted)),
        ],
      );
}
