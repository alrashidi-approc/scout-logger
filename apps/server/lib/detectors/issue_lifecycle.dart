import 'detector.dart';

class IssueLifecycle {
  const IssueLifecycle({
    required this.issueId,
    required this.fingerprint,
    required this.title,
    required this.status,
    required this.firstSeenAt,
    required this.lastSeenAt,
    this.resolvedAt,
    this.resolvedInRelease,
    this.lastRelease,
    this.firstRelease,
    this.actors24h = 0,
    this.actorsPrev24h = 0,
  });

  final String issueId;
  final String fingerprint;
  final String title;
  final String status;
  final DateTime firstSeenAt;
  final DateTime lastSeenAt;
  final DateTime? resolvedAt;
  final String? resolvedInRelease;
  final String? lastRelease;
  final String? firstRelease;
  final int actors24h;
  final int actorsPrev24h;
}

bool _olderRelease(String? eventRelease, String? current) {
  if (eventRelease == null || current == null || eventRelease.isEmpty || current.isEmpty || eventRelease == current) {
    return false;
  }
  List<int>? parts(String v) {
    final raw = v.split(RegExp(r'[^0-9]+')).where((s) => s.isNotEmpty).toList();
    if (raw.isEmpty) return null;
    return [for (final s in raw) int.parse(s)];
  }

  final a = parts(eventRelease);
  final b = parts(current);
  if (a == null || b == null) return false;
  final n = a.length > b.length ? a.length : b.length;
  for (var i = 0; i < n; i++) {
    final x = i < a.length ? a[i] : 0;
    final y = i < b.length ? b[i] : 0;
    if (x != y) return x < y;
  }
  return false;
}

List<Detection> detectIssueLifecycle(List<IssueLifecycle> issues, {required DateTime now}) {
  final hits = <Detection>[];
  for (final issue in issues) {
    if (!issue.fingerprint.startsWith('v3:')) continue;
    final age = now.difference(issue.firstSeenAt);
    if (issue.status == 'open' && age <= const Duration(hours: 24) && issue.actors24h >= 5) {
      hits.add(_hit(issue, 'new', now));
      continue;
    }
    final resolvedAt = issue.resolvedAt;
    final afterResolve = resolvedAt != null && issue.lastSeenAt.isAfter(resolvedAt);
    final older = _olderRelease(issue.lastRelease, issue.resolvedInRelease);
    if ((issue.status == 'regressed' || (issue.status == 'resolved' && afterResolve)) && afterResolve && !older) {
      hits.add(_hit(issue, 'regression', now));
      continue;
    }
    if (issue.actorsPrev24h > 0 && issue.actors24h >= issue.actorsPrev24h * 3 && issue.actors24h >= 20) {
      hits.add(_hit(issue, 'escalation', now));
    }
  }
  return hits;
}

Detection _hit(IssueLifecycle issue, String kind, DateTime now) => Detection(
      detector: 'issue_lifecycle',
      fingerprint: '${issue.fingerprint}|$kind',
      title: '${issue.title} · $kind',
      severity: kind == 'regression' ? 'high' : 'medium',
      windowStart: issue.firstSeenAt,
      windowEnd: now,
      payload: {
        'kind': kind,
        'issueId': issue.issueId,
        'actors24h': issue.actors24h,
        'firstRelease': issue.firstRelease,
      },
    );
