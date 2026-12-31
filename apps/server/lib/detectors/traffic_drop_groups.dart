import 'package:postgres/postgres.dart';

import '../patterns/aggregate_evaluator.dart';
import 'stats.dart';

const trafficDropLookback = Duration(days: 28);

class TrafficHourEval {
  const TrafficHourEval({
    required this.hour,
    required this.events,
    required this.baseline,
    required this.ratio,
    required this.learning,
  });

  final DateTime hour;
  final int events;
  final int baseline;
  final double ratio;
  final bool learning;
}

DateTime utcHour(DateTime at) => DateTime.utc(at.year, at.month, at.day, at.hour);

TrafficHourEval evaluateTrafficHour(Map<DateTime, int> eventsByHour, DateTime hour) {
  final at = utcHour(hour);
  final events = eventsByHour[at] ?? 0;
  final samples = [
    for (final e in eventsByHour.entries) (at: e.key, value: e.value.toDouble()),
  ];
  final base = hourOfWeekBaseline(samples, at);
  final baseline = base.median.round();
  final learning = base.fallback;
  final ratio = baseline <= 0 ? 1.0 : events / baseline;
  return TrafficHourEval(hour: at, events: events, baseline: baseline, ratio: ratio, learning: learning);
}

/// Last two completed hours vs hour-of-week median. Empty when learning or not a sustained drop.
/// Pattern JSON `confirmRuns` is unused; this two-hour check is the confirmation.
List<AggregateGroup> trafficDropCountGroups({
  required DateTime now,
  required Map<DateTime, int> eventsByHour,
  required int minBaseline,
  double maxRatio = 0.3,
}) {
  final last = utcHour(now).subtract(const Duration(hours: 1));
  final prev = last.subtract(const Duration(hours: 1));
  final current = evaluateTrafficHour(eventsByHour, last);
  final prior = evaluateTrafficHour(eventsByHour, prev);
  if (current.learning || prior.learning) return const [];
  if (current.baseline < minBaseline || prior.baseline < minBaseline) return const [];
  if (current.baseline <= 0 || prior.baseline <= 0) return const [];
  if (current.ratio > maxRatio || prior.ratio > maxRatio) return const [];
  return [
    AggregateGroup(
      scope: {'hour': current.hour.toIso8601String()},
      numerator: current.events,
      denominator: current.baseline,
      baselineNumerator: current.baseline,
      baselineDenominator: current.baseline,
      sessions: current.events,
    ),
  ];
}

Future<Map<DateTime, int>> loadProjectHourEvents(
  Session conn,
  String projectId, {
  required DateTime from,
  required DateTime until,
}) async {
  final rows = await conn.execute(
    Sql.named('''
      SELECT receive_hour, COALESCE(SUM(events),0)::int
      FROM rollup_project_hour
      WHERE project_id = @pid AND receive_hour >= @from AND receive_hour < @until
      GROUP BY 1
    '''),
    parameters: {'pid': projectId, 'from': from, 'until': until},
  );
  return {
    for (final r in rows) (r[0] as DateTime).toUtc(): r[1] as int,
  };
}
