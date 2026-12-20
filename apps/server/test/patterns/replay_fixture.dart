import 'package:scout_models/scout_models.dart';
import 'package:scout_server/patterns/journey_evaluator.dart';
import 'package:scout_server/patterns/journey_event.dart';
import 'package:scout_server/util/issue_rules.dart';

bool replayFixture(PatternDef pattern, Map<String, dynamic> fx) {
  if (pattern.kind == 'journey.sequence') {
    final expected = [
      for (final r in (fx['expected'] is List ? fx['expected'] as List : const []))
        if (r is Map)
          ExpectedNetworkResponse(
            path: '${r['path']}',
            method: '${r['method'] ?? '*'}',
            statusCodes: [for (final c in (r['statusCodes'] as List? ?? const [])) if (c is num) c.toInt()],
          ),
    ];
    final ctx = JourneyContext(
      expected: expected,
      faultOverrides: const {},
      issueRules: IssueRules(),
      ignoredIssueIds: const {},
      criticalScreens: [for (final s in (fx['criticalScreens'] as List? ?? const [])) s.toString()],
      slowThresholdMs: 3000,
    );
    final events = [
      for (final e in (fx['events'] as List? ?? const []))
        if (e is Map) Map<String, dynamic>.from(e),
    ];
    final journey = buildJourney(events: events, ctx: ctx, endedAt: fx['endedAt']?.toString());
    return evaluateJourneys(patterns: [pattern], events: journey, ctx: ctx).isNotEmpty;
  }
  return replayAggregate(pattern, fx);
}

bool replayAggregate(PatternDef pattern, Map<String, dynamic> fx) {
  final r = fx['rollups'] is Map ? Map<String, dynamic>.from(fx['rollups'] as Map) : <String, dynamic>{};
  switch (pattern.id) {
    case 'endpoint_broken':
      final calls = (r['calls'] as num?)?.toInt() ?? 0;
      final errors = (r['errors'] as num?)?.toInt() ?? 0;
      final expected = (r['expected'] as num?)?.toInt() ?? 0;
      final baseline = (r['baseline'] as num?)?.toDouble() ?? 0.05;
      if (calls < 50) return false;
      final share = (errors - expected).clamp(0, calls) / calls;
      return share >= 0.2 && share >= baseline * 3;
    case 'error_rate_spike':
      final events = (r['events'] as num?)?.toInt() ?? 0;
      final errors = (r['errors'] as num?)?.toInt() ?? 0;
      final baseline = (r['baseline'] as num?)?.toDouble() ?? 0.02;
      if (events < 50) return false;
      final share = errors / events;
      return share > baseline && (share >= baseline * 3 || errors >= 20);
    case 'traffic_drop':
      final events = (r['events'] as num?)?.toInt() ?? 0;
      final baseline = (r['baseline'] as num?)?.toDouble() ?? 0;
      final healthy = r['ingestHealthy'] != false;
      return healthy && baseline >= 200 && events <= baseline * 0.3;
    case 'latency_regression':
      final p95 = (r['p95'] as num?)?.toDouble() ?? 0;
      final baseline = (r['baselineP95'] as num?)?.toDouble() ?? 1;
      final calls = (r['calls'] as num?)?.toInt() ?? 0;
      return calls >= 50 && baseline > 0 && p95 / baseline >= 2;
    case 'country_failures':
      final share = (r['share'] as num?)?.toDouble() ?? 0;
      final others = (r['others'] as num?)?.toDouble() ?? 0;
      final n = (r['events'] as num?)?.toInt() ?? 0;
      return n >= 50 && others > 0 && share >= others * 3 && share >= 0.2;
    case 'new_error_type':
      final actors = (r['actors'] as num?)?.toInt() ?? 0;
      final events = (r['events'] as num?)?.toInt() ?? 0;
      final ignored = r['ignored'] == true;
      final isNew = r['isNew'] == true;
      return !ignored && isNew && (actors >= 2 || events >= 3);
    case 'release_crash_cluster':
      final newest = (r['newestCrashFree'] as num?)?.toDouble() ?? 1;
      final prev = (r['prevCrashFree'] as num?)?.toDouble() ?? 1;
      final sessions = (r['sessions'] as num?)?.toInt() ?? 0;
      return sessions >= 50 && newest < prev - 0.02;
    default:
      return false;
  }
}
