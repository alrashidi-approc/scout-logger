import 'package:postgres/postgres.dart';

import '../db/scout_db.dart';
import '../util/event_filters.dart';

class ScanChunk {
  const ScanChunk({
    required this.from,
    required this.to,
    required this.events,
    required this.skipped,
    this.split = false,
  });

  final DateTime from;
  final DateTime to;
  final List<Map<String, dynamic>> events;
  final bool skipped;
  final bool split;
}

Future<ScanChunk> readEventChunk({
  required ScoutDb db,
  required String projectId,
  required DateTime from,
  required DateTime to,
  bool payloadSplit = true,
  bool screensOnly = false,
}) async {
  try {
    final events = await db.timed('5s', (session) => _load(session, projectId, from, to, payloadSplit, screensOnly));
    return ScanChunk(from: from, to: to, events: events, skipped: false);
  } on PeriodTimeoutException {
    if (to.difference(from) > const Duration(minutes: 15)) {
      final events = <Map<String, dynamic>>[];
      var cursor = from;
      while (cursor.isBefore(to)) {
        final next = cursor.add(const Duration(minutes: 15));
        final end = next.isBefore(to) ? next : to;
        final part = await readEventChunk(
          db: db,
          projectId: projectId,
          from: cursor,
          to: end,
          payloadSplit: payloadSplit,
          screensOnly: screensOnly,
        );
        if (part.skipped) {
          return ScanChunk(from: from, to: to, events: const [], skipped: true, split: true);
        }
        events.addAll(part.events);
        cursor = end;
      }
      return ScanChunk(from: from, to: to, events: events, skipped: false, split: true);
    }
    return ScanChunk(from: from, to: to, events: const [], skipped: true);
  }
}

Future<List<Map<String, dynamic>>> _load(
  Session session,
  String projectId,
  DateTime from,
  DateTime to,
  bool payloadSplit,
  bool screensOnly,
) async {
  final payload = screensOnly
      ? "jsonb_strip_nulls(jsonb_build_object('screen', d.p->'screen', 'screenTrail', d.p->'screenTrail'))"
      : sqlDetectorPayload('d.p');
  final rows = await session.execute(
    Sql.named('''
      SELECT id, type, occurred_at, received_at, session_id, release, platform, country,
             status_code, route, failure_kind, is_error, issue_id, $payload
      FROM events
      CROSS JOIN LATERAL (SELECT ${sqlFullPayload(details: payloadSplit)} AS p OFFSET 0) d
      WHERE project_id = @pid
        AND occurred_at >= @from AND occurred_at < @to
        AND $sqlHideSessionHeartbeat
      ORDER BY occurred_at
    '''),
    parameters: {'pid': projectId, 'from': from.toUtc(), 'to': to.toUtc()},
  );
  return [
    for (final r in rows)
      {
        'id': r[0],
        'type': r[1],
        'occurredAt': (r[2] as DateTime).toUtc().toIso8601String(),
        'receivedAt': (r[3] as DateTime?)?.toUtc().toIso8601String(),
        'sessionId': r[4],
        'release': r[5],
        'platform': r[6],
        'country': r[7],
        'statusCode': r[8],
        'route': r[9],
        'failureKind': r[10],
        'isError': r[11],
        'issueId': r[12],
        'payload': _trimPayload(r[13]),
      },
  ];
}

Map<String, dynamic> _trimPayload(Object? raw) {
  final p = raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
  final out = <String, dynamic>{};
  if (p['screen'] is Map) {
    final s = Map<String, dynamic>.from(p['screen'] as Map);
    out['screen'] = {'currentRoute': s['currentRoute']};
  }
  if (p['screenTrail'] != null) out['screenTrail'] = p['screenTrail'];
  if (p['breadcrumbs'] != null) out['breadcrumbs'] = p['breadcrumbs'];
  if (p['network'] is Map) {
    final n = Map<String, dynamic>.from(p['network'] as Map);
    out['network'] = {
      'method': n['method'],
      'url': n['url'] ?? n['path'],
      'statusCode': n['statusCode'],
      'durationMs': n['durationMs'],
      'hasResponse': n['hasResponse'],
      'failure': n['failure'],
      'slow': n['slow'],
      'errorType': n['errorType'],
      'error': n['error'],
      if (n['response'] is Map)
        'response': {
          'statusCode': (n['response'] as Map)['statusCode'],
          'headers': (n['response'] as Map)['headers'],
          'body': (n['response'] as Map)['body'],
        },
    };
  }
  if (p['action'] != null) out['action'] = p['action'];
  if (p['friction'] != null) out['friction'] = p['friction'];
  if (p['message'] != null) out['message'] = p['message'];
  return out;
}
