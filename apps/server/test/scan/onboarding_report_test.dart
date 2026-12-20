import 'dart:convert';

import 'package:scout_server/scan/onboarding_scan.dart';
import 'package:test/test.dart';

void main() {
  test('report JSON has no identifiers or raw messages', () {
    final report = buildReport(
      health: {'sessions': 10, 'badRate': 0.1, 'crashFree': 0.99, 'topFailingRoutes': []},
      topProblems: const [],
      candidates: const [],
      noise: const [],
      incidents: const [],
      signals: const {'sessions': true},
      flows: const [],
      screensCount: 12,
      clusters: {'openIssues': 2, 'clusterCount': 1, 'top': [], 'mergeSuggestions': []},
      stuckMarkers: const [],
    );
    final raw = jsonEncode(report);
    expect(raw.contains('session_id'), isFalse);
    expect(raw.contains('user_id'), isFalse);
    expect(raw.contains('install_id'), isFalse);
    expect(raw.contains('@'), isFalse);
    expect(report['screens']['count'], 12);
  });
}
