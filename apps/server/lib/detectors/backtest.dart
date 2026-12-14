import 'dart:convert';

import 'package:postgres/postgres.dart';

import '../db/scout_db.dart';
import '../util/ids.dart';
import 'detector.dart';
import 'rate_spike.dart';
import 'traffic_drop.dart';

class IncidentLabel {
  const IncidentLabel({required this.kind, required this.start, required this.end, this.note});

  final String kind;
  final DateTime start;
  final DateTime end;
  final String? note;
}

class BacktestReport {
  const BacktestReport({
    required this.precision,
    required this.recall,
    required this.timeToDetect,
    this.notes = const [],
  });

  final double precision;
  final double recall;
  final Duration timeToDetect;
  final List<String> notes;

  String toText() => [
        'precision ${precision.toStringAsFixed(3)}',
        'recall ${recall.toStringAsFixed(3)}',
        'time-to-detect ${timeToDetect.inMinutes}m',
        for (final n in notes) n,
      ].join('\n');
}

bool _overlaps(Detection d, IncidentLabel label) =>
    d.windowStart.isBefore(label.end) && d.windowEnd.isAfter(label.start);

BacktestReport scoreDetections({
  required List<Detection> detections,
  required List<IncidentLabel> labels,
}) {
  if (detections.isEmpty && labels.isEmpty) {
    return const BacktestReport(precision: 1, recall: 1, timeToDetect: Duration.zero);
  }
  final hits = [
    for (final d in detections)
      if (labels.any((l) => _overlaps(d, l))) d,
  ];
  final recovered = [
    for (final l in labels)
      if (detections.any((d) => _overlaps(d, l))) l,
  ];
  final precision = detections.isEmpty ? 0.0 : hits.length / detections.length;
  final recall = labels.isEmpty ? 1.0 : recovered.length / labels.length;
  Duration ttd = Duration.zero;
  if (recovered.isNotEmpty) {
    var sum = 0;
    for (final l in recovered) {
      final first = detections.where((d) => _overlaps(d, l)).map((d) => d.windowStart).reduce((a, b) => a.isBefore(b) ? a : b);
      final delta = first.difference(l.start);
      sum += delta.isNegative ? 0 : delta.inMilliseconds;
    }
    ttd = Duration(milliseconds: (sum / recovered.length).round());
  }
  return BacktestReport(
    precision: precision,
    recall: recall,
    timeToDetect: ttd,
    notes: [
      for (final l in labels) '${l.kind}: ${detections.any((d) => _overlaps(d, l)) ? 'hit' : 'miss'}',
    ],
  );
}

List<Detection> replayRollupWindows(
  List<RollupHour> hours, {
  int minEvents = 100,
  int trafficDropMinEvents = 200,
}) {
  final stamps = {for (final h in hours) h.receiveHour.toUtc()}.toList()..sort();
  final detections = <Detection>[];
  final seen = <String>{};
  for (final at in stamps) {
    final slice = [for (final h in hours) if (!h.receiveHour.toUtc().isAfter(at)) h];
    for (final d in [
      ...detectRateSpikes(slice, now: at, minEvents: minEvents),
      ...detectTrafficDrop(slice, now: at, ingestHealthy: true, expectedFloor: trafficDropMinEvents),
    ]) {
      if (seen.add('${d.detector}|${d.fingerprint}')) detections.add(d);
    }
  }
  return detections;
}

Future<BacktestReport> backtest({
  required List<RollupHour> hours,
  required List<IncidentLabel> labels,
  required List<Detector> detectors,
  String projectId = 'backtest',
  Map<String, dynamic> settings = const {},
}) async {
  final detections = <Detection>[];
  final input = DetectorInput(projectId: projectId, hours: hours, settings: settings);
  for (final d in detectors) {
    detections.addAll(await d.run(input));
  }
  return scoreDetections(detections: detections, labels: labels);
}

