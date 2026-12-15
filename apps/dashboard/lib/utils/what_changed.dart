/// Deterministic "What changed" insight lines for Home (not LLM, not alerts).
library;

class WhatChangedInsight {
  const WhatChangedInsight({
    required this.id,
    required this.text,
    this.path,
    this.query = const {},
  });

  final String id;
  final String text;
  final String? path;
  final Map<String, String> query;
}

/// Build 2–4 insight sentences from overview payload + recent issues.
/// Respects expected outcomes by skipping endpoints marked expected when present.
List<WhatChangedInsight> buildWhatChanged({
  required Map<String, dynamic> overview,
  List<Map<String, dynamic>> recentIssues = const [],
  int max = 4,
}) {
  final out = <WhatChangedInsight>[];
  final latestRelease = overview['latestRelease']?.toString();
  final newSince = (overview['newIssuesSinceLatestRelease'] as num?)?.toInt() ?? 0;
  final deltas = overview['deltas'] is Map ? Map<String, dynamic>.from(overview['deltas'] as Map) : const <String, dynamic>{};
  final crashesDelta = (deltas['crashes'] as num?)?.toDouble();
  final errorsDelta = (deltas['errors'] as num?)?.toDouble();
  final endpoints = overview['topFailingEndpoints'] is List
      ? [
          for (final e in overview['topFailingEndpoints'] as List)
            if (e is Map) Map<String, dynamic>.from(e),
        ]
      : const <Map<String, dynamic>>[];

  // New issue since release
  if (newSince > 0 && latestRelease != null && latestRelease.isNotEmpty) {
    final sample = recentIssues.cast<Map<String, dynamic>?>().firstWhere(
          (i) => i != null && (i['firstRelease']?.toString() == latestRelease || i['isNewSinceRelease'] == true),
          orElse: () => recentIssues.isNotEmpty ? recentIssues.first : null,
        );
    final title = sample?['title']?.toString();
    final users = (sample?['affectedUsers'] as num?)?.toInt();
    final label = title != null && title.isNotEmpty
        ? (title.length > 48 ? '${title.substring(0, 48)}…' : title)
        : '$newSince new issue${newSince == 1 ? '' : 's'}';
    final usersBit = users != null && users > 0 ? ' — $users users' : (newSince > 1 ? ' — $newSince fingerprints' : '');
    out.add(WhatChangedInsight(
      id: 'new-since-release',
      text: 'New issue $label since release $latestRelease$usersBit',
      path: 'issues',
      query: {'firstRelease': latestRelease},
    ));
  }

  // Endpoint slower / failing more
  for (final ep in endpoints) {
    if (out.length >= max) break;
    if (ep['expected'] == true || ep['isExpected'] == true) continue;
    final route = ep['route']?.toString() ?? ep['endpoint']?.toString() ?? ep['url']?.toString();
    if (route == null || route.isEmpty) continue;
    final errRate = (ep['errorRatePct'] as num?)?.toDouble() ?? (ep['errorRate'] as num?)?.toDouble();
    final baseline = (ep['baselineErrorRatePct'] as num?)?.toDouble() ?? (ep['baselineErrorRate'] as num?)?.toDouble();
    final p95 = (ep['p95Ms'] as num?)?.toInt();
    final baseP95 = (ep['baselineP95Ms'] as num?)?.toInt();
    final failingMore = errRate != null && baseline != null && errRate > baseline * 1.5 && errRate >= 5;
    final slower = p95 != null && baseP95 != null && baseP95 > 0 && p95 >= baseP95 * 2 && p95 >= 1000;
    if (!failingMore && !slower) continue;
    final short = route.length > 40 ? '…${route.substring(route.length - 40)}' : route;
    out.add(WhatChangedInsight(
      id: 'endpoint-$short',
      text: failingMore
          ? 'Endpoint $short failing more than usual'
          : 'Endpoint $short slower than usual (p95 ${p95}ms)',
      path: 'insights',
      query: const {'tab': 'api'},
    ));
    break;
  }

  // Crashes back to normal / rising
  if (crashesDelta != null) {
    if (crashesDelta <= -30) {
      out.add(const WhatChangedInsight(
        id: 'crashes-normal',
        text: 'Crashes back to normal vs the prior period',
        path: 'events',
        query: {'type': 'crash'},
      ));
    } else if (crashesDelta >= 40) {
      out.add(WhatChangedInsight(
        id: 'crashes-up',
        text: 'Crashes up ${crashesDelta.toStringAsFixed(0)}% vs the prior period',
        path: 'events',
        query: const {'type': 'crash'},
      ));
    }
  }

  // Errors volume
  if (errorsDelta != null && errorsDelta >= 50 && out.length < max) {
    out.add(WhatChangedInsight(
      id: 'errors-up',
      text: 'Errors up ${errorsDelta.toStringAsFixed(0)}% vs the prior period',
      path: 'events',
      query: const {'level': 'error', 'type': 'errors'},
    ));
  }

  // Open issue spike from recent list
  if (recentIssues.isNotEmpty && out.length < max) {
    final top = recentIssues.first;
    final title = top['title']?.toString();
    final users = (top['affectedUsers'] as num?)?.toInt() ?? 0;
    final events = (top['eventCount'] as num?)?.toInt() ?? 0;
    if (title != null && title.isNotEmpty && (users >= 5 || events >= 20)) {
      final short = title.length > 48 ? '${title.substring(0, 48)}…' : title;
      final id = top['id']?.toString();
      out.add(WhatChangedInsight(
        id: 'top-issue',
        text: users > 0 ? 'Top open issue $short — $users users' : 'Top open issue $short — $events events',
        path: id != null ? 'issues/$id' : 'issues',
      ));
    }
  }

  if (out.isEmpty) {
    return const [
      WhatChangedInsight(id: 'none', text: 'Nothing unusual in this period.'),
    ];
  }
  return out.take(max).toList();
}
