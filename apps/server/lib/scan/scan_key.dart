import '../util/ids.dart';
import '../util/insights.dart';

class IssueScanRow {
  const IssueScanRow({
    required this.id,
    required this.title,
    required this.type,
    required this.eventCount,
    required this.firstSeen,
    required this.lastSeen,
    this.stack,
    this.sessions = 0,
  });

  final String id;
  final String title;
  final String type;
  final int eventCount;
  final DateTime firstSeen;
  final DateTime lastSeen;
  final String? stack;
  final int sessions;
}

class ErrorCluster {
  const ErrorCluster({
    required this.scanKey,
    required this.issueIds,
    required this.sessions,
    required this.events,
    required this.firstSeen,
    required this.lastSeen,
  });

  final String scanKey;
  final List<String> issueIds;
  final int sessions;
  final int events;
  final DateTime firstSeen;
  final DateTime lastSeen;
}

String scanKey({required String title, required String type, String? stack}) {
  var key = normalizeMessage(title);
  key = key
      .replaceAll(RegExp(r'\?.*$'), '')
      .replaceAll(RegExp(r'[\w.+-]+@[\w-]+(\.[\w-]+)+'), '')
      .replaceAll(RegExp(r'\+?\d[\d\s().-]{7,}\d'), '')
      .replaceAll(RegExp(r'\b[0-9a-fA-F]{16,}\b'), '')
      .replaceAll(RegExp(r'\b[A-Za-z0-9+/]{16,}={0,2}\b'), '')
      .replaceAll(RegExp(r'\d+'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  final culprit = stackCulpritFromTrace(stack);
  return culprit == null ? '$key|$type' : '$key|$type|$culprit';
}

List<ErrorCluster> clusterIssues(List<IssueScanRow> issues) {
  final groups = <String, List<IssueScanRow>>{};
  for (final issue in issues) {
    final key = scanKey(title: issue.title, type: issue.type, stack: issue.stack);
    groups.putIfAbsent(key, () => []).add(issue);
  }
  final out = <ErrorCluster>[];
  for (final e in groups.entries) {
    final rows = [...e.value]..sort((a, b) => a.id.compareTo(b.id));
    out.add(ErrorCluster(
      scanKey: e.key,
      issueIds: [for (final r in rows) r.id],
      sessions: rows.fold<int>(0, (n, r) => n + r.sessions),
      events: rows.fold<int>(0, (n, r) => n + r.eventCount),
      firstSeen: rows.map((r) => r.firstSeen).reduce((a, b) => a.isBefore(b) ? a : b),
      lastSeen: rows.map((r) => r.lastSeen).reduce((a, b) => a.isAfter(b) ? a : b),
    ));
  }
  out.sort((a, b) => b.sessions.compareTo(a.sessions));
  return out;
}
