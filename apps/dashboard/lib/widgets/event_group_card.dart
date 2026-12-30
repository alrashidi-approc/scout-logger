import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../theme/scout_tokens.dart';
import 'ui/issue_card.dart';
import 'ui/issue_row.dart';
import 'ui/severity_badge.dart';

class EventGroupCard extends StatelessWidget {
  const EventGroupCard({super.key, required this.group, this.onTap});

  final Map<String, dynamic> group;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final type = group['type'] as String? ?? 'log';
    final expected = group['isExpected'] == true || group['isIgnored'] == true;
    final level = (group['level'] as String?)?.toLowerCase();
    final effectiveLevel = expected
        ? 'info'
        : level ??
            (type == 'log' || type == 'span' || type == 'session'
                ? 'info'
                : 'error');
    final title =
        group['title']?.toString() ?? group['key']?.toString() ?? type;
    final count = (group['count'] as num?)?.toInt() ?? 0;
    final last = DateTime.tryParse(group['lastSeenAt'] as String? ?? '');
    final first = DateTime.tryParse(group['firstSeenAt'] as String? ?? '');
    final lastLabel =
        last != null ? DateFormat('MMM d · HH:mm').format(last.toLocal()) : '—';
    final firstLabel =
        first != null ? DateFormat('MMM d').format(first.toLocal()) : null;
    final people = (group['usersAffected'] as num?)?.toInt() ??
        (group['affectedUsers'] as num?)?.toInt();
    final severity = parseScoutSeverity(effectiveLevel) ??
        parseScoutSeverity(type) ??
        ScoutSeverity.low;
    final meta = [
      '$count event${count == 1 ? '' : 's'}',
      if (firstLabel != null) 'first $firstLabel',
      if (expected) group['isIgnored'] == true ? 'Ignored' : 'Expected',
    ].join(' · ');

    final tap = onTap ?? () {};
    if (isCompact(context)) {
      return Padding(
        padding: const EdgeInsets.only(bottom: ScoutSpace.s12),
        child: IssueCard(
          title: title,
          onTap: tap,
          severity: severity,
          typeLabel: type,
          meta: meta,
          people: people,
          lastSeen: lastLabel,
          progress:
              people == null ? null : (people / (people + 10)).clamp(0.05, 1.0),
        ),
      );
    }

    return IssueRow(
      title: title,
      onTap: tap,
      severity: severity,
      typeLabel: type,
      meta: meta,
      people: people,
      lastSeen: lastLabel,
      showSparkline: !isMedium(context),
    );
  }
}