Future<void> seedProdIncidentLabels(ScoutDb db, String projectId) async {
  final conn = await db.connect();
  Future<void> put(String kind, DateTime start, DateTime end, String note) => conn.execute(
        Sql.named('''
          INSERT INTO incident_labels (id, project_id, kind, started_at, ended_at, note)
          VALUES (@id, @pid, @kind, @start, @end, @note)
          ON CONFLICT (project_id, kind, started_at) DO NOTHING
        '''),
        parameters: {
          'id': newId(),
          'pid': projectId,
          'kind': kind,
          'start': start,
          'end': end,
          'note': note,
        },
      );
  await put(
    'epa_crash_rise',
    DateTime.utc(2026, 11, 14),
    DateTime.utc(2026, 12, 14),
    'EPA crash-free drop; crashes +355% vs prior 30 d',
  );
  await put(
    'egypt_peak',
    DateTime.utc(2025, 11, 29),
    DateTime.utc(2025, 11, 30),
    'Egypt 11/29 peak 80k events',
  );
}

Future<void> recordDetectionRun(ScoutDb db, {required String projectId, required BacktestReport report}) async {
  final conn = await db.connect();
  await conn.execute(
    Sql.named('''
      INSERT INTO detection_runs (id, project_id, precision, recall, time_to_detect_ms, report)
      VALUES (@id, @pid, @p, @r, @ttd, @report::jsonb)
    '''),
    parameters: {
      'id': newId(),
      'pid': projectId,
      'p': report.precision,
      'r': report.recall,
      'ttd': report.timeToDetect.inMilliseconds,
      'report': jsonEncode({'notes': report.notes, 'text': report.toText()}),
    },
  );
}

Future<List<RollupHour>> loadRollupHours(ScoutDb db, String projectId, {DateTime? from, DateTime? to}) async {
  final conn = await db.connect();
  final rows = await conn.execute(
    Sql.named('''
      SELECT h.receive_hour,
             COALESCE(SUM(h.events), 0)::int,
             COALESCE(SUM(h.errors), 0)::int,
             COALESCE(SUM(h.crashes), 0)::int,
             COALESCE(SUM(h.sessions), 0)::int,
             COALESCE(SUM(h.network_total), 0)::int,
             COALESCE(MAX(r.calls), 0)::int
      FROM rollup_project_hour h
      LEFT JOIN (
        SELECT receive_hour, SUM(calls)::int AS calls
        FROM rollup_route_hour
        WHERE project_id = @pid
          AND (@from::timestamptz IS NULL OR receive_hour >= @from)
          AND (@to::timestamptz IS NULL OR receive_hour < @to)
        GROUP BY receive_hour
      ) r ON r.receive_hour = h.receive_hour
      WHERE h.project_id = @pid
        AND (@from::timestamptz IS NULL OR h.receive_hour >= @from)
        AND (@to::timestamptz IS NULL OR h.receive_hour < @to)
      GROUP BY h.receive_hour
      ORDER BY h.receive_hour
    '''),
    parameters: {'pid': projectId, 'from': from, 'to': to},
  );
  return [
    for (final r in rows)
      RollupHour(
        receiveHour: (r[0] as DateTime).toUtc(),
        events: r[1] as int,
        errors: r[2] as int,
        crashes: r[3] as int,
        sessions: r[4] as int,
        networkTotal: r[5] as int,
        routeCalls: r[6] as int,
      ),
  ];
}

Future<List<IncidentLabel>> loadIncidentLabels(ScoutDb db, String projectId) async {
  final conn = await db.connect();
  final rows = await conn.execute(
    Sql.named('SELECT kind, started_at, ended_at, note FROM incident_labels WHERE project_id = @pid ORDER BY started_at'),
    parameters: {'pid': projectId},
  );
  return [
    for (final r in rows)
      IncidentLabel(
        kind: r[0] as String,
        start: (r[1] as DateTime).toUtc(),
        end: (r[2] as DateTime).toUtc(),
        note: r[3] as String?,
      ),
  ];
}
