/// Hour-window overview totals from receive/device-hour rollups.
const overviewHourSql = '''
SELECT
  COALESCE(SUM(events), 0)::int,
  COALESCE(SUM(errors), 0)::int,
  COALESCE(SUM(crashes), 0)::int
FROM rollup_project_hour
WHERE project_id = @pid
  AND (@since::timestamptz IS NULL OR device_hour >= date_trunc('hour', @since::timestamptz))
  AND (@until::timestamptz IS NULL OR device_hour < @until::timestamptz)
''';

const statsHourSql = '''
SELECT
  COALESCE(SUM(events), 0)::int,
  COALESCE(SUM(errors), 0)::int,
  COALESCE(SUM(crashes), 0)::int,
  COALESCE(SUM(network_total), 0)::int,
  COALESCE(SUM(sessions), 0)::int
FROM rollup_project_hour
WHERE project_id = @pid
  AND (@since::timestamptz IS NULL OR device_hour >= date_trunc('hour', @since::timestamptz))
  AND (@until::timestamptz IS NULL OR device_hour < @until::timestamptz)
''';

const hourlyTrendSql = '''
SELECT device_hour,
       COALESCE(SUM(events), 0)::int,
       COALESCE(SUM(errors), 0)::int,
       COALESCE(SUM(crashes), 0)::int,
       COALESCE(SUM(network_success), 0)::int
FROM rollup_project_hour
WHERE project_id = @pid
  AND (@since::timestamptz IS NULL OR device_hour >= date_trunc('hour', @since::timestamptz))
  AND (@until::timestamptz IS NULL OR device_hour < @until::timestamptz)
GROUP BY 1 ORDER BY 1
''';

const incidentMinuteSql = '''
SELECT
  COALESCE(SUM(errors), 0)::int,
  COALESCE(SUM(crashes), 0)::int
FROM rollup_project_minute
WHERE project_id = @pid
  AND receive_minute >= now() - (@mins::text || ' minutes')::interval
''';

const windowedMinuteSql = '''
SELECT
  floor(extract(epoch from (now() - receive_minute)) / (@win * 60))::int AS bucket,
  COALESCE(SUM(errors), 0)::int,
  COALESCE(SUM(crashes), 0)::int
FROM rollup_project_minute
WHERE project_id = @pid
  AND receive_minute >= now() - (@total::text || ' minutes')::interval
GROUP BY bucket
''';

({DateTime at, String id})? parseEventCursor(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  final i = raw.indexOf('|');
  if (i <= 0 || i == raw.length - 1) return null;
  final at = DateTime.tryParse(raw.substring(0, i));
  if (at == null) return null;
  return (at: at.toUtc(), id: raw.substring(i + 1));
}

String encodeEventCursor(DateTime at, String id) => '${at.toUtc().toIso8601String()}|$id';

({int? priority, DateTime at, String id})? parseIssueCursor(String? raw, {required bool byPriority}) {
  if (raw == null || raw.isEmpty) return null;
  if (!byPriority) {
    final cur = parseEventCursor(raw);
    return cur == null ? null : (priority: null, at: cur.at, id: cur.id);
  }
  final i = raw.indexOf('|');
  if (i <= 0) return null;
  final priority = int.tryParse(raw.substring(0, i));
  final cur = parseEventCursor(raw.substring(i + 1));
  if (priority == null || cur == null) return null;
  return (priority: priority, at: cur.at, id: cur.id);
}

String encodeIssueCursor({required DateTime at, required String id, int? priority, required bool byPriority}) =>
    byPriority ? '$priority|${encodeEventCursor(at, id)}' : encodeEventCursor(at, id);
