import 'dart:convert';
import 'dart:io';

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';

import '../db/scout_db.dart';
import '../retention/partition_manager.dart';
import '../notifications/notification_service.dart';
import '../services/geo_enricher.dart';
import '../services/ingest_crypto.dart';
import '../services/key_cipher.dart';
import '../util/dates.dart';
import '../util/event_filters.dart';
import '../util/event_search_text.dart';
import '../util/event_trend.dart';
import '../util/ids.dart';
import '../util/scrubber.dart';
import '../util/redaction.dart';
import '../util/identity_mode.dart';
import '../util/identity_rollups.dart';
import '../util/ingest_rollups.dart';
import '../util/insights.dart';
import '../util/issue_rules.dart';
import '../util/rollup_batch.dart';
import '../util/route_health.dart';
import '../util/rollup_reads.dart';
import '../util/user_identity.dart';

const _sessionIdleMinutes = 5;

/// Events received: daily_stats is kept after retention. Optional date bounds match [dateParams].
const _sqlEventsReceivedAll = '''
(SELECT COALESCE(SUM(d.events_total), 0)::int FROM daily_stats d WHERE d.project_id = p.id)''';

const _sqlEventsReceivedWindow = '''
(SELECT COALESCE(SUM(d.events_total), 0)::int FROM daily_stats d
  WHERE d.project_id = p.id
    AND (@fromDate::date IS NULL OR d.date >= @fromDate::date)
    AND (@untilDate::date IS NULL OR d.date < @untilDate::date))''';

/// Approximate raw rows still on disk from daily_stats + retention windows.
/// Avoids COUNT(*) over events (multi-second on busy projects). Slightly undercounts
/// issue-linked non-errors kept past routineDays (rare; not in daily_stats.errors).
const _sqlStoredRawEvents = '''
(SELECT COALESCE((
  WITH r AS (
    SELECT
      COALESCE((p.settings->'retention'->>'enabled')::boolean, true) AS en,
      COALESCE((p.settings->'retention'->>'routineDays')::int, 30) AS routine_days,
      COALESCE((p.settings->'retention'->>'errorDays')::int, 90) AS error_days
  ),
  today AS (
    SELECT (timezone('UTC', now()))::date AS d
  )
  SELECT CASE
    WHEN NOT r.en THEN (
      SELECT COALESCE(SUM(d.events_total), 0)::bigint FROM daily_stats d WHERE d.project_id = p.id
    )
    WHEN r.error_days = 0 THEN (
      SELECT COALESCE(SUM(d.events_total), 0)::bigint FROM daily_stats d, today t
      WHERE d.project_id = p.id AND d.date >= t.d - r.routine_days
    ) + (
      SELECT COALESCE(SUM(d.errors), 0)::bigint FROM daily_stats d, today t
      WHERE d.project_id = p.id AND d.date < t.d - r.routine_days
    )
    ELSE (
      SELECT COALESCE(SUM(d.events_total), 0)::bigint FROM daily_stats d, today t
      WHERE d.project_id = p.id AND d.date >= t.d - r.routine_days
    ) + (
      SELECT COALESCE(SUM(d.errors), 0)::bigint FROM daily_stats d, today t
      WHERE d.project_id = p.id
        AND d.date >= t.d - r.error_days
        AND d.date < t.d - r.routine_days
    )
  END
  FROM r
), 0)::int)''';

/// Index seek via events_project_time_nohb — not a full project scan.
const _sqlLastEventAt = '''
(SELECT e.occurred_at FROM events e
 WHERE e.project_id = p.id AND NOT e.is_heartbeat
 ORDER BY e.occurred_at DESC
 LIMIT 1)''';

/// Production-like release current at resolve time.
const _sqlResolvedInRelease = '''
(SELECT release FROM releases
 WHERE project_id = issues.project_id AND lower(environment) IN ('production', 'prod', 'release')
 GROUP BY release ORDER BY MIN(first_seen_at) DESC LIMIT 1)''';

/// Monitor counts skip ignored and expected issues; expected network is already not [is_error].
const _sqlMonitorIssueOk = '''
(e.issue_id IS NULL OR NOT EXISTS (
  SELECT 1 FROM issues i
  WHERE i.id = e.issue_id
    AND (i.status = 'ignored' OR 'expected' = ANY(i.priority_reasons))
))''';

/// Signal view: drop noise, device loops, expected, and ignored issues.
const sqlSignalIssue = '''
status <> 'ignored'
AND noise_reason IS NULL
AND NOT ('expected' = ANY(COALESCE(priority_reasons, '{}')))
''';

const sqlKnownIssue = '''
status = 'ignored'
OR noise_reason IS NOT NULL
OR 'expected' = ANY(COALESCE(priority_reasons, '{}'))
''';

String _readableCanon(Object? v) {
  if (v is Map) {
    final keys = v.keys.map((k) => '$k').toList()..sort();
    return '{${[
      for (final k in keys) '$k:${_readableCanon(v[k])}'
    ].join(',')}}';
  }
  if (v is List) return '[${[for (final e in v) _readableCanon(e)].join(',')}]';
  return '$v';
}

/// True when [eventRelease] is a lower dotted version than [current].
bool releaseOlderThan(String? eventRelease, String? current) {
  if (eventRelease == null ||
      current == null ||
      eventRelease.isEmpty ||
      current.isEmpty ||
      eventRelease == current) {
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

/// [needle] is already lowercased. Empty when [text] does not contain it.
String _jsonSearchSnippet(String text, String needle) {
  if (text.isEmpty || needle.isEmpty) return '';
  final i = text.toLowerCase().indexOf(needle);
  if (i < 0) return '';
  final start = i > 48 ? i - 48 : 0;
  final end = i + needle.length + 48;
  final clipEnd = end < text.length ? end : text.length;
  final prefix = start > 0 ? '…' : '';
  final suffix = clipEnd < text.length ? '…' : '';
  return '$prefix${text.substring(start, clipEnd)}$suffix';
}

bool _qualifiesForIssue(String type, Map<String, dynamic> payload) {
  final level = (payload['level']?.toString() ?? '').toLowerCase();
  if (level == 'info' || level == 'success') return false;
  if (type == 'error' || type == 'crash') return true;
  if (type != 'network') return false;
  final network = payload['network'];
  if (network is Map) {
    final n = Map<String, dynamic>.from(network);
    final readable = _asMap(n['readable']);
    if (isExpectedOrNonOperationalNetwork(readable) ||
        readable['issueWorthy'] == false) {
      return false;
    }
    final fault =
        NetworkFaultInfo.fromJson(readable['fault']) ?? classifyNetworkFault(n);
    if (!fault.issueWorthy || !fault.operationalError) return false;
    final err = network['error'];
    if (err != null && err.toString().isNotEmpty) return true;
    final code = int.tryParse('${network['statusCode'] ?? ''}');
    if (code != null) return code >= 400;
  }
  return level == 'error' || level == 'warning';
}

Map<String, dynamic> _asMap(dynamic v) =>
    v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

/// The project's releases in production-like environments, newest first (`release`, `first_seen_at`).
const _latestReleaseSql = '''
  SELECT release, MIN(first_seen_at) AS since FROM releases
  WHERE project_id = @pid AND lower(environment) IN ('production', 'prod', 'release')
  GROUP BY release ORDER BY since DESC''';

/// Event columns checked for a dominant value (I15 suspects / issue insights correlations).
const _suspectColumns = [
  ('app_version', 'App version'),
  ('platform', 'Platform'),
  ('country', 'Country'),
  ('environment', 'Environment'),
];

/// A value is a suspect when at least this share of the issue's error events carry it.
const _suspectShare = 0.6;

/// Leading issue columns read by [ScoutStore._issueSummaryFromRow] (keep the order).
const _issueCols =
    'id, fingerprint, type, title, status, event_count, affected_users, first_seen_at, last_seen_at, top_country, '
    'priority, priority_reasons, spike, spike_at, noise_reason, first_release, summary, likely_cause, '
    'culprit, auto_status_reason, auto_status_at, suspects, regressed_at';
final _n = _issueCols.split(',').length;

String _issueSelect([String alias = '']) {
  final p = alias.isEmpty ? '' : '$alias.';
  final id = alias.isEmpty ? 'issues.id' : '$alias.id';
  return '${p}id, ${p}fingerprint, ${p}type, ${p}title, ${p}status, '
      'GREATEST(${p}event_count, COALESCE((SELECT SUM(r.events)::int FROM rollup_issue_hour r WHERE r.issue_id = $id), 0)), '
      'GREATEST(${p}affected_users, COALESCE((SELECT COUNT(DISTINCT e.user_id) FILTER (WHERE ${identifiedUserSql(alias: 'e')})::int FROM events e WHERE e.issue_id = $id), 0)), '
      '${p}first_seen_at, ${p}last_seen_at, ${p}top_country, ${p}priority, ${p}priority_reasons, ${p}spike, ${p}spike_at, '
      '${p}noise_reason, ${p}first_release, ${p}summary, ${p}likely_cause, ${p}culprit, ${p}auto_status_reason, '
      '${p}auto_status_at, ${p}suspects, ${p}regressed_at';
}

List<String>? _normalizedEnvFilter(List<String>? environments) {
  if (environments == null ||
      environments.isEmpty ||
      environments.contains('*')) return null;
  final envs = environments
      .map((e) => e.trim().toLowerCase())
      .where((e) => e.isNotEmpty)
      .toSet()
      .toList();
  return envs.isEmpty ? null : envs;
}

/// Result of grouping an event into an issue.
/// One fingerprint's events within an ingest batch, upserted as a single issue row.
class _IssueEvents {
  /// [payload] is the batch's first event for this issue.
  _IssueEvents(this.type, this.firstSeenAt, Map<String, dynamic> payload,
      {List<String>? inAppPackages})
      : firstRelease = releaseFromPayload(payload),
        v1Fingerprint =
            type == 'network' ? null : legacyFingerprint(type, payload),
        v2Fp = type == 'network' ? null : v2Fingerprint(type, payload),
        culprit = type == 'network'
            ? _nonEmpty(networkRoute(payload))
            : culpritPath(stackFromPayload(payload),
                inAppPackages: inAppPackages),
        groupHint = type == 'network' ? null : issueGroupHint(payload);

  final String type;
  final DateTime firstSeenAt;
  final String? firstRelease;

  /// Top in-app frame file, or the normalized route for network issues.
  final String? culprit;
  final String? groupHint;

  static String? _nonEmpty(String s) => s.isEmpty ? null : s;

  /// Locates the v1 / v2 predecessor issue on insert.
  final String? v1Fingerprint;
  final String? v2Fp;
  late DateTime lastSeenAt = firstSeenAt;
  String? lastRelease;
  var count = 0;
  var title = '';
  var titleRank = 0;
  ({String summary, String? likelyCause})? brief;
  String? country;

  /// Identified users in this batch ([isIdentifiedAppUser]).
  final users = <String>{};

  /// Releases seen in this batch (used to ignore older-release regressions).
  final releases = <String>{};

  void add(
      String title,
      int titleRank,
      ({String summary, String? likelyCause})? brief,
      DateTime at,
      String? country,
      String? identifiedUser,
      {String? release}) {
    count++;
    if (at.isAfter(lastSeenAt)) lastSeenAt = at;
    if (title.isNotEmpty && titleRank >= this.titleRank) {
      this.title = title;
      this.titleRank = titleRank;
      if (brief != null) this.brief = brief;
    }
    this.country ??= country;
    if (identifiedUser != null) users.add(identifiedUser);
    if (release != null && release.isNotEmpty) {
      releases.add(release);
      if (lastRelease == null || !at.isBefore(lastSeenAt))
        lastRelease = release;
    }
  }
}

/// Writes collected by [ScoutStore._ingestOne], applied once per batch.
class _IngestBatch {
  final issues = <String, _IssueEvents>{};
  final events = <({
    String? fingerprint,
    Map<String, Object?> params,
    Future<void> Function(
        String? issueId, String? alertIssueId, bool regression)? notify,
  })>[];
  final rollups = RollupBatch();
}

class IssueUpsert {
  const IssueUpsert(
      {required this.id,
      required this.muted,
      required this.regression,
      this.predecessorId});

  /// v1 issue this v2 issue replaced — alerts keep deduplicating on its id.
  final String? predecessorId;

  /// Issue is muted (status `ignored`) — suppress notifications.
  final bool muted;

  /// Resolved issue reopened by this event — a regression worth alerting on.
  final bool regression;
  final String id;
}

Map<String, dynamic> _payloadWithNetworkReadable(
  Map<String, dynamic> payload,
  String type, {
  Map<int, NetworkFaultClass>? faultOverrides,
  List<ExpectedNetworkResponse>? expectedResponses,
}) {
  if (type != 'network' || payload['network'] is! Map) return payload;
  final network = Map<String, dynamic>.from(payload['network'] as Map);
  final device = payload['device'] is Map
      ? Map<String, dynamic>.from(payload['device'] as Map)
      : const <String, dynamic>{};
  network['deviceOnline'] ??= device['isOnline'];
  network['deviceConnectivity'] ??= device['connectivity'];
  network['readable'] = networkReadableFrom(
    network,
    faultOverrides: faultOverrides,
    expectedResponses: expectedResponses,
  );
  return {...payload, 'network': network};
}

class ScoutStore {
  ScoutStore(
    this.db, {
    KeyCipher? cipher,
    NotificationService? notifications,
    this.rollupReads = true,
    this.ingestV2 = true,
    this.payloadSplit = true,
    this.eventsPartitions = true,
    this.uptimeProbeDays = 30,
    this.notificationDeliveryDays = 90,
    this.healthCheckRunDays = 90,
    this.dashboardLogDays = 30,
    this.identityDailyStatsDays = 0,
  })  : _cipher = cipher,
        _notifications = notifications;

  final ScoutDb db;
  final bool rollupReads;
  final bool ingestV2;
  final bool payloadSplit;
  final bool eventsPartitions;
  final int uptimeProbeDays;
  final int notificationDeliveryDays;
  final int healthCheckRunDays;
  final int dashboardLogDays;
  final int identityDailyStatsDays;

  String _payload([String alias = '']) =>
      sqlFullPayload(alias: alias, details: payloadSplit);

  static const jobLockKeys = {
    'search-text': 842150451,
    'retention': 842150452,
    'issue-signals': 842150453,
    'friction': 842150454,
    'session-sweep': 842150455,
    'issue-counters': 842150456,
    'monitor': 842150457,
    'uptime': 842150458,
    'detection-shadow': 842150459,
    'pattern-capabilities': 842150460,
    'onboarding-scan': 842150461,
    'alerts': 842150462,
  };

  static int jobLockKey(String name) => jobLockKeys[name]!;

  /// Runs [body] only when this process wins the job's advisory lock.
  Future<T?> withJobLock<T>(String name, Future<T> Function() body) async {
    final conn = await Connection.open(
      db.endpoint,
      settings: const ConnectionSettings(sslMode: SslMode.disable),
    );
    try {
      final key = jobLockKey(name);
      final got = await conn.execute('SELECT pg_try_advisory_lock($key)');
      if (got.first[0] != true) return null;
      try {
        return await body();
      } finally {
        try {
          await conn.execute('SELECT pg_advisory_unlock($key)');
        } on ConnectionClosedException {
          // Closing the session already released the lock.
        }
      }
    } finally {
      await conn.close();
    }
  }

  /// Applies rollup deltas onto `issues` counters. Safe to run every 30s.
  Future<int> mergeIssueCounters() async {
    for (var attempt = 1;; attempt++) {
      try {
        return await db.pool.runTx(_mergeIssueCounters);
      } on ServerException catch (e) {
        if (e.code != '40P01' || attempt == 3) rethrow;
      }
    }
  }

  Future<int> _mergeIssueCounters(Session conn) async {
    // Lock dirty issue rows in fingerprint order so this cannot deadlock ingest.
    await conn.execute('''
      SELECT i.id
      FROM issues i
      LEFT JOIN (
        SELECT issue_id, SUM(events)::int AS n
        FROM rollup_issue_hour GROUP BY issue_id
      ) s ON s.issue_id = i.id
      LEFT JOIN (
        SELECT issue_id, COUNT(DISTINCT user_id) FILTER (WHERE ${identifiedUserSql()})::int AS n
        FROM events GROUP BY issue_id
      ) a ON a.issue_id = i.id
      WHERE COALESCE(s.n, 0) > i.rollup_events_applied
         OR COALESCE(a.n, 0) > i.affected_users
      ORDER BY i.fingerprint
      FOR UPDATE OF i
    ''');
    final rows = await conn.execute('''
      UPDATE issues i SET
        event_count = i.event_count + GREATEST(0, COALESCE(x.n, 0) - i.rollup_events_applied),
        rollup_events_applied = GREATEST(i.rollup_events_applied, COALESCE(x.n, 0)),
        affected_users = GREATEST(i.affected_users, COALESCE(x.actors, 0)),
        last_seen_at = GREATEST(i.last_seen_at, COALESCE(x.last_seen, i.last_seen_at))
      FROM (
        SELECT i2.id, s.n, s.last_seen, a.n AS actors
        FROM issues i2
        LEFT JOIN (
          SELECT issue_id, SUM(events)::int AS n, MAX(receive_hour) AS last_seen
          FROM rollup_issue_hour GROUP BY issue_id
        ) s ON s.issue_id = i2.id
        LEFT JOIN (
          SELECT issue_id, COUNT(DISTINCT user_id) FILTER (WHERE ${identifiedUserSql()})::int AS n
          FROM events GROUP BY issue_id
        ) a ON a.issue_id = i2.id
      ) x
      WHERE i.id = x.id
        AND (
          COALESCE(x.n, 0) > i.rollup_events_applied
          OR COALESCE(x.actors, 0) > i.affected_users
        )
      RETURNING i.id
    ''');
    return rows.length;
  }

  final KeyCipher? _cipher;
  final NotificationService? _notifications;
  final _sessionsSweptAt = <String, DateTime>{};

  /// The latest batch's background notification sends (awaited by tests).
  Future<void> lastNotifications = Future.value();

  /// Background expected-network reclassify runs (awaited by tests).
  Future<void> lastReclassify = Future.value();

  /// Successful device network calls to [host] received in the last hour.
  Future<int> recentNetworkSuccesses(String projectId, String host) async {
    final h = host.trim().toLowerCase();
    if (h.isEmpty) return 0;
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('''
        SELECT count(*)::int
        FROM events
        WHERE project_id = @pid
          AND type = 'network'
          AND created_at >= now() - interval '1 hour'
          AND is_success IS TRUE
          AND (
            lower(coalesce(${_payload()}->'network'->>'url', '')) LIKE 'https://' || @host || '/%'
            OR lower(coalesce(${_payload()}->'network'->>'url', '')) LIKE 'http://' || @host || '/%'
            OR lower(coalesce(${_payload()}->'network'->>'url', '')) = 'https://' || @host
            OR lower(coalesce(${_payload()}->'network'->>'url', '')) = 'http://' || @host
            OR lower(coalesce(${_payload()}->'network'->>'url', '')) LIKE 'https://' || @host || ':%'
            OR lower(coalesce(${_payload()}->'network'->>'url', '')) LIKE 'http://' || @host || ':%'
          )
      '''),
      parameters: {'pid': projectId, 'host': h},
    );
    return rows.first[0] as int;
  }

  /// Employee calls to [host] in the last [kUptimeDeviceWindowMinutes].
  ///
  /// Successes include stored 2xx/3xx plus route-hour rollup successes, so
  /// `errorsAndSlow` projects are not treated as silent outages. Server fails
  /// are 5XX or operational no-response; 4XX and expected rules are ignored.
  Future<UptimeDeviceSnapshot> recentHostDeviceHealth(
      String projectId, String host) async {
    final h = host.trim().toLowerCase();
    if (h.isEmpty) return const UptimeDeviceSnapshot();
    final conn = await db.connect();
    final payload = _payload();
    final code = '''
      COALESCE(
        status_code,
        CASE
          WHEN ($payload->'network'->>'statusCode') ~ '^[0-9]{1,9}\$'
          THEN ($payload->'network'->>'statusCode')::int
        END
      )
    ''';
    final hostMatch = '''
      (
        lower(coalesce($payload->'network'->>'url', '')) LIKE 'https://' || @host || '/%'
        OR lower(coalesce($payload->'network'->>'url', '')) LIKE 'http://' || @host || '/%'
        OR lower(coalesce($payload->'network'->>'url', '')) = 'https://' || @host
        OR lower(coalesce($payload->'network'->>'url', '')) = 'http://' || @host
        OR lower(coalesce($payload->'network'->>'url', '')) LIKE 'https://' || @host || ':%'
        OR lower(coalesce($payload->'network'->>'url', '')) LIKE 'http://' || @host || ':%'
      )
    ''';
    final rows = await conn.execute(
      Sql.named('''
        SELECT
          count(*) FILTER (WHERE is_success IS TRUE)::int,
          count(*) FILTER (
            WHERE is_error IS TRUE
              AND (
                $code >= 500
                OR (
                  $code IS NULL
                  AND lower(coalesce($payload->'network'->>'hasResponse', 'false')) <> 'true'
                )
              )
          )::int,
          count(DISTINCT coalesce(nullif(install_id, ''), id)) FILTER (
            WHERE is_error IS TRUE
              AND (
                $code >= 500
                OR (
                  $code IS NULL
                  AND lower(coalesce($payload->'network'->>'hasResponse', 'false')) <> 'true'
                )
              )
          )::int
        FROM events
        WHERE project_id = @pid
          AND type = 'network'
          AND created_at >= now() - (@mins::int * interval '1 minute')
          AND $hostMatch
      '''),
      parameters: {
        'pid': projectId,
        'host': h,
        'mins': kUptimeDeviceWindowMinutes,
      },
    );
    var successes = rows.first[0] as int;
    if (successes == 0) {
      final rolled = await conn.execute(
        Sql.named('''
          SELECT COALESCE(SUM(success), 0)::int
          FROM rollup_route_hour
          WHERE project_id = @pid
            AND receive_hour >= date_trunc('hour', now() - interval '1 hour')
        '''),
        parameters: {'pid': projectId},
      );
      successes = rolled.first[0] as int;
    }
    return UptimeDeviceSnapshot(
      successes: successes,
      serverFails: rows.first[1] as int,
      failDevices: rows.first[2] as int,
    );
  }

  final _reclassifyAgain = <String, bool>{};

  Future<Map<String, dynamic>?> findProjectByIngestKey(String rawKey) async {
    final conn = await db.connect();
    final hash = hashIngestKey(rawKey);
    final rows = await conn.execute(
      Sql.named('''
        SELECT p.id, p.name, p.slug, k.id AS key_id
        FROM ingest_keys k
        JOIN projects p ON p.id = k.project_id
        WHERE k.key_hash = @hash AND k.revoked_at IS NULL
        LIMIT 1
      '''),
      parameters: {'hash': hash},
    );
    if (rows.isEmpty) return null;
    final r = rows.first;
    return {
      'projectId': r[0] as String,
      'name': r[1] as String,
      'slug': r[2] as String,
      'keyId': r[3] as String,
    };
  }

  Future<Map<String, dynamic>> createProject({
    required String name,
    required String publicUrl,
  }) async {
    final conn = await db.connect();
    final id = newId();
    final slug = slugify(name);
    final rawKey = generateIngestKey();
    final keyId = newId();
    final ciphertext = _cipher?.encrypt(rawKey);

    await conn.execute(
      Sql.named(
          'INSERT INTO projects (id, name, slug) VALUES (@id, @name, @slug)'),
      parameters: {
        'id': id,
        'name': name,
        'slug': slug.isEmpty ? id.substring(0, 8) : slug
      },
    );
    await conn.execute(
      Sql.named('''
        INSERT INTO ingest_keys (id, project_id, key_hash, label, key_ciphertext)
        VALUES (@kid, @pid, @hash, @label, @cipher)
      '''),
      parameters: {
        'kid': keyId,
        'pid': id,
        'hash': hashIngestKey(rawKey),
        'label': 'default',
        'cipher': ciphertext,
      },
    );
    await conn.execute(
      Sql.named("UPDATE projects SET settings = @s::jsonb WHERE id = @id"),
      parameters: {
        'id': id,
        's': jsonEncode({
          'sdk': ProjectSdkConfig.privacyDefaults().resolved().toJson(),
          'identityMode': 'hashed',
        }),
      },
    );

    return {
      'id': id,
      'name': name,
      'slug': slug,
      'dsn': buildDsn(publicUrl: publicUrl, projectId: id, rawKey: rawKey),
      'ingestKey': rawKey,
      'createdAt': DateTime.now().toUtc().toIso8601String(),
    };
  }

  Future<List<Map<String, dynamic>>> listProjects(
      {String? userId, bool admin = false, TimeWindow? window}) async {
    final conn = await db.connect();
    final dated =
        window != null && (window.since != null || window.until != null);
    final received = dated ? _sqlEventsReceivedWindow : _sqlEventsReceivedAll;
    final dp = dated ? dateParams(window) : const <String, dynamic>{};
    final Result rows;
    if (admin) {
      rows = await conn.execute(
        Sql.named('''
        SELECT p.id, p.name, p.slug, p.created_at,
               $received,
               $_sqlStoredRawEvents,
               (SELECT COUNT(*)::int FROM issues i WHERE i.project_id = p.id),
               $_sqlLastEventAt,
               p.settings,
               NULL::text
        FROM projects p
        ORDER BY p.created_at DESC
      '''),
        parameters: dp,
      );
    } else if (userId != null) {
      rows = await conn.execute(
        Sql.named('''
        SELECT p.id, p.name, p.slug, p.created_at,
               $received,
               $_sqlStoredRawEvents,
               (SELECT COUNT(*)::int FROM issues i WHERE i.project_id = p.id),
               $_sqlLastEventAt,
               p.settings,
               m.role
        FROM projects p
        INNER JOIN project_memberships m ON m.project_id = p.id AND m.user_id = @uid
        ORDER BY p.created_at DESC
      '''),
        parameters: {'uid': userId, ...dp},
      );
    } else {
      return [];
    }
    return rows.map(_projectRow).toList();
  }

  Map<String, dynamic> _projectRow(ResultRow r) {
    final settings = r[8] is Map
        ? Map<String, dynamic>.from(r[8] as Map)
        : <String, dynamic>{};
    final retention = retentionFromSettings(settings);
    return {
      'id': r[0],
      'name': r[1],
      'slug': r[2],
      'createdAt': (r[3] as DateTime).toUtc().toIso8601String(),
      'eventCount': r[4],
      'storedEventCount': r[5],
      'issueCount': r[6],
      'lastEventAt':
          r[7] != null ? (r[7] as DateTime).toUtc().toIso8601String() : null,
      'retentionRoutineDays': retention.routineDays,
      'retentionErrorDays': retention.errorDays,
      if (r.length > 9 && r[9] != null) 'role': r[9],
    };
  }

  Future<Map<String, dynamic>?> getProjectCredentials(String projectId,
      {required String publicUrl}) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('''
        SELECT key_ciphertext FROM ingest_keys
        WHERE project_id = @pid AND revoked_at IS NULL
        ORDER BY created_at ASC LIMIT 1
      '''),
      parameters: {'pid': projectId},
    );
    if (rows.isEmpty) return null;
    final rawKey = _cipher?.decrypt(rows.first[0] as String?);
    if (rawKey == null)
      return {
        'available': false,
        'message':
            'Credentials unavailable for legacy keys. Create a new project or contact admin.'
      };
    return {
      'available': true,
      'ingestKey': rawKey,
      'dsn':
          buildDsn(publicUrl: publicUrl, projectId: projectId, rawKey: rawKey),
    };
  }

  Future<bool> projectExists(String projectId) async {
    final conn = await db.connect();
    final rows = await conn.execute(
        Sql.named('SELECT 1 FROM projects WHERE id = @id'),
        parameters: {'id': projectId});
    return rows.isNotEmpty;
  }

  Future<Map<String, dynamic>?> fetchProjectById(String projectId) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('''
        SELECT p.id, p.name, p.slug, p.created_at,
               $_sqlEventsReceivedAll,
               $_sqlStoredRawEvents,
               (SELECT COUNT(*)::int FROM issues i WHERE i.project_id = p.id),
               $_sqlLastEventAt,
               p.settings
        FROM projects p WHERE p.id = @id
      '''),
      parameters: {'id': projectId},
    );
    if (rows.isEmpty) return null;
    return _projectRow(rows.first);
  }

  Future<Map<String, dynamic>?> getProject(String projectId,
      {String? userId, bool admin = false}) async {
    if (admin) return fetchProjectById(projectId);
    if (userId != null) {
      for (final p in await listProjects(userId: userId)) {
        if (p['id'] == projectId) return p;
      }
      return null;
    }
    return fetchProjectById(projectId);
  }

  Future<bool> deleteProject(String projectId) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('DELETE FROM projects WHERE id = @id RETURNING id'),
      parameters: {'id': projectId},
    );
    return rows.isNotEmpty;
  }

  /// Delete ingest data in [window] — events, sessions, daily stats, and derived rows.
  Future<Map<String, int>> purgeProjectData(String projectId,
      {required TimeWindow window}) async {
    if (window.since == null)
      throw ArgumentError('purge window requires since');
    final tp = timeParams(window);
    final fromDate = window.since!.substring(0, 10);
    final untilDate = trendUntilDate(window);

    return db.pool.runTx((conn) async {
      await conn.execute("SET LOCAL statement_timeout = '5min'");
      final events = await conn.execute(
        Sql.named('''
          DELETE FROM events
          WHERE project_id = @pid
            AND occurred_at >= @since::timestamptz
            AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
        '''),
        parameters: {'pid': projectId, ...tp},
      );

      final sessions = await conn.execute(
        Sql.named('''
          DELETE FROM app_sessions
          WHERE project_id = @pid
            AND started_at >= @since::timestamptz
            AND (@until::timestamptz IS NULL OR started_at < @until::timestamptz)
        '''),
        parameters: {'pid': projectId, ...tp},
      );

      final stats = await conn.execute(
        Sql.named('''
          DELETE FROM daily_stats
          WHERE project_id = @pid
            AND date >= @fromDate::date
            AND (@untilDate::date IS NULL OR date < @untilDate::date)
        '''),
        parameters: {
          'pid': projectId,
          'fromDate': fromDate,
          'untilDate': untilDate
        },
      );

      await conn.execute(
        Sql.named('''
          DELETE FROM user_daily_stats
          WHERE project_id = @pid
            AND date >= @fromDate::date
            AND (@untilDate::date IS NULL OR date < @untilDate::date)
        '''),
        parameters: {
          'pid': projectId,
          'fromDate': fromDate,
          'untilDate': untilDate
        },
      );

      await conn.execute(
        Sql.named('''
          DELETE FROM device_daily_stats
          WHERE project_id = @pid
            AND date >= @fromDate::date
            AND (@untilDate::date IS NULL OR date < @untilDate::date)
        '''),
        parameters: {
          'pid': projectId,
          'fromDate': fromDate,
          'untilDate': untilDate
        },
      );

      final issues = await conn.execute(
        Sql.named('''
          DELETE FROM issues i
          WHERE i.project_id = @pid
            AND NOT EXISTS (SELECT 1 FROM events e WHERE e.issue_id = i.id)
        '''),
        parameters: {'pid': projectId},
      );

      await conn.execute(
        Sql.named('''
          UPDATE issues i SET
            event_count = s.cnt,
            first_seen_at = s.first_at,
            last_seen_at = s.last_at,
            affected_users = s.users
          FROM (
            SELECT issue_id,
                   COUNT(*)::int AS cnt,
                   MIN(occurred_at) AS first_at,
                   MAX(occurred_at) AS last_at,
                   COUNT(DISTINCT user_id) FILTER (WHERE user_id IS NOT NULL)::int AS users
            FROM events
            WHERE project_id = @pid AND issue_id IS NOT NULL
            GROUP BY issue_id
          ) s
          WHERE i.id = s.issue_id AND i.project_id = @pid
        '''),
        parameters: {'pid': projectId},
      );

      final users = await conn.execute(
        Sql.named('''
          DELETE FROM user_first_seen ufs
          WHERE ufs.project_id = @pid
            AND NOT EXISTS (
              SELECT 1 FROM events e
              WHERE e.project_id = @pid AND e.user_id = ufs.user_id
            )
        '''),
        parameters: {'pid': projectId},
      );

      await conn.execute(
        Sql.named('''
          DELETE FROM user_stats us
          WHERE us.project_id = @pid
            AND NOT EXISTS (
              SELECT 1 FROM events e
              WHERE e.project_id = @pid AND e.user_id = us.user_id
            )
        '''),
        parameters: {'pid': projectId},
      );

      await conn.execute(
        Sql.named('''
          DELETE FROM device_stats ds
          WHERE ds.project_id = @pid
            AND NOT EXISTS (
              SELECT 1 FROM events e
              WHERE e.project_id = @pid AND e.install_id = ds.install_id
            )
        '''),
        parameters: {'pid': projectId},
      );

      await conn.execute(
        Sql.named('''
          DELETE FROM user_device_links l
          WHERE l.project_id = @pid
            AND NOT EXISTS (
              SELECT 1 FROM events e
              WHERE e.project_id = @pid AND e.user_id = l.user_id AND e.install_id = l.install_id
            )
        '''),
        parameters: {'pid': projectId},
      );

      final releases = await conn.execute(
        Sql.named('''
          DELETE FROM releases r
          WHERE r.project_id = @pid
            AND NOT EXISTS (
              SELECT 1 FROM events e
              WHERE e.project_id = @pid
                AND e.release = r.release
                AND COALESCE(e.environment, 'production') = r.environment
            )
        '''),
        parameters: {'pid': projectId},
      );

      await conn.execute(
        Sql.named('''
          UPDATE releases r SET
            event_count = s.cnt,
            crash_count = s.crashes,
            first_seen_at = s.first_at,
            last_seen_at = s.last_at
          FROM (
            SELECT release,
                   COALESCE(environment, 'production') AS env,
                   COUNT(*)::int AS cnt,
                   COUNT(*) FILTER (WHERE type = 'crash')::int AS crashes,
                   MIN(occurred_at) AS first_at,
                   MAX(occurred_at) AS last_at
            FROM events
            WHERE project_id = @pid AND release IS NOT NULL AND $sqlHideSessionHeartbeat
            GROUP BY release, COALESCE(environment, 'production')
          ) s
          WHERE r.project_id = @pid AND r.release = s.release AND r.environment = s.env
        '''),
        parameters: {'pid': projectId},
      );

      return {
        'deletedEvents': events.affectedRows,
        'deletedSessions': sessions.affectedRows,
        'deletedDailyStats': stats.affectedRows,
        'deletedIssues': issues.affectedRows,
        'deletedUserRows': users.affectedRows,
        'deletedReleases': releases.affectedRows,
      };
    });
  }

  Future<Map<String, List<String>>> eventFilterFacets(
    String projectId, {
    TimeWindow? window,
    String? environment,
    String? appVersion,
    String? deviceName,
  }) async {
    return db.timed(
        '3s',
        (conn) => _eventFilterFacets(conn, projectId,
            window: window,
            environment: environment,
            appVersion: appVersion,
            deviceName: deviceName));
  }

  Future<Map<String, List<String>>> _eventFilterFacets(
    Session conn,
    String projectId, {
    TimeWindow? window,
    String? environment,
    String? appVersion,
    String? deviceName,
  }) async {
    final w = window ?? TimeWindow.lastDays(30);
    final time = timeParams(w);
    final env = environment?.trim();
    final ver = appVersion?.trim();
    final device = deviceName?.trim();
    final envVal = (env != null && env.isNotEmpty) ? env : null;
    final verVal = (ver != null && ver.isNotEmpty) ? ver : null;
    final deviceVal = (device != null && device.isNotEmpty) ? device : null;

    if (rollupReads) {
      final dp = dateParams(w);
      Future<List<String>> facet(String name,
          {int limit = 50, bool desc = false}) async {
        final rows = await conn.execute(
          Sql.named('''
            SELECT DISTINCT value FROM facet_values_day
            WHERE project_id = @pid AND facet = @facet
              AND (@fromDate::date IS NULL OR date >= @fromDate::date)
              AND (@untilDate::date IS NULL OR date < @untilDate::date)
            ORDER BY 1 ${desc ? 'DESC' : 'ASC'}
            LIMIT @lim
          '''),
          parameters: {'pid': projectId, 'facet': name, 'lim': limit, ...dp},
        );
        return [for (final r in rows) r[0] as String];
      }

      return {
        'environments': await facet('environment', limit: 30),
        'appVersions': await facet('app_version', desc: true),
        'deviceNames': await facet('device_name'),
      };
    }

    // Prefer identity rollups — DISTINCT on events for 30d was 20s+ on busy projects.
    final envRows = await conn.execute(
      Sql.named('''
        SELECT DISTINCT environment FROM (
          SELECT NULLIF(TRIM(environment), '') AS environment
          FROM user_stats
          WHERE project_id = @pid
            AND (@since::timestamptz IS NULL OR last_seen_at >= @since::timestamptz)
            AND (@until::timestamptz IS NULL OR last_seen_at < @until::timestamptz)
            AND (@ver::text IS NULL OR app_version = @ver::text)
            AND (@device::text IS NULL OR device_name = @device::text)
          UNION
          SELECT NULLIF(TRIM(environment), '')
          FROM device_stats
          WHERE project_id = @pid
            AND (@since::timestamptz IS NULL OR last_seen_at >= @since::timestamptz)
            AND (@until::timestamptz IS NULL OR last_seen_at < @until::timestamptz)
            AND (@ver::text IS NULL OR app_version = @ver::text)
            AND (@device::text IS NULL OR device_name = @device::text)
          UNION
          SELECT NULLIF(TRIM(environment), '')
          FROM releases
          WHERE project_id = @pid
        ) t
        WHERE environment IS NOT NULL AND environment <> ''
        ORDER BY 1
      '''),
      parameters: {
        'pid': projectId,
        'ver': verVal,
        'device': deviceVal,
        ...time
      },
    );
    final verRows = await conn.execute(
      Sql.named('''
        SELECT DISTINCT app_version FROM (
          SELECT NULLIF(TRIM(app_version), '') AS app_version
          FROM user_stats
          WHERE project_id = @pid
            AND (@since::timestamptz IS NULL OR last_seen_at >= @since::timestamptz)
            AND (@until::timestamptz IS NULL OR last_seen_at < @until::timestamptz)
            AND (@env::text IS NULL OR environment = @env::text)
            AND (@device::text IS NULL OR device_name = @device::text)
          UNION
          SELECT NULLIF(TRIM(app_version), '')
          FROM device_stats
          WHERE project_id = @pid
            AND (@since::timestamptz IS NULL OR last_seen_at >= @since::timestamptz)
            AND (@until::timestamptz IS NULL OR last_seen_at < @until::timestamptz)
            AND (@env::text IS NULL OR environment = @env::text)
            AND (@device::text IS NULL OR device_name = @device::text)
        ) t
        WHERE app_version IS NOT NULL AND app_version <> ''
        ORDER BY 1 DESC
        LIMIT 50
      '''),
      parameters: {
        'pid': projectId,
        'env': envVal,
        'device': deviceVal,
        ...time
      },
    );
    final deviceRows = await conn.execute(
      Sql.named('''
        SELECT DISTINCT device_name FROM (
          SELECT NULLIF(TRIM(device_name), '') AS device_name
          FROM device_stats
          WHERE project_id = @pid
            AND (@since::timestamptz IS NULL OR last_seen_at >= @since::timestamptz)
            AND (@until::timestamptz IS NULL OR last_seen_at < @until::timestamptz)
            AND (@env::text IS NULL OR environment = @env::text)
            AND (@ver::text IS NULL OR app_version = @ver::text)
          UNION
          SELECT NULLIF(TRIM(device_name), '')
          FROM user_stats
          WHERE project_id = @pid
            AND (@since::timestamptz IS NULL OR last_seen_at >= @since::timestamptz)
            AND (@until::timestamptz IS NULL OR last_seen_at < @until::timestamptz)
            AND (@env::text IS NULL OR environment = @env::text)
            AND (@ver::text IS NULL OR app_version = @ver::text)
        ) t
        WHERE device_name IS NOT NULL AND device_name <> ''
        ORDER BY 1
        LIMIT 50
      '''),
      parameters: {'pid': projectId, 'env': envVal, 'ver': verVal, ...time},
    );

    final environments = envRows.map((r) => r[0] as String).toList();
    final appVersions = verRows.map((r) => r[0] as String).toList();
    final deviceNames = deviceRows.map((r) => r[0] as String).toList();

    // Cold projects without rollups yet: one cheap events fallback (short window).
    if (environments.isEmpty && appVersions.isEmpty && deviceNames.isEmpty) {
      return _eventFilterFacetsFromEvents(
        conn,
        projectId,
        window: TimeWindow.lastDays(w.approximateDays.clamp(1, 7)),
        environment: environment,
        appVersion: appVersion,
        deviceName: deviceName,
      );
    }

    return {
      'environments': environments,
      'appVersions': appVersions,
      'deviceNames': deviceNames,
    };
  }

  Future<Map<String, List<String>>> _eventFilterFacetsFromEvents(
    Session conn,
    String projectId, {
    required TimeWindow window,
    String? environment,
    String? appVersion,
    String? deviceName,
  }) async {
    final time = timeParams(window);
    final timeScope = '''
          AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)''';
    final envRows = await conn.execute(
      Sql.named('''
        SELECT DISTINCT ${sqlEnvironmentExpr()} AS environment
        FROM events WHERE project_id = @pid
          AND $sqlHideSessionHeartbeat
          $timeScope
          ${sqlEventFacetFilters(applyEnvironment: false)}
        ORDER BY 1
        LIMIT 30
      '''),
      parameters: eventFacetParameters(
        projectId: projectId,
        time: time,
        environment: environment,
        appVersion: appVersion,
        deviceName: deviceName,
        applyEnvironment: false,
      ),
    );
    final verRows = await conn.execute(
      Sql.named('''
        SELECT DISTINCT ${sqlAppVersionExpr()} AS app_version
        FROM events
        WHERE project_id = @pid
          AND $sqlHideSessionHeartbeat
          AND ${sqlAppVersionExpr()} IS NOT NULL
          AND ${sqlAppVersionExpr()} <> ''
          $timeScope
          ${sqlEventFacetFilters(applyAppVersion: false)}
        ORDER BY 1 DESC
        LIMIT 50
      '''),
      parameters: eventFacetParameters(
        projectId: projectId,
        time: time,
        environment: environment,
        appVersion: appVersion,
        deviceName: deviceName,
        applyAppVersion: false,
      ),
    );
    final deviceRows = await conn.execute(
      Sql.named('''
        SELECT DISTINCT ${sqlDeviceNameExpr()} AS device_name
        FROM events
        WHERE project_id = @pid
          AND $sqlHideSessionHeartbeat
          AND ${sqlDeviceNameExpr()} IS NOT NULL
          AND ${sqlDeviceNameExpr()} <> ''
          $timeScope
          ${sqlEventFacetFilters(applyDevice: false)}
        ORDER BY 1
        LIMIT 50
      '''),
      parameters: eventFacetParameters(
        projectId: projectId,
        time: time,
        environment: environment,
        appVersion: appVersion,
        deviceName: deviceName,
        applyDevice: false,
      ),
    );
    return {
      'environments': envRows.map((r) => r[0] as String).toList(),
      'appVersions': verRows.map((r) => r[0] as String).toList(),
      'deviceNames': deviceRows.map((r) => r[0] as String).toList(),
    };
  }

  Future<Map<String, dynamic>> ingestBatch({
    required String projectId,
    required String keyId,
    required List<IngestEvent> events,
    required Map<String, dynamic> enrichment,
  }) async {
    final conn = await db.connect();
    // Heartbeats skip stale sessions themselves, so sweeping once a minute is enough.
    if (!ingestV2) {
      final now = DateTime.now();
      if (now.difference(_sessionsSweptAt[projectId] ?? DateTime(0)) >=
          const Duration(seconds: 60)) {
        _sessionsSweptAt[projectId] = now;
        await closeStaleSessions(projectId: projectId, conn: conn);
      }
    }
    final projectRows = await conn.execute(
      Sql.named(
          "SELECT name, settings, COALESCE((settings->>'configVersion')::int, 1) FROM projects WHERE id = @id"),
      parameters: {'id': projectId},
    );
    final projectName = projectRows.firstOrNull?[0] as String? ?? projectId;
    final raw = projectRows.firstOrNull?[1];
    final settings =
        raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
    final configVersion = projectRows.firstOrNull?[2] as int? ?? 1;
    final sdk = _sdkConfig(settings);
    final identityMode = identityModeFromSettings(settings);
    final redactExtraKeys = mergeExtraKeys(settings: settings);
    final faultOverrides = sdk.networkFaultOverrides;
    final expectedResponses = sdk.expectedNetworkRules;
    final inAppPackages = inAppPackagesFromSettings(settings);
    ProjectNotificationConfig? notifConfig;
    PlatformNotificationPolicy? platformPolicy;
    final notifications = _notifications;
    if (notifications != null) {
      final json = settings['notifications'];
      notifConfig = ProjectNotificationConfig.fromJson(
          json is Map ? Map<String, dynamic>.from(json) : null);
      platformPolicy =
          await notifications.platformStore.getNotificationPolicy();
    }
    final known = events.where((e) => isKnownEventType(e.type)).toList();
    // Notifications run only after their events commit.
    final afterCommit = <Future<void> Function()>[];
    Future<void> ingestTx(List<IngestEvent> batch) async {
      for (var attempt = 1;; attempt++) {
        final pending = <Future<void> Function()>[];
        try {
          await db.ingest.runTx((tx) async {
            final writes = _IngestBatch();
            for (final event in batch) {
              await _ingestOne(
                tx,
                projectId: projectId,
                keyId: keyId,
                event: event,
                enrichment: enrichment,
                faultOverrides: faultOverrides,
                expectedResponses: expectedResponses,
                sdkConfig: sdk,
                identityMode: identityMode,
                inAppPackages: inAppPackages,
                notifConfig: notifConfig,
                platformPolicy: platformPolicy,
                redactExtraKeys: redactExtraKeys,
                projectName: projectName,
                batch: writes,
              );
            }
            await _writeBatch(tx, projectId, writes, pending);
          });
          afterCommit.addAll(pending);
          return;
        } on ServerException catch (e) {
          // Concurrent batches can deadlock on shared rollup rows; the rolled-back victim is safe to retry.
          if (e.code != '40P01' || attempt == 3) rethrow;
        }
      }
    }

    var rejected = 0;
    try {
      await ingestTx(known);
    } on ServerException {
      // A poison event aborted the batch: replay one transaction per event and
      // drop data errors — the SDK retries non-2xx batches forever.
      for (final event in known) {
        try {
          await ingestTx([event]);
        } on ServerException catch (e) {
          final code = e.code ?? '';
          if (!code.startsWith('22') && !code.startsWith('23')) rethrow;
          stderr.writeln(
              'ingest: rejected ${event.type} event (project $projectId): ${e.message}');
          rejected++;
        }
      }
    }

    // Sent in the background, in order (dedup relies on it); lost if the process dies first.
    lastNotifications = () async {
      for (final notify in afterCommit) {
        try {
          await notify();
        } catch (e) {
          stderr
              .writeln('ingest: notification failed (project $projectId): $e');
        }
      }
    }();
    return {
      'accepted': known.length - rejected,
      'total': events.length,
      'rejected': rejected,
      'configVersion': configVersion,
    };
  }

  Future<List<ExpectedNetworkResponse>> _expectedNetworkResponses(
      Session conn, String projectId) async {
    final rows = await conn.execute(
      Sql.named('SELECT settings FROM projects WHERE id = @id'),
      parameters: {'id': projectId},
    );
    final raw = rows.firstOrNull?[0];
    return _sdkConfig(raw is Map ? Map<String, dynamic>.from(raw) : const {})
        .expectedNetworkRules;
  }

  ProjectSdkConfig _sdkConfig(Map<String, dynamic> settings) {
    final sdkJson = settings['sdk'];
    return ProjectSdkConfig.fromJson(
        sdkJson is Map ? Map<String, dynamic>.from(sdkJson) : null);
  }

  Future<void> _ingestOne(
    Session conn, {
    required String projectId,
    required String keyId,
    required IngestEvent event,
    required Map<String, dynamic> enrichment,
    Map<int, NetworkFaultClass>? faultOverrides,
    List<ExpectedNetworkResponse>? expectedResponses,
    ProjectSdkConfig? sdkConfig,
    String identityMode = 'hashed',
    List<String>? inAppPackages,
    ProjectNotificationConfig? notifConfig,
    PlatformNotificationPolicy? platformPolicy,
    Set<String> redactExtraKeys = const {},
    required String projectName,
    required _IngestBatch batch,
  }) async {
    final readable = _payloadWithNetworkReadable(
      event.payload,
      event.type,
      faultOverrides: faultOverrides,
      expectedResponses: expectedResponses,
    );
    final sdk = (sdkConfig ?? const ProjectSdkConfig()).resolved();
    var payload = event.type == 'network'
        ? applyNetworkBodyPolicy(
            readable,
            captureFailedBodies: sdk.captureFailedBodies ?? true,
            captureSuccessBodies: sdk.captureSuccessBodies ?? false,
            maxFailedBodyBytes: sdk.maxFailedBodyBytes ?? 2048,
            networkCaptureBodies: sdk.networkCaptureBodies ?? true,
          )
        : readable;
    final type = canonicalIssueEventType(event.type, payload);
    final receivedAt =
        DateTime.tryParse('${enrichment['receivedAt']}')?.toUtc() ??
            DateTime.now().toUtc();
    final deviceAt = DateTime.tryParse(event.timestamp)?.toUtc();
    // Future timestamps mean a fast device clock; past ones may be legit offline queueing.
    final clockAhead = deviceAt != null &&
        deviceAt.difference(receivedAt) > const Duration(minutes: 5);
    final occurredAt = clockAhead ? receivedAt : deviceAt ?? receivedAt;
    var user = payload['user'] is Map
        ? Map<String, dynamic>.from(payload['user'] as Map)
        : <String, dynamic>{};
    final device = payload['device'] is Map
        ? Map<String, dynamic>.from(payload['device'] as Map)
        : <String, dynamic>{};
    var userId = user['id']?.toString() ?? user['userId']?.toString();
    final installId = installIdFromPayload(payload);
    var sessionId = user['sessionId']?.toString() ??
        payload['sessionId']?.toString() ??
        (payload['session'] is Map
            ? (payload['session'] as Map)['id']?.toString()
            : null);
    final release = releaseFromPayload(payload);
    final environment = payload['environment']?.toString() ??
        (payload['release'] is Map
            ? (payload['release'] as Map)['environment']?.toString()
            : null) ??
        'production';
    final platform = device['platform']?.toString();
    final releaseMap = payload['release'] is Map
        ? Map<String, dynamic>.from(payload['release'] as Map)
        : null;
    final appVersion =
        composeAppVersionFromDevice(device, release: releaseMap) ??
            device['appVersion']?.toString() ??
            device['version']?.toString();

    if (type == 'aggregate') {
      queueNetworkAggregates(
        batch.rollups,
        projectId: projectId,
        receivedAt: receivedAt,
        occurredAt: occurredAt,
        payload: payload,
      );
      return;
    }

    if (isSessionHeartbeat(type, payload)) {
      final redacted =
          redactPayload(payload, extraKeys: redactExtraKeys).payload;
      await _trackAppSession(
        conn,
        projectId: projectId,
        userId: userId,
        payload: redacted,
        occurredAt: occurredAt,
      );
      return;
    }

    final ipGeo = GeoLookup.fromJson(enrichment['geo']);
    final resolved = GeoEnricher.resolveForEvent(device: device, ipGeo: ipGeo);
    final country = resolved.geo.country;
    final region = ipGeo.region ?? resolved.geo.region;
    final city = ipGeo.city ?? resolved.geo.city;
    final eventEnrichment = {
      ...enrichment,
      'geo': resolved.toEnrichmentJson(),
      if (clockAhead) 'deviceOccurredAt': deviceAt.toIso8601String(),
    };

    // Idempotency id from pre-redaction payload, then scrub secrets before fingerprint/storage.
    final eventId = ingestEventId(
      clientId: event.id,
      projectId: projectId,
      type: type,
      timestamp: event.timestamp,
      payload: payload,
    );
    if (!await _claimEventId(conn, eventId, receivedAt)) return;

    payload = redactPayload(payload, extraKeys: redactExtraKeys).payload;
    user = payload['user'] is Map
        ? Map<String, dynamic>.from(payload['user'] as Map)
        : <String, dynamic>{};
    userId = user['id']?.toString() ?? user['userId']?.toString();
    sessionId = user['sessionId']?.toString() ??
        payload['sessionId']?.toString() ??
        (payload['session'] is Map
            ? (payload['session'] as Map)['id']?.toString()
            : null);

    final message = payload['message']?.toString() ??
        (type == 'session'
            ? 'session ${payload['action'] ?? ''}'.trim()
            : null);

    String? fingerprint;
    if (groupsIntoIssue(type) && _qualifiesForIssue(type, payload)) {
      fingerprint =
          eventFingerprint(type, payload, inAppPackages: inAppPackages);
      batch.issues
          .putIfAbsent(
            fingerprint,
            () => _IssueEvents(type, occurredAt, payload,
                inAppPackages: inAppPackages),
          )
          .add(
            eventTitle(type, payload),
            titleRank(payload),
            diagnosisBrief(payload),
            occurredAt,
            country,
            isIdentifiedAppUser(userId: userId, installId: installId)
                ? userId
                : null,
            release: release,
          );
    }
    final notifications = _notifications;
    final notifyFingerprint = fingerprint ??
        (type == 'error' || type == 'crash' || type == 'network'
            ? eventFingerprint(type, payload, inAppPackages: inAppPackages)
            : null);
    batch.events.add((
      fingerprint: fingerprint,
      params: {
        'id': eventId,
        'pid': projectId,
        'type': type,
        'at': occurredAt,
        'uid': userId,
        'sid': sessionId,
        'iid_install': installId,
        'rel': release,
        'env': environment,
        'plat': platform,
        'aver': appVersion,
        'country': country,
        'region': region,
        'city': city,
        'msg': message,
        'search': eventSearchText(
          payload,
          message: message,
          userId: userId,
          sessionId: sessionId,
          installId: installId,
          identityMode: identityMode,
        ),
        'payload': jsonEncode(payload),
        'hot': jsonEncode(payloadSplit ? eventSummary(payload) : payload),
        'recv': receivedAt,
        'enrich': jsonEncode({...eventEnrichment, 'ingestKeyId': keyId}),
        'hotEnrich': jsonEncode(payloadSplit
            ? {'geo': eventEnrichment['geo']}
            : {...eventEnrichment, 'ingestKeyId': keyId}),
        'scode': type == 'network' ? networkStatusCode(payload) : null,
        'ctype': type == 'network' ? networkContentType(payload) : null,
        'route': type == 'network'
            ? networkHitRoute(payload)
            : payload['screen'] is Map
                ? (payload['screen'] as Map)['currentRoute']?.toString()
                : null,
        'lvl': payload['level']?.toString(),
        'cat': payload['category']?.toString(),
        'fk': eventFailureKind(payload),
        'ierr': isErrorEvent(type, payload),
        'isucc': isSuccessEvent(type, payload),
        'ihb': isSessionHeartbeat(type, payload),
      },
      notify:
          notifications == null || notifConfig == null || platformPolicy == null
              ? null
              : (String? issueId, String? alertIssueId, bool regression) =>
                  notifications.onEventIngested(
                    projectId: projectId,
                    projectName: projectName,
                    eventId: eventId,
                    issueId: issueId,
                    alertIssueId: alertIssueId,
                    type: type,
                    environment: environment,
                    message: message,
                    payload: payload,
                    fingerprint: notifyFingerprint,
                    regression: regression,
                    notifications: notifConfig,
                    platform: platformPolicy,
                  ),
    ));

    if (type == 'session') {
      await _trackAppSession(
        conn,
        projectId: projectId,
        userId: userId,
        payload: payload,
        occurredAt: occurredAt,
      );
    }

    if (userId != null &&
        isIdentifiedAppUser(userId: userId, installId: installId)) {
      batch.rollups.add(
        '''
          INSERT INTO user_first_seen (project_id, user_id, first_seen_at, first_country)
          VALUES (@pid, @uid, @at, @country)
          ON CONFLICT (project_id, user_id) DO NOTHING
        ''',
        [projectId, userId],
        {'pid': projectId, 'uid': userId, 'at': occurredAt, 'country': country},
        first: {'at', 'country'},
      );
    }

    if (release != null) {
      final isCrash = type == 'crash';
      batch.rollups.add(
        '''
          INSERT INTO releases (project_id, release, environment, first_seen_at, last_seen_at, event_count, crash_count)
          VALUES (@pid, @rel, @env, @first, @last, @n, @crash)
          ON CONFLICT (project_id, release, environment) DO UPDATE SET
            last_seen_at = GREATEST(releases.last_seen_at, EXCLUDED.last_seen_at),
            event_count = releases.event_count + EXCLUDED.event_count,
            crash_count = releases.crash_count + EXCLUDED.crash_count
        ''',
        [projectId, release, environment],
        {
          'pid': projectId,
          'rel': release,
          'env': environment,
          'first': occurredAt,
          'last': occurredAt,
          'n': 1,
          'crash': isCrash ? 1 : 0,
        },
        sum: {'n', 'crash'},
        max: {'last'},
        first: {'first'},
      );
    }

    final day = occurredAt.toIso8601String().substring(0, 10);
    final errFlag = isErrorEvent(type, payload) ? 1 : 0;
    final crashFlag = type == 'crash' ? 1 : 0;
    final networkFlag = type == 'network' ? 1 : 0;
    final networkSuccess =
        type == 'network' && isSuccessEvent(type, payload) ? 1 : 0;
    final networkError =
        type == 'network' && isErrorEvent(type, payload) ? 1 : 0;
    final sessionFlag = type == 'session' ? 1 : 0;
    final spanFlag = type == 'span' ? 1 : 0;
    final logFlag = type == 'log' ? 1 : 0;
    int geo(String bucket) =>
        geoSourceBuckets[bucket]!.contains(resolved.source) ? 1 : 0;
    batch.rollups.add(
      '''
        INSERT INTO daily_stats (
          project_id, date, country, events_total, errors, crashes, unique_users,
          network_total, network_success, network_error, session_total, span_total, log_total,
          geo_locale, geo_ip, geo_profile
        )
        VALUES (@pid, @day::date, @country, @n, @err, @crash, @uu, @net, @nets, @nete, @sess, @span, @log,
                @gloc, @gip, @gprof)
        ON CONFLICT (project_id, date, country) DO UPDATE SET
          events_total = daily_stats.events_total + EXCLUDED.events_total,
          errors = daily_stats.errors + EXCLUDED.errors,
          crashes = daily_stats.crashes + EXCLUDED.crashes,
          network_total = daily_stats.network_total + EXCLUDED.network_total,
          network_success = daily_stats.network_success + EXCLUDED.network_success,
          network_error = daily_stats.network_error + EXCLUDED.network_error,
          session_total = daily_stats.session_total + EXCLUDED.session_total,
          span_total = daily_stats.span_total + EXCLUDED.span_total,
          log_total = daily_stats.log_total + EXCLUDED.log_total,
          geo_locale = daily_stats.geo_locale + EXCLUDED.geo_locale,
          geo_ip = daily_stats.geo_ip + EXCLUDED.geo_ip,
          geo_profile = daily_stats.geo_profile + EXCLUDED.geo_profile
      ''',
      [projectId, day, country ?? ''],
      {
        'pid': projectId,
        'day': day,
        'country': country ?? '',
        'n': 1,
        'err': errFlag,
        'crash': crashFlag,
        'uu': 0,
        'net': networkFlag,
        'nets': networkSuccess,
        'nete': networkError,
        'sess': sessionFlag,
        'span': spanFlag,
        'log': logFlag,
        'gloc': geo('locale'),
        'gip': geo('ip'),
        'gprof': geo('profile'),
      },
      sum: {
        'n',
        'err',
        'crash',
        'net',
        'nets',
        'nete',
        'sess',
        'span',
        'log',
        'gloc',
        'gip',
        'gprof'
      },
    );

    queueProjectRollups(
      batch.rollups,
      projectId: projectId,
      receivedAt: receivedAt,
      occurredAt: occurredAt,
      type: type,
      payload: payload,
      country: country,
      environment: environment,
      appVersion: appVersion,
      deviceName: device['deviceName']?.toString() ??
          device['deviceModel']?.toString() ??
          device['model']?.toString(),
    );

    upsertIdentityRollups(
      batch.rollups,
      projectId: projectId,
      occurredAt: occurredAt,
      type: type,
      payload: payload,
      userId: userId,
      installId: installId,
      platform: platform,
      appVersion: appVersion,
      environment: environment,
      release: release,
      country: country,
      identityMode: identityMode,
    );
  }

  /// Inserts events and applies issue/rollup upserts in sorted key order, so
  /// concurrent batches lock shared rows in the same order.
  Future<void> _writeBatch(
    Session conn,
    String projectId,
    _IngestBatch batch,
    List<Future<void> Function()> afterCommit,
  ) async {
    final issues = <String, IssueUpsert>{};
    for (final fp in batch.issues.keys.toList()..sort()) {
      issues[fp] = await _upsertIssue(conn,
          projectId: projectId, fingerprint: fp, issue: batch.issues[fp]!);
    }
    _detailsPartitioned =
        payloadSplit && await _isPartitioned(conn, 'event_details');
    final networkCols = (await db.ensureSchema()).networkColsReady;
    final prepared = [
      for (final event in batch.events)
        {...event.params, 'iid': issues[event.fingerprint]?.id},
    ];
    if (ingestV2) {
      await _insertEvents(conn, prepared, networkCols);
    } else {
      for (final params in prepared) {
        await conn.execute(
          Sql.named(networkCols
              ? '''
          INSERT INTO events (
            id, project_id, issue_id, type, occurred_at,
            user_id, session_id, install_id, release, environment, platform, app_version,
            country, region, city, message, payload, enrichment, search_text,
            status_code, content_type, route, received_at,
            level, category, failure_kind, is_error, is_success, is_heartbeat
          ) VALUES (
            @id, @pid, @iid, @type, @at,
            @uid, @sid, @iid_install, @rel, @env, @plat, @aver,
            @country, @region, @city, @msg, @hot::jsonb, @hotEnrich::jsonb, @search,
            @scode, @ctype, @route, @recv,
            @lvl, @cat, @fk, @ierr, @isucc, @ihb
          )
        '''
              : '''
          INSERT INTO events (
            id, project_id, issue_id, type, occurred_at,
            user_id, session_id, install_id, release, environment, platform, app_version,
            country, region, city, message, payload, enrichment, search_text, received_at,
            level, category, failure_kind, is_error, is_success, is_heartbeat
          ) VALUES (
            @id, @pid, @iid, @type, @at,
            @uid, @sid, @iid_install, @rel, @env, @plat, @aver,
            @country, @region, @city, @msg, @hot::jsonb, @hotEnrich::jsonb, @search, @recv,
            @lvl, @cat, @fk, @ierr, @isucc, @ihb
          )
        '''),
          parameters: {
            for (final key in [
              'id',
              'pid',
              'iid',
              'type',
              'at',
              'uid',
              'sid',
              'iid_install',
              'rel',
              'env',
              'plat',
              'aver',
              'country',
              'region',
              'city',
              'msg',
              'hot',
              'hotEnrich',
              'search',
              'recv',
              'scode',
              'ctype',
              'route',
              'lvl',
              'cat',
              'fk',
              'ierr',
              'isucc',
              'ihb',
            ])
              key: params[key],
          },
        );
        if (payloadSplit) {
          await conn.execute(
            Sql.named('''
              INSERT INTO event_details (event_id, received_at, payload, enrichment)
              VALUES (@id, @recv, @payload::jsonb, @enrich::jsonb)
              ON CONFLICT ${_detailsConflict()} DO UPDATE
                SET payload = EXCLUDED.payload, enrichment = EXCLUDED.enrichment, received_at = EXCLUDED.received_at
            '''),
            parameters: {
              'id': params['id'],
              'recv': params['recv'],
              'payload': params['payload'],
              'enrich': params['enrich'],
            },
          );
        }
        await _dualWritePartition(conn, [params], networkCols);
      }
    }
    await _recordIssueActors(conn, prepared);
    final regressed = <String>{};
    for (final event in batch.events) {
      final issue = issues[event.fingerprint];
      // Only the issue's first event in the batch reopened it.
      final regression = issue != null &&
          issue.regression &&
          regressed.add(event.fingerprint!);
      final notify = event.notify;
      if (notify != null && !(issue?.muted ?? false))
        afterCommit
            .add(() => notify(issue?.id, issue?.predecessorId, regression));
      if (issue != null) {
        final payloadRaw = event.params['payload'];
        final payload = payloadRaw is String
            ? Map<String, dynamic>.from(jsonDecode(payloadRaw) as Map)
            : <String, dynamic>{};
        queueIssueRollup(
          batch.rollups,
          projectId: projectId,
          issueId: issue.id,
          receivedAt: event.params['recv'] as DateTime,
          occurredAt: event.params['at'] as DateTime,
          type: event.params['type'] as String,
          payload: payload,
          userId: event.params['uid'] as String?,
          installId: event.params['iid_install'] as String?,
        );
      }
    }
    await batch.rollups.apply(conn);
    final touched = <String>{
      for (final event in batch.events)
        if (event.params['sid'] case final String sid when sid.isNotEmpty) sid,
    };
    if (touched.isEmpty) return;
    if (ingestV2) {
      await conn.execute(
        Sql.named('''
          INSERT INTO session_dirty (project_id, session_id)
          SELECT @pid, x FROM unnest(@ids::text[]) AS x
          ON CONFLICT DO NOTHING
        '''),
        parameters: {'pid': projectId, 'ids': touched.toList()},
      );
      return;
    }
    if ((await db.ensureSchema()).frictionReady) {
      await conn.execute(
        Sql.named('''
          UPDATE app_sessions
          SET friction_stale = true, friction_rev = friction_rev + 1
          WHERE project_id = @pid AND id = ANY(@ids)
        '''),
        parameters: {'pid': projectId, 'ids': touched.toList()},
      );
    }
  }

  Future<void> _recordIssueActors(
      Session conn, List<Map<String, Object?>> events) async {
    for (final e in events) {
      final issueId = e['iid'] as String?;
      if (issueId == null) continue;
      final install = e['iid_install']?.toString().trim();
      final user = e['uid']?.toString().trim();
      final hash = issueActorHash(userId: user, installId: install);
      if (hash == null) continue;
      await conn.execute(
        Sql.named('''
          INSERT INTO issue_actors (issue_id, actor_hash, first_seen_at)
          VALUES (@id, @hash, @at)
          ON CONFLICT (issue_id, actor_hash) DO NOTHING
        '''),
        parameters: {
          'id': issueId,
          'hash': hash,
          'at': e['at'],
        },
      );
    }
  }

  /// Returns false when [id] was already ingested (retry). No-ops if the guard table is missing.
  Future<bool> _claimEventId(
      Session conn, String id, DateTime receivedAt) async {
    final exists =
        await conn.execute("SELECT to_regclass('event_ids_recent')::text");
    if (exists.first[0] == null) return true;
    final rows = await conn.execute(
      Sql.named('''
        INSERT INTO event_ids_recent (id, received_at) VALUES (@id, @at)
        ON CONFLICT (id) DO NOTHING
        RETURNING id
      '''),
      parameters: {'id': id, 'at': receivedAt},
    );
    return rows.isNotEmpty;
  }

  Future<void> _insertEvents(
      Session conn, List<Map<String, Object?>> events, bool networkCols) async {
    if (events.isEmpty) return;
    TypedValue textArr(String key) =>
        TypedValue(Type.textArray, [for (final e in events) e[key]]);
    TypedValue stamps(String key) => TypedValue(Type.timestampTzArray, [
          for (final e in events) e[key] as DateTime?,
        ]);
    await conn.execute(
      Sql.named(networkCols
          ? '''
            INSERT INTO events (
              id, project_id, issue_id, type, occurred_at,
              user_id, session_id, install_id, release, environment, platform, app_version,
              country, region, city, message, payload, enrichment, search_text,
              status_code, content_type, route, received_at,
              level, category, failure_kind, is_error, is_success, is_heartbeat
            )
            SELECT id, pid, iid, type, at, uid, sid, inst, rel, env, plat, aver,
                   country, region, city, msg, payload::jsonb, enrich::jsonb, search,
                   scode, ctype, route, recv, lvl, cat, fk, ierr, isucc, ihb
            FROM unnest(
              @ids::text[], @pids::text[], @iids::text[], @types::text[], @ats::timestamptz[],
              @uids::text[], @sids::text[], @insts::text[], @rels::text[], @envs::text[],
              @plats::text[], @avers::text[], @countries::text[], @regions::text[], @cities::text[],
              @msgs::text[], @payloads::text[], @hotEnrichs::text[], @searches::text[],
              @scodes::int[], @ctypes::text[], @routes::text[], @recvs::timestamptz[],
              @lvls::text[], @cats::text[], @fks::text[], @ierrs::boolean[], @isuccs::boolean[], @ihbs::boolean[]
            ) AS t(id, pid, iid, type, at, uid, sid, inst, rel, env, plat, aver,
                   country, region, city, msg, payload, enrich, search, scode, ctype, route, recv,
                   lvl, cat, fk, ierr, isucc, ihb)
          '''
          : '''
            INSERT INTO events (
              id, project_id, issue_id, type, occurred_at,
              user_id, session_id, install_id, release, environment, platform, app_version,
              country, region, city, message, payload, enrichment, search_text, received_at,
              level, category, failure_kind, is_error, is_success, is_heartbeat
            )
            SELECT id, pid, iid, type, at, uid, sid, inst, rel, env, plat, aver,
                   country, region, city, msg, payload::jsonb, enrich::jsonb, search, recv,
                   lvl, cat, fk, ierr, isucc, ihb
            FROM unnest(
              @ids::text[], @pids::text[], @iids::text[], @types::text[], @ats::timestamptz[],
              @uids::text[], @sids::text[], @insts::text[], @rels::text[], @envs::text[],
              @plats::text[], @avers::text[], @countries::text[], @regions::text[], @cities::text[],
              @msgs::text[], @payloads::text[], @hotEnrichs::text[], @searches::text[], @recvs::timestamptz[],
              @lvls::text[], @cats::text[], @fks::text[], @ierrs::boolean[], @isuccs::boolean[], @ihbs::boolean[]
            ) AS t(id, pid, iid, type, at, uid, sid, inst, rel, env, plat, aver,
                   country, region, city, msg, payload, enrich, search, recv,
                   lvl, cat, fk, ierr, isucc, ihb)
          '''),
      parameters: {
        'ids': textArr('id'),
        'pids': textArr('pid'),
        'iids': textArr('iid'),
        'types': textArr('type'),
        'ats': stamps('at'),
        'uids': textArr('uid'),
        'sids': textArr('sid'),
        'insts': textArr('iid_install'),
        'rels': textArr('rel'),
        'envs': textArr('env'),
        'plats': textArr('plat'),
        'avers': textArr('aver'),
        'countries': textArr('country'),
        'regions': textArr('region'),
        'cities': textArr('city'),
        'msgs': textArr('msg'),
        'payloads': textArr('hot'),
        'hotEnrichs': textArr('hotEnrich'),
        'searches': textArr('search'),
        'scodes':
            TypedValue(Type.integerArray, [for (final e in events) e['scode']]),
        'ctypes': textArr('ctype'),
        'routes': textArr('route'),
        'recvs': stamps('recv'),
        'lvls': textArr('lvl'),
        'cats': textArr('cat'),
        'fks': textArr('fk'),
        'ierrs':
            TypedValue(Type.booleanArray, [for (final e in events) e['ierr']]),
        'isuccs':
            TypedValue(Type.booleanArray, [for (final e in events) e['isucc']]),
        'ihbs':
            TypedValue(Type.booleanArray, [for (final e in events) e['ihb']]),
      },
    );
    if (payloadSplit) {
      await conn.execute(
        Sql.named('''
          INSERT INTO event_details (event_id, received_at, payload, enrichment)
          SELECT id, recv, payload::jsonb, enrich::jsonb
          FROM unnest(@ids::text[], @recvs::timestamptz[], @payloads::text[], @enrichs::text[])
            AS t(id, recv, payload, enrich)
          ON CONFLICT ${_detailsConflict()} DO UPDATE
            SET payload = EXCLUDED.payload, enrichment = EXCLUDED.enrichment, received_at = EXCLUDED.received_at
        '''),
        parameters: {
          'ids': textArr('id'),
          'recvs': stamps('recv'),
          'payloads': textArr('payload'),
          'enrichs': textArr('enrich'),
        },
      );
    }
    await _dualWritePartition(conn, events, networkCols);
  }

  String _detailsConflict() =>
      _detailsPartitioned ? '(event_id, received_at)' : '(event_id)';

  var _detailsPartitioned = false;

  Future<bool> _tableExists(Session conn, String name) async {
    final rows = await conn.execute(Sql.named('SELECT to_regclass(@n)::text'),
        parameters: {'n': name});
    return rows.first[0] != null;
  }

  Future<bool> _isPartitioned(Session conn, String name) async {
    final rows = await conn.execute(
      Sql.named('''
        SELECT 1 FROM pg_partitioned_table t
        JOIN pg_class c ON c.oid = t.partrelid
        WHERE c.relname = @n
      '''),
      parameters: {'n': name},
    );
    return rows.isNotEmpty;
  }

  Future<void> _dualWritePartition(
      Session conn, List<Map<String, Object?>> events, bool networkCols) async {
    if (!eventsPartitions || events.isEmpty) return;
    _detailsPartitioned = await _isPartitioned(conn, 'event_details');
    final livePartitioned = await _isPartitioned(conn, 'events');
    final target = livePartitioned
        ? (await _tableExists(conn, 'events_legacy') ? 'events_legacy' : null)
        : (await _tableExists(conn, 'events_p') ? 'events_p' : null);
    if (target == null) return;
    final detailsTarget = livePartitioned
        ? (await _tableExists(conn, 'event_details_legacy')
            ? 'event_details_legacy'
            : null)
        : (await _tableExists(conn, 'event_details_p')
            ? 'event_details_p'
            : null);
    TypedValue textArr(String key) =>
        TypedValue(Type.textArray, [for (final e in events) e[key]]);
    TypedValue stamps(String key) => TypedValue(Type.timestampTzArray, [
          for (final e in events) e[key] as DateTime?,
        ]);
    await conn.execute(
      Sql.named(networkCols
          ? '''
            INSERT INTO $target (
              id, project_id, issue_id, type, occurred_at,
              user_id, session_id, install_id, release, environment, platform, app_version,
              country, region, city, message, payload, enrichment, search_text,
              status_code, content_type, route, received_at,
              level, category, failure_kind, is_error, is_success, is_heartbeat
            )
            SELECT id, pid, iid, type, at, uid, sid, inst, rel, env, plat, aver,
                   country, region, city, msg, payload::jsonb, enrich::jsonb, search,
                   scode, ctype, route, recv, lvl, cat, fk, ierr, isucc, ihb
            FROM unnest(
              @ids::text[], @pids::text[], @iids::text[], @types::text[], @ats::timestamptz[],
              @uids::text[], @sids::text[], @insts::text[], @rels::text[], @envs::text[],
              @plats::text[], @avers::text[], @countries::text[], @regions::text[], @cities::text[],
              @msgs::text[], @payloads::text[], @hotEnrichs::text[], @searches::text[],
              @scodes::int[], @ctypes::text[], @routes::text[], @recvs::timestamptz[],
              @lvls::text[], @cats::text[], @fks::text[], @ierrs::boolean[], @isuccs::boolean[], @ihbs::boolean[]
            ) AS t(id, pid, iid, type, at, uid, sid, inst, rel, env, plat, aver,
                   country, region, city, msg, payload, enrich, search, scode, ctype, route, recv,
                   lvl, cat, fk, ierr, isucc, ihb)
            ON CONFLICT ${target == 'events_legacy' ? '(id)' : '(id, received_at)'} DO NOTHING
          '''
          : '''
            INSERT INTO $target (
              id, project_id, issue_id, type, occurred_at,
              user_id, session_id, install_id, release, environment, platform, app_version,
              country, region, city, message, payload, enrichment, search_text, received_at,
              level, category, failure_kind, is_error, is_success, is_heartbeat
            )
            SELECT id, pid, iid, type, at, uid, sid, inst, rel, env, plat, aver,
                   country, region, city, msg, payload::jsonb, enrich::jsonb, search, recv,
                   lvl, cat, fk, ierr, isucc, ihb
            FROM unnest(
              @ids::text[], @pids::text[], @iids::text[], @types::text[], @ats::timestamptz[],
              @uids::text[], @sids::text[], @insts::text[], @rels::text[], @envs::text[],
              @plats::text[], @avers::text[], @countries::text[], @regions::text[], @cities::text[],
              @msgs::text[], @payloads::text[], @hotEnrichs::text[], @searches::text[], @recvs::timestamptz[],
              @lvls::text[], @cats::text[], @fks::text[], @ierrs::boolean[], @isuccs::boolean[], @ihbs::boolean[]
            ) AS t(id, pid, iid, type, at, uid, sid, inst, rel, env, plat, aver,
                   country, region, city, msg, payload, enrich, search, recv,
                   lvl, cat, fk, ierr, isucc, ihb)
            ON CONFLICT ${target == 'events_legacy' ? '(id)' : '(id, received_at)'} DO NOTHING
          '''),
      parameters: {
        'ids': textArr('id'),
        'pids': textArr('pid'),
        'iids': textArr('iid'),
        'types': textArr('type'),
        'ats': stamps('at'),
        'uids': textArr('uid'),
        'sids': textArr('sid'),
        'insts': textArr('iid_install'),
        'rels': textArr('rel'),
        'envs': textArr('env'),
        'plats': textArr('plat'),
        'avers': textArr('aver'),
        'countries': textArr('country'),
        'regions': textArr('region'),
        'cities': textArr('city'),
        'msgs': textArr('msg'),
        'payloads': textArr('hot'),
        'hotEnrichs': textArr('hotEnrich'),
        'searches': textArr('search'),
        'scodes':
            TypedValue(Type.integerArray, [for (final e in events) e['scode']]),
        'ctypes': textArr('ctype'),
        'routes': textArr('route'),
        'recvs': stamps('recv'),
        'lvls': textArr('lvl'),
        'cats': textArr('cat'),
        'fks': textArr('fk'),
        'ierrs':
            TypedValue(Type.booleanArray, [for (final e in events) e['ierr']]),
        'isuccs':
            TypedValue(Type.booleanArray, [for (final e in events) e['isucc']]),
        'ihbs':
            TypedValue(Type.booleanArray, [for (final e in events) e['ihb']]),
      },
    );
    if (!payloadSplit || detailsTarget == null) return;
    final conflict =
        target == 'events_legacy' ? '(event_id)' : '(event_id, received_at)';
    await conn.execute(
      Sql.named('''
        INSERT INTO $detailsTarget (event_id, received_at, payload, enrichment)
        SELECT id, recv, payload::jsonb, enrich::jsonb
        FROM unnest(@ids::text[], @recvs::timestamptz[], @payloads::text[], @enrichs::text[])
          AS t(id, recv, payload, enrich)
        ON CONFLICT $conflict DO UPDATE
          SET payload = EXCLUDED.payload, enrichment = EXCLUDED.enrichment, received_at = EXCLUDED.received_at
      '''),
      parameters: {
        'ids': textArr('id'),
        'recvs': stamps('recv'),
        'payloads': textArr('payload'),
        'enrichs': textArr('enrich'),
      },
    );
  }

  Future<IssueUpsert> _upsertIssue(
    Session conn, {
    required String projectId,
    required String fingerprint,
    required _IssueEvents issue,
  }) async {
    final lock = ingestV2 ? '' : ' FOR UPDATE';
    final aliasLock = ingestV2 ? '' : ' FOR UPDATE OF i';
    var existing = await conn.execute(
      Sql.named(
        'SELECT id, status, predecessor_id, resolved_at, resolved_in_release, auto_status_reason FROM issues WHERE project_id = @pid AND fingerprint = @fp$lock',
      ),
      parameters: {'pid': projectId, 'fp': fingerprint},
    );
    if (existing.isEmpty) {
      existing = await conn.execute(
        Sql.named('''
          SELECT i.id, i.status, i.predecessor_id, i.resolved_at, i.resolved_in_release, i.auto_status_reason
          FROM issue_aliases a
          JOIN issues i ON i.id = a.issue_id
          WHERE a.project_id = @pid AND a.old_fingerprint = @fp
          $aliasLock
        '''),
        parameters: {'pid': projectId, 'fp': fingerprint},
      );
    }

    if (existing.isNotEmpty) {
      final id = existing.first[0] as String;
      final status = existing.first[1] as String? ?? 'open';
      final resolvedAt = existing.first[3] as DateTime?;
      final resolvedIn = existing.first[4] as String?;
      final autoReason = existing.first[5] as String?;
      final afterResolve =
          resolvedAt == null || issue.lastSeenAt.isAfter(resolvedAt.toUtc());
      final onlyOlder = resolvedIn != null &&
          issue.releases.isNotEmpty &&
          issue.releases.every((r) => releaseOlderThan(r, resolvedIn));
      // expected_rule ignores reopen when a real (non-expected) recurrence arrives.
      final reopenExpected =
          status == 'ignored' && autoReason == 'expected_rule';
      final muted = status == 'ignored' && !reopenExpected;
      final regression = (status == 'resolved' && afterResolve && !onlyOlder) ||
          reopenExpected;
      // Runs before this batch's events are inserted; uses events_user (project_id, user_id).
      final newUsers = ingestV2 || issue.users.isEmpty
          ? 0
          : (await conn.execute(
              Sql.named('''
                SELECT COUNT(*)::int FROM unnest(@users::text[]) u(uid)
                WHERE NOT EXISTS (
                  SELECT 1 FROM events e WHERE e.project_id = @pid AND e.user_id = u.uid AND e.issue_id = @id
                )
              '''),
              parameters: {
                'users': issue.users.toList(),
                'pid': projectId,
                'id': id
              },
            ))
              .first[0] as int;
      await conn.execute(
        Sql.named('''
          UPDATE issues SET
            last_seen_at = GREATEST(last_seen_at, @last),
            event_count = event_count + @n,
            affected_users = affected_users + @au,
            title = CASE WHEN @rank >= title_rank THEN COALESCE(NULLIF(@title, ''), title) ELSE title END,
            summary = CASE WHEN @rank > 0 AND @rank >= title_rank THEN @summary::text ELSE summary END,
            likely_cause = CASE WHEN @rank > 0 AND @rank >= title_rank THEN @cause::text ELSE likely_cause END,
            title_rank = GREATEST(title_rank, @rank),
            top_country = COALESCE(top_country, @country),
            culprit = COALESCE(culprit, @culprit::text),
            group_hint = COALESCE(group_hint, @hint::text),
            last_release = CASE WHEN @last >= last_seen_at THEN COALESCE(@rel::text, last_release) ELSE last_release END,
            status = CASE WHEN @reopen THEN 'open' ELSE status END,
            regressed_at = CASE WHEN @reopen THEN @at ELSE regressed_at END,
            auto_status_reason = CASE WHEN @reopen THEN NULL ELSE auto_status_reason END,
            auto_status_at = CASE WHEN @reopen THEN NULL ELSE auto_status_at END,
            resolved_at = CASE WHEN @reopen THEN NULL ELSE resolved_at END
          WHERE id = @id
        '''),
        parameters: {
          'id': id,
          'reopen': regression,
          'at': issue.lastSeenAt,
          'last': issue.lastSeenAt,
          'n': ingestV2 ? 0 : issue.count,
          'au': newUsers,
          'title': issue.title,
          'rank': issue.titleRank,
          'summary': issue.brief?.summary,
          'cause': issue.brief?.likelyCause,
          'culprit': issue.culprit,
          'hint': issue.groupHint,
          'country': issue.country,
          'rel': issue.lastRelease ?? issue.firstRelease,
        },
      );
      return IssueUpsert(
          id: id,
          muted: muted,
          regression: regression,
          predecessorId: existing.first[2] as String?);
    }

    // A v3 issue whose v2/v1 predecessor was active lately is not news: no alert on creation.
    Future<String?> recent(String? fp) async {
      if (fp == null) return null;
      return (await conn.execute(
        Sql.named('''
          SELECT id FROM issues
          WHERE project_id = @pid AND fingerprint = @fp AND last_seen_at >= now() - interval '14 days'
        '''),
        parameters: {'pid': projectId, 'fp': fp},
      ))
          .firstOrNull?[0] as String?;
    }

    final predecessorId =
        await recent(issue.v2Fp) ?? await recent(issue.v1Fingerprint);
    final id = newId();
    final inserted = await conn.execute(
      Sql.named('''
        INSERT INTO issues (
          id, project_id, fingerprint, type, title, first_seen_at, last_seen_at,
          event_count, affected_users, top_country, title_rank, summary, likely_cause, first_release, last_release, predecessor_id, culprit, group_hint
        ) VALUES (@id, @pid, @fp, @type, @title, @at, @last, @n, @au, @country, @rank, @summary::text, @cause::text, @rel::text, @rel::text, @prev::text,
                  @culprit::text, @hint::text)
        ON CONFLICT (project_id, fingerprint) DO NOTHING
        RETURNING id
      '''),
      parameters: {
        'id': id,
        'pid': projectId,
        'fp': fingerprint,
        'type': issue.type,
        'title': issue.title,
        'at': issue.firstSeenAt,
        'last': issue.lastSeenAt,
        'n': ingestV2 ? 0 : issue.count,
        'au': ingestV2 ? 0 : issue.users.length,
        'rank': issue.titleRank,
        'summary': issue.brief?.summary,
        'cause': issue.brief?.likelyCause,
        'rel': issue.firstRelease,
        'prev': predecessorId,
        'culprit': issue.culprit,
        'hint': issue.groupHint,
        'country': issue.country,
      },
    );
    // Lost the race to a concurrent insert — take the update path instead.
    if (inserted.isEmpty)
      return _upsertIssue(conn,
          projectId: projectId, fingerprint: fingerprint, issue: issue);
    return IssueUpsert(
        id: id,
        muted: predecessorId != null,
        regression: false,
        predecessorId: predecessorId);
  }

  Future<List<Map<String, dynamic>>> listIssues(
    String projectId, {
    int limit = 100,
    String? type,
    String? status,
    String? q,
    String? environment,
    String? appVersion,
    String? deviceName,
    int? days,
    TimeWindow? window,

    /// Issues-table only (no per-row event scans). For overview / light lists.
    bool lite = false,

    /// Drop issues the signals job tagged with a `noise_reason`.
    bool hideNoise = false,

    /// Highest `priority` first instead of most recently seen.
    bool byPriority = false,

    /// Only issues first seen in this release (`first_release`).
    String? firstRelease,
    String? cursor,
  }) async {
    final conn = await db.connect();
    final w =
        window ?? (days == null ? TimeWindow.all : TimeWindow.lastDays(days));
    final cur = parseIssueCursor(cursor, byPriority: byPriority);
    final issueFilter = [
      if (hideNoise && status != 'ignored') 'AND $sqlSignalIssue',
      if (firstRelease != null) 'AND first_release = @frel',
    ].join(' ');
    final order = byPriority
        ? 'priority DESC, last_seen_at DESC, id DESC'
        : 'last_seen_at DESC, id DESC';
    final cursorClause = byPriority
        ? 'AND (@ct::timestamptz IS NULL OR (priority, last_seen_at, id) < (@cpri::int, @ct::timestamptz, @cid::text))'
        : 'AND (@ct::timestamptz IS NULL OR (last_seen_at, id) < (@ct::timestamptz, @cid::text))';
    final facetActive = hasEventFacetFilters(
        environment: environment,
        appVersion: appVersion,
        deviceName: deviceName);
    // With facets an issue matches on any scoped event in the window; last_seen_at >= since is implied.
    final issueTimeClause = facetActive
        ? 'AND (@since::timestamptz IS NULL OR last_seen_at >= @since::timestamptz)'
        : '''
          AND (@since::timestamptz IS NULL OR last_seen_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR last_seen_at < @until::timestamptz)''';

    if (lite && !facetActive && (q == null || q.isEmpty)) {
      final rows = await conn.execute(
        Sql.named('''
          SELECT ${_issueSelect()}
          FROM issues WHERE project_id = @pid
            AND (@type::text IS NULL OR type = @type::text)
            AND (@status::text IS NULL OR status = @status::text)
            $issueTimeClause
            $issueFilter
            $cursorClause
          ORDER BY $order LIMIT @lim
        '''),
        parameters: {
          'pid': projectId,
          'lim': limit,
          'type': type,
          'status': status,
          'ct': cur?.at,
          'cid': cur?.id,
          if (byPriority) 'cpri': cur?.priority,
          if (firstRelease != null) 'frel': firstRelease,
          ...timeParams(w),
        },
      );
      return rows.map(_issueSummaryFromRow).toList();
    }

    final rows = await db.search(
        q,
        (s) => s.execute(
              Sql.named('''
        WITH picked AS (
        SELECT ${_issueSelect()}
        FROM issues WHERE project_id = @pid
          AND EXISTS (
            SELECT 1 FROM events e
            WHERE ${sqlIssueEventScope()}
          )
          AND (@type::text IS NULL OR type = @type::text)
          AND (@status::text IS NULL OR status = @status::text)
          AND (
            @q::text IS NULL
            OR ${sqlSearchMatch('title')}
            OR id IN (
              SELECT e.issue_id FROM events e
              WHERE e.project_id = @pid AND ${sqlSearchMatch(sqlEventSearchText(alias: 'e'))}
            )
          )
          $issueTimeClause
          $issueFilter
          $cursorClause
        ORDER BY $order LIMIT @lim
        ), scoped AS (
          SELECT e.issue_id, e.occurred_at, e.user_id,
                 COALESCE(NULLIF(e.payload->>'level', ''), 'error') AS level,
                 e.payload->'network'->>'statusCode' AS status_code,
                 ${sqlDeviceNameExpr(alias: 'e')} AS device
          FROM picked JOIN events e ON ${sqlIssueEventScope(issueIdExpr: 'picked.id')}
        ), latest AS (
          SELECT DISTINCT ON (issue_id) issue_id, level, status_code FROM scoped ORDER BY issue_id, occurred_at DESC
        ), top_device AS (
          SELECT DISTINCT ON (issue_id) issue_id, device
          FROM scoped WHERE device <> '' GROUP BY issue_id, device ORDER BY issue_id, COUNT(*) DESC, device
        ), period AS (
          SELECT issue_id, COUNT(*)::int AS events,
                 COUNT(DISTINCT user_id) FILTER (WHERE user_id <> '')::int AS users
          FROM scoped GROUP BY issue_id
        )
        SELECT p.*, l.level, l.status_code, n.events, d.device, n.users
        FROM picked p
        JOIN period n ON n.issue_id = p.id
        JOIN latest l ON l.issue_id = p.id
        LEFT JOIN top_device d ON d.issue_id = p.id
        ORDER BY ${byPriority ? 'p.priority DESC, ' : ''}p.last_seen_at DESC, p.id DESC
      '''),
              parameters: {
                'pid': projectId,
                'lim': limit,
                'type': type,
                'status': status,
                'q': q,
                'env': environment,
                'ver': appVersion,
                'device': deviceName,
                'ct': cur?.at,
                'cid': cur?.id,
                if (byPriority) 'cpri': cur?.priority,
                if (firstRelease != null) 'frel': firstRelease,
                ...timeParams(w),
              },
            ));
    final inPeriod = w.since != null;
    return [
      for (final r in rows)
        {
          ..._issueSummaryFromRow(
            r,
            eventCount: facetActive || inPeriod ? r[_n + 2] as int : null,
            affectedUsers: facetActive ? (r[_n + 4] as int?) ?? 0 : null,
          ),
          if (inPeriod && !facetActive) 'totalEventCount': r[5],
          'level': r[_n],
          if (r[_n + 1] != null) 'statusCode': r[_n + 1],
          if (r[_n + 3] != null) 'topDevice': r[_n + 3],
        },
    ];
  }

  /// Issue JSON from a row starting with [_issueCols]. [eventCount] / [affectedUsers]
  /// replace the lifetime counts (period / facet scoped); severity scores what is shown.
  Map<String, dynamic> _issueSummaryFromRow(ResultRow r,
          {int? eventCount, int? affectedUsers}) =>
      {
        'id': r[0],
        'fingerprint': r[1],
        'type': r[2],
        'title': r[3],
        'status': r[4],
        'eventCount': eventCount ?? r[5],
        'affectedUsers': affectedUsers ?? r[6],
        'firstSeenAt': (r[7] as DateTime).toUtc().toIso8601String(),
        'lastSeenAt': (r[8] as DateTime).toUtc().toIso8601String(),
        'topCountry': r[9],
        'priority': r[10],
        'priorityReasons': r[11] == null
            ? null
            : [for (final v in (r[11] as List)) v.toString()],
        'spike': r[12],
        'spikeAt': (r[13] as DateTime?)?.toUtc().toIso8601String(),
        'noiseReason': r[14],
        'firstRelease': r[15],
        'summary': r[16],
        'likelyCause': r[17],
        'culprit': r[18],
        'autoStatusReason': r[19],
        'autoStatusAt': (r[20] as DateTime?)?.toUtc().toIso8601String(),
        'suspects': r[21],
        'regressedAt': (r[22] as DateTime?)?.toUtc().toIso8601String(),
        'severity': _issueSeverity(r,
                eventCount: eventCount, affectedUsers: affectedUsers)
            .severity,
      };

  ({String severity, List<String> reasons}) _issueSeverity(ResultRow r,
      {int? eventCount, int? affectedUsers}) {
    final type = r[2] as String?;
    return computeIssueSeverity(
      eventCount: eventCount ?? r[5] as int,
      affectedUsers: affectedUsers ?? r[6] as int,
      hoursSinceLastSeen:
          DateTime.now().toUtc().difference((r[8] as DateTime).toUtc()).inHours,
      isCrash: type == 'crash',
      issueType: type,
      isNetworkTransport: type == 'network',
    );
  }

  /// I10 read-only "similar issues": the v1↔v2 lineage first, then issues sharing the
  /// culprit file / network route or the I11 group hint. Null when the issue is missing.
  Future<List<Map<String, dynamic>>?> similarIssues(
      String projectId, String issueId,
      {int limit = 10}) async {
    final cols = _issueSelect('i');
    final conn = await db.connect();
    final target = await conn.execute(
      Sql.named('SELECT 1 FROM issues WHERE project_id = @pid AND id = @id'),
      parameters: {'pid': projectId, 'id': issueId},
    );
    if (target.isEmpty) return null;
    final rows = await conn.execute(
      Sql.named('''
        WITH t AS (SELECT id, type, culprit, group_hint, predecessor_id FROM issues WHERE project_id = @pid AND id = @id)
        SELECT $cols,
               COALESCE(i.id = t.predecessor_id, false), COALESCE(i.predecessor_id = t.id, false),
               COALESCE(i.culprit = t.culprit, false), COALESCE(i.group_hint = t.group_hint, false)
        FROM issues i, t
        WHERE i.project_id = @pid AND i.id <> t.id
          AND (i.id = t.predecessor_id OR i.predecessor_id = t.id OR i.culprit = t.culprit OR i.group_hint = t.group_hint)
        ORDER BY COALESCE(i.id = t.predecessor_id OR i.predecessor_id = t.id, false) DESC, i.last_seen_at DESC
        LIMIT @lim
      '''),
      parameters: {'pid': projectId, 'id': issueId, 'lim': limit.clamp(1, 50)},
    );
    return [
      for (final r in rows)
        {
          ..._issueSummaryFromRow(r),
          'fingerprintVersion': (r[1] as String).startsWith('v3:')
              ? 3
              : (r[1] as String).startsWith('v2:')
                  ? 2
                  : 1,
          'similarBecause': [
            if (r[_n] == true) 'predecessor',
            if (r[_n + 1] == true) 'successor',
            if (r[_n + 2] == true)
              r[2] == 'network' ? 'same_route' : 'same_culprit',
            if (r[_n + 3] == true) 'same_group_hint',
          ],
        },
    ];
  }

  Future<Map<String, dynamic>?> getIssue(
      String projectId, String issueId) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('''
        SELECT ${_issueSelect('i')}, project_id, assignee_user_id, u.email, u.display_name,
               (SELECT settings FROM projects WHERE id = i.project_id)
        FROM issues i
        LEFT JOIN LATERAL (SELECT email, display_name FROM dashboard_users WHERE id = i.assignee_user_id) u ON true
        WHERE i.project_id = @pid AND i.id = @id
      '''),
      parameters: {'pid': projectId, 'id': issueId},
    );
    if (rows.isEmpty) return null;
    final r = rows.first;
    final settings = r[_n + 4];
    final owner = IssueRules.fromSettings(
            settings is Map ? Map<String, dynamic>.from(settings) : const {})
        .ownerFor(r[18] as String?);
    final issue = {
      ..._issueSummaryFromRow(r)..remove('severity'),
      'suggestedAssignee': owner?.assignee,
      'suggestedOwnerPrefix': owner?.prefix,
      'projectId': r[_n],
      if (r[_n + 1] != null) 'assigneeUserId': r[_n + 1],
      if (r[_n + 1] != null) 'assigneeEmail': r[_n + 2],
      if (r[_n + 1] != null) 'assigneeName': r[_n + 3],
    };
    issue['notes'] = await listIssueNotes(projectId, issueId);
    final events = await conn.execute(
      Sql.named('''
        SELECT id, type, occurred_at, user_id, release, country, message, ${_payload('e')}, ${sqlFullEnrichment(alias: 'e', details: payloadSplit)}
        FROM events e WHERE project_id = @pid AND issue_id = @iid AND ${sqlIsErrorEvent(alias: 'e')}
        ORDER BY occurred_at DESC LIMIT 20
      '''),
      parameters: {'pid': projectId, 'iid': issueId},
    );
    issue['events'] = events.map(_eventRow).toList();
    issue['geoBreakdown'] = await _issueGeo(conn, projectId, issueId);
    issue['deviceBreakdown'] = await _issueDevices(conn, projectId, issueId);
    if (issue['type'] == 'network') {
      issue['networkBreakdown'] =
          await _issueNetworkBreakdown(conn, projectId, issueId);
      issue['routeHealth'] =
          (await _issueRouteHealth(conn, projectId, issueId)).toJson();
    }
    issue['insights'] =
        await _issueInsights(conn, projectId, issueId, _issueSeverity(r));
    return issue;
  }

  /// Zero-cost heuristics: stack culprit, dominant correlations, severity score.
  Future<Map<String, dynamic>> _issueInsights(
    Session conn,
    String projectId,
    String issueId,
    ({String severity, List<String> reasons}) sev,
  ) async {
    final top = await _topCorrelations(conn, projectId, issueId);
    final correlations = <Map<String, dynamic>>[];
    for (final (col, label) in _suspectColumns) {
      final c = top[col];
      if (c != null && c.ratio >= _suspectShare && c.value != 'unknown') {
        correlations.add({
          'label': label,
          'value': c.value,
          'ratio': c.ratio,
          'count': c.count
        });
      }
    }

    final culprit = await _stackCulprit(conn, projectId, issueId);

    return {
      'severity': sev.severity,
      'severityReasons': sev.reasons,
      if (culprit != null) 'culprit': culprit,
      'correlations': correlations,
    };
  }

  /// Most common value per column, in one scan of the issue's error events.
  Future<Map<String, ({String value, double ratio, int count})>>
      _topCorrelations(
    Session conn,
    String projectId,
    String issueId,
  ) async {
    final rows = await conn.execute(
      Sql.named('''
        SELECT DISTINCT ON (x.col) x.col,
               COALESCE(NULLIF(x.raw, ''), 'unknown') AS v,
               COUNT(*)::int AS c,
               SUM(COUNT(*)) OVER (PARTITION BY x.col)::int AS total
        FROM events e
        CROSS JOIN LATERAL (VALUES
          ('app_version', e.app_version), ('platform', e.platform),
          ('country', e.country), ('environment', e.environment)
        ) x(col, raw)
        WHERE e.project_id = @pid AND e.issue_id = @iid AND ${sqlIsErrorEvent(alias: 'e')}
        GROUP BY x.col, v ORDER BY x.col, c DESC
      '''),
      parameters: {'pid': projectId, 'iid': issueId},
    );
    return {
      for (final r in rows)
        if ((r[3] as int) > 0)
          r[0] as String: (
            value: r[1] as String,
            ratio: (r[2] as int) / (r[3] as int),
            count: r[2] as int
          ),
    };
  }

  Future<String?> _stackCulprit(
      Session conn, String projectId, String issueId) async {
    final rows = await conn.execute(
      Sql.named('''
        SELECT COALESCE(${_payload('e')}->>'stack', ${_payload('e')}->>'stackTrace')
        FROM events e
        WHERE project_id = @pid AND issue_id = @iid
          AND (${_payload('e')} ? 'stack' OR ${_payload('e')} ? 'stackTrace')
        ORDER BY occurred_at DESC LIMIT 1
      '''),
      parameters: {'pid': projectId, 'iid': issueId},
    );
    if (rows.isEmpty || rows.first[0] == null) return null;
    return stackCulpritFromTrace(rows.first[0] as String);
  }

  Future<Map<String, dynamic>?> updateIssueStatus(
      String projectId, String issueId, String status) async {
    if (!{'open', 'resolved', 'ignored'}.contains(status)) {
      throw ArgumentError('Invalid status');
    }
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('''
        UPDATE issues SET
          status = @status,
          resolved_at = CASE WHEN @status = 'resolved' THEN now() ELSE NULL END,
          resolved_in_release = CASE WHEN @status = 'resolved' THEN $_sqlResolvedInRelease ELSE NULL END
        WHERE project_id = @pid AND id = @id
        RETURNING id
      '''),
      parameters: {'pid': projectId, 'id': issueId, 'status': status},
    );
    if (rows.isEmpty) return null;
    return getIssue(projectId, issueId);
  }

  /// Mute the issue and add an expected-network rule from a sample event (network issues).
  Future<Map<String, dynamic>?> markIssueAsExpected(
    String projectId,
    String issueId, {
    String? note,
  }) async {
    final issue = await getIssue(projectId, issueId);
    if (issue == null) return null;

    final conn = await db.connect();
    final eventRows = await conn.execute(
      Sql.named('''
        SELECT ${_payload()}
        FROM events
        WHERE project_id = @pid AND issue_id = @iid AND type = 'network'
        ORDER BY occurred_at DESC
        LIMIT 1
      '''),
      parameters: {'pid': projectId, 'iid': issueId},
    );

    if (eventRows.isNotEmpty && eventRows.first[0] is Map) {
      final payload = Map<String, dynamic>.from(eventRows.first[0] as Map);
      final network = payload['network'] is Map
          ? Map<String, dynamic>.from(payload['network'] as Map)
          : payload;
      final method = (network['method']?.toString() ?? 'GET').toUpperCase();
      final url =
          network['url']?.toString() ?? network['path']?.toString() ?? '';
      final statusCode = int.tryParse('${network['statusCode'] ?? ''}');
      final path = normalizeRoute(url);
      if (path.isNotEmpty) {
        final rule = ExpectedNetworkResponse(
          method: method,
          path: path,
          statusCodes: statusCode != null ? [statusCode] : const [],
          outcomes: statusCode != null ? ['$statusCode'] : const ['transport'],
          label: note?.trim().isNotEmpty == true
              ? note!.trim()
              : 'Marked as not an issue from Scout',
          note: note?.trim().isNotEmpty == true
              ? note!.trim()
              : 'Marked as not an issue from Scout',
        );
        await _appendExpectedNetworkRule(conn, projectId, rule);
        await reclassifyExpectedNetworkEvents(projectId, conn: conn);
        await _markProjectFrictionStale(conn, projectId);
      }
    }

    return updateIssueStatus(projectId, issueId, 'ignored');
  }

  Future<void> _appendExpectedNetworkRule(
    Session conn,
    String projectId,
    ExpectedNetworkResponse rule,
  ) async {
    final rows = await conn.execute(
      Sql.named('SELECT settings FROM projects WHERE id = @id FOR UPDATE'),
      parameters: {'id': projectId},
    );
    if (rows.isEmpty) return;
    final raw = rows.first[0];
    final current =
        raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
    final prev = ProjectRemoteConfig.fromSettings(current);
    final nextRules =
        upsertExpectedNetworkResponse(prev.sdk.expectedNetworkRules, rule);
    final merged = ProjectSdkConfig(
      enabledLevels: prev.sdk.enabledLevels,
      enableFlutterHooks: prev.sdk.enableFlutterHooks,
      trackNavigation: prev.sdk.trackNavigation,
      networkCaptureBodies: prev.sdk.networkCaptureBodies,
      networkSlowThresholdMs: prev.sdk.networkSlowThresholdMs,
      networkIgnoreStatusCodes: prev.sdk.networkIgnoreStatusCodes,
      networkLogScope: prev.sdk.networkLogScope,
      networkFaultByStatusCode: prev.sdk.networkFaultByStatusCode,
      expectedNetworkResponses: nextRules,
      captureFailedBodies: prev.sdk.captureFailedBodies,
      captureSuccessBodies: prev.sdk.captureSuccessBodies,
      maxFailedBodyBytes: prev.sdk.maxFailedBodyBytes,
    );
    final next = ProjectRemoteConfig(
      configVersion: prev.configVersion + 1,
      updatedAt: DateTime.now().toUtc().toIso8601String(),
      sdk: merged,
    );
    // Merge only remote-config keys — keep healthCheck / notifications intact.
    await conn.execute(
      Sql.named('''
        UPDATE projects
        SET settings = COALESCE(settings, '{}'::jsonb) || @patch::jsonb
        WHERE id = @id
      '''),
      parameters: {'id': projectId, 'patch': jsonEncode(next.toSettingsJson())},
    );
  }

  /// Error + crash event counts in the last [minutes] (for spike detection).
  Future<({int errors, int crashes})> incidentCounts(
    String projectId, {
    required int minutes,
    List<String>? environments,
  }) async {
    final envs = _normalizedEnvFilter(environments);
    final conn = await db.connect();
    if (rollupReads && envs == null) {
      final rows = await conn.execute(
        Sql.named(incidentMinuteSql),
        parameters: {'pid': projectId, 'mins': minutes},
      );
      final ignored = await conn.execute(
        Sql.named('''
          SELECT COALESCE(SUM(h.errors), 0)::int, COALESCE(SUM(h.crashes), 0)::int
          FROM rollup_issue_hour h
          JOIN issues i ON i.id = h.issue_id
          WHERE h.project_id = @pid AND (i.status = 'ignored' OR 'expected' = ANY(i.priority_reasons))
            AND h.receive_hour >= now() - (@mins::text || ' minutes')::interval
        '''),
        parameters: {'pid': projectId, 'mins': minutes},
      );
      final r = rows.first;
      final ig = ignored.first;
      return (
        errors: ((r[0] as int?) ?? 0) - ((ig[0] as int?) ?? 0),
        crashes: ((r[1] as int?) ?? 0) - ((ig[1] as int?) ?? 0),
      );
    }
    final rows = await conn.execute(
      Sql.named('''
        SELECT
          COUNT(*) FILTER (WHERE e.is_error)::int AS errors,
          COUNT(*) FILTER (WHERE type = 'crash')::int AS crashes
        FROM events e
        WHERE project_id = @pid
          AND occurred_at >= now() - (@mins::text || ' minutes')::interval
          AND $_sqlMonitorIssueOk
          ${envs == null ? '' : 'AND lower(environment) = ANY(@envs)'}
      '''),
      parameters: {
        'pid': projectId,
        'mins': minutes,
        if (envs != null) 'envs': envs,
      },
    );
    final r = rows.first;
    return (errors: (r[0] as int?) ?? 0, crashes: (r[1] as int?) ?? 0);
  }

  /// Per-window counts for the current window (index 0) plus [lookback] prior
  /// windows, for anomaly detection. Returns both metrics as count lists where
  /// index 0 is the most recent (current) window.
  Future<({List<int> errors, List<int> crashes})> windowedCounts(
    String projectId, {
    required int windowMinutes,
    int lookback = 24,
    List<String>? environments,
  }) async {
    final envs = _normalizedEnvFilter(environments);
    final conn = await db.connect();
    final total = windowMinutes * (lookback + 1);
    final rows = await conn.execute(
      Sql.named(rollupReads && envs == null
          ? windowedMinuteSql
          : '''
        SELECT
          floor(extract(epoch from (now() - occurred_at)) / (@win * 60))::int AS bucket,
          COUNT(*) FILTER (WHERE e.is_error)::int AS errors,
          COUNT(*) FILTER (WHERE type = 'crash')::int AS crashes
        FROM events e
        WHERE project_id = @pid
          AND occurred_at >= now() - (@total::text || ' minutes')::interval
          AND $_sqlMonitorIssueOk
          ${envs == null ? '' : 'AND lower(environment) = ANY(@envs)'}
        GROUP BY bucket
      '''),
      parameters: {
        'pid': projectId,
        'win': windowMinutes,
        'total': total,
        if (envs != null) 'envs': envs,
      },
    );
    final errors = List<int>.filled(lookback + 1, 0);
    final crashes = List<int>.filled(lookback + 1, 0);
    for (final r in rows) {
      final bucket = (r[0] as int?) ?? -1;
      if (bucket < 0 || bucket > lookback) continue;
      errors[bucket] = (r[1] as int?) ?? 0;
      crashes[bucket] = (r[2] as int?) ?? 0;
    }
    return (errors: errors, crashes: crashes);
  }

  /// Top issues by event volume in the last [hours] + regression count (for digests).
  Future<({List<Map<String, dynamic>> issues, int regressions, int newIssues})>
      digestData(
    String projectId, {
    required int hours,
    int limit = 10,
  }) async {
    final conn = await db.connect();
    // Issues table only — joining events for digests was multi-second on busy projects.
    final top = await conn.execute(
      Sql.named('''
        SELECT id, title, type, event_count, NULL::text AS top_version, summary, likely_cause
        FROM issues
        WHERE project_id = @pid
          AND status = 'open'
          AND last_seen_at >= now() - (@hrs::text || ' hours')::interval
        ORDER BY event_count DESC
        LIMIT @lim
      '''),
      parameters: {'pid': projectId, 'hrs': hours, 'lim': limit},
    );
    final counts = await conn.execute(
      Sql.named('''
        SELECT
          COUNT(*) FILTER (WHERE regressed_at >= now() - (@hrs::text || ' hours')::interval)::int,
          COUNT(*) FILTER (WHERE first_seen_at >= now() - (@hrs::text || ' hours')::interval)::int
        FROM issues WHERE project_id = @pid AND status = 'open'
      '''),
      parameters: {'pid': projectId, 'hrs': hours},
    );
    return (
      issues: top
          .map((r) => {
                'id': r[0],
                'title': r[1],
                'type': r[2],
                'count': r[3],
                'version': r[4] as String?,
                'summary': r[5],
                'likelyCause': r[6],
              })
          .toList(),
      regressions: (counts.first[0] as int?) ?? 0,
      newIssues: (counts.first[1] as int?) ?? 0,
    );
  }

  /// Update issue status by id alone (used by Slack action callbacks).
  /// Returns the issue title + project on success.
  Future<({String projectId, String title})?> updateIssueStatusById(
      String issueId, String status) async {
    if (!{'open', 'resolved', 'ignored'}.contains(status))
      throw ArgumentError('Invalid status');
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('''
        UPDATE issues SET
          status = @status,
          resolved_at = CASE WHEN @status = 'resolved' THEN now() ELSE NULL END,
          resolved_in_release = CASE WHEN @status = 'resolved' THEN $_sqlResolvedInRelease ELSE NULL END
        WHERE id = @id
        RETURNING project_id, title
      '''),
      parameters: {'id': issueId, 'status': status},
    );
    if (rows.isEmpty) return null;
    return (
      projectId: rows.first[0] as String,
      title: rows.first[1] as String? ?? 'Issue'
    );
  }

  /// Assign (or unassign when [userId] is null) an issue to a project member.
  Future<Map<String, dynamic>?> assignIssue(
      String projectId, String issueId, String? userId) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named(
          'UPDATE issues SET assignee_user_id = @uid WHERE project_id = @pid AND id = @id RETURNING id'),
      parameters: {'pid': projectId, 'id': issueId, 'uid': userId},
    );
    if (rows.isEmpty) return null;
    return getIssue(projectId, issueId);
  }

  Future<List<Map<String, dynamic>>> listIssueNotes(
      String projectId, String issueId) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('''
        SELECT n.id, n.body, n.created_at, n.author_id, u.email, u.display_name
        FROM issue_notes n
        LEFT JOIN dashboard_users u ON u.id = n.author_id
        WHERE n.project_id = @pid AND n.issue_id = @iid
        ORDER BY n.created_at ASC
      '''),
      parameters: {'pid': projectId, 'iid': issueId},
    );
    return rows
        .map((r) => {
              'id': r[0],
              'body': r[1],
              'createdAt': (r[2] as DateTime).toUtc().toIso8601String(),
              'authorId': r[3],
              'authorEmail': r[4],
              'authorName': r[5],
            })
        .toList();
  }

  Future<Map<String, dynamic>?> addIssueNote(
      String projectId, String issueId, String? authorId, String body) async {
    final text = body.trim();
    if (text.isEmpty) throw ArgumentError('Note cannot be empty');
    final conn = await db.connect();
    final exists = await conn.execute(
      Sql.named('SELECT 1 FROM issues WHERE project_id = @pid AND id = @id'),
      parameters: {'pid': projectId, 'id': issueId},
    );
    if (exists.isEmpty) return null;
    final id = newId();
    await conn.execute(
      Sql.named('''
        INSERT INTO issue_notes (id, project_id, issue_id, author_id, body)
        VALUES (@id, @pid, @iid, @aid, @body)
      '''),
      parameters: {
        'id': id,
        'pid': projectId,
        'iid': issueId,
        'aid': authorId,
        'body': text
      },
    );
    final rows = await conn.execute(
      Sql.named('''
        SELECT n.id, n.body, n.created_at, n.author_id, u.email, u.display_name
        FROM issue_notes n LEFT JOIN dashboard_users u ON u.id = n.author_id
        WHERE n.id = @id
      '''),
      parameters: {'id': id},
    );
    final r = rows.first;
    return {
      'id': r[0],
      'body': r[1],
      'createdAt': (r[2] as DateTime).toUtc().toIso8601String(),
      'authorId': r[3],
      'authorEmail': r[4],
      'authorName': r[5],
    };
  }

  Future<Map<String, dynamic>?> getEvent(
      String projectId, String eventId) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('''
        SELECT id, type, occurred_at, issue_id, user_id, session_id, install_id, release, environment,
               platform, app_version, country, region, city, message, ${_payload()}, ${sqlFullEnrichment(details: payloadSplit)}, created_at
        FROM events WHERE project_id = @pid AND id = @eid LIMIT 1
      '''),
      parameters: {'pid': projectId, 'eid': eventId},
    );
    if (rows.isEmpty) return null;
    final event = _eventRowFull(rows.first);
    if (event['type'] == 'network' && event['payload'] is Map) {
      final rules = await _expectedNetworkResponses(conn, projectId);
      final payload = Map<String, dynamic>.from(event['payload'] as Map);
      event['payload'] = _payloadWithNetworkReadable(
        payload,
        'network',
        expectedResponses: rules,
      );
    }
    final issueId = event['issueId'] as String?;
    if (issueId != null) {
      final issues = await conn.execute(
        Sql.named('''
          SELECT id, title, type, status,
                 GREATEST(event_count, COALESCE((SELECT SUM(r.events)::int FROM rollup_issue_hour r WHERE r.issue_id = issues.id), 0)),
                 fingerprint, first_seen_at, last_seen_at
          FROM issues WHERE project_id = @pid AND id = @iid
        '''),
        parameters: {'pid': projectId, 'iid': issueId},
      );
      for (final r in issues) {
        event['issue'] = {
          'id': r[0],
          'title': r[1],
          'type': r[2],
          'status': r[3],
          'eventCount': r[4],
          'fingerprint': r[5],
          'firstSeenAt': (r[6] as DateTime).toUtc().toIso8601String(),
          'lastSeenAt': (r[7] as DateTime).toUtc().toIso8601String(),
        };
      }
      final related = await conn.execute(
        Sql.named('''
          SELECT id, type, occurred_at, message, country
          FROM events WHERE project_id = @pid AND issue_id = @iid AND id != @eid
          ORDER BY occurred_at DESC LIMIT 8
        '''),
        parameters: {'pid': projectId, 'iid': issueId, 'eid': eventId},
      );
      event['relatedEvents'] = related
          .map((r) => {
                'id': r[0],
                'type': r[1],
                'occurredAt': (r[2] as DateTime).toUtc().toIso8601String(),
                'message': r[3],
                'country': r[4],
              })
          .toList();
    }
    final occurredAt = DateTime.parse(event['occurredAt'] as String).toUtc();
    event['sessionEvents'] = await _sessionEventsAround(
      conn,
      projectId: projectId,
      eventId: eventId,
      occurredAt: occurredAt,
      sessionId: event['sessionId'] as String?,
      userId: event['userId'] as String?,
      installId: event['installId'] as String?,
    );
    final settingsRow = await conn.execute(
      Sql.named('SELECT settings FROM projects WHERE id = @id'),
      parameters: {'id': projectId},
    );
    return redactReadMap(event,
        extraKeys:
            mergeExtraKeys(settings: _asMap(settingsRow.firstOrNull?[0])));
  }

  Future<Set<String>> projectRedactKeys(String projectId) async {
    final conn = await db.connect();
    final settingsRow = await conn.execute(
      Sql.named('SELECT settings FROM projects WHERE id = @id'),
      parameters: {'id': projectId},
    );
    return mergeExtraKeys(settings: _asMap(settingsRow.firstOrNull?[0]));
  }

  Future<DateTime?> sessionMaxOccurredAt(
      String projectId, String sessionId) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('''
        SELECT MAX(occurred_at) FROM events
        WHERE project_id = @pid AND session_id = @sid
      '''),
      parameters: {'pid': projectId, 'sid': sessionId},
    );
    final v = rows.firstOrNull?[0];
    return v is DateTime ? v.toUtc() : null;
  }

  Future<List<Map<String, dynamic>>> _sessionEventsAround(
    Session conn, {
    required String projectId,
    required String eventId,
    required DateTime occurredAt,
    String? sessionId,
    String? userId,
    String? installId,
  }) async {
    final from = occurredAt.subtract(const Duration(minutes: 5));
    final to = occurredAt.add(const Duration(minutes: 1));
    const limit = 40;

    final hasSession = sessionId != null && sessionId.isNotEmpty;
    final hasUser = userId != null && userId.isNotEmpty;
    final hasInstall = installId != null && installId.isNotEmpty;
    if (!hasSession && !hasUser && !hasInstall) return [];

    final rows = await conn.execute(
      Sql.named('''
        SELECT id, type, occurred_at, message, country,
               COALESCE(level, ${_payload()}->>'level') AS level,
               COALESCE(route, ${_payload()}->'screen'->>'currentRoute') AS route,
               ${_payload()}->'network'->>'url' AS network_url,
               COALESCE(status_code::text, ${_payload()}->'network'->>'statusCode') AS status_code,
               COALESCE(category, ${_payload()}->>'category') AS category
        FROM events
        WHERE project_id = @pid
          AND $sqlHideSessionHeartbeat
          AND occurred_at >= @from AND occurred_at <= @to
          AND (
            (@sid::text IS NOT NULL AND session_id = @sid::text)
            OR (
              @sid::text IS NULL
              AND (
                (@uid::text IS NOT NULL AND user_id = @uid::text)
                OR (@iid::text IS NOT NULL AND install_id = @iid::text)
              )
            )
          )
        ORDER BY occurred_at ASC
        LIMIT @lim
      '''),
      parameters: {
        'pid': projectId,
        'sid': hasSession ? sessionId : null,
        'uid': hasSession ? null : (hasUser ? userId : null),
        'iid': hasSession ? null : (hasInstall ? installId : null),
        'from': from,
        'to': to,
        'lim': limit,
      },
    );

    return [
      for (final r in rows)
        () {
          final row = _compactEventRow(r, highlightId: eventId);
          if (row['message'] is String) {
            row['message'] = redactText(row['message'] as String);
          }
          if (row['route'] is String) {
            row['route'] = redactUrl(row['route'] as String);
          }
          if (row['networkUrl'] is String) {
            row['networkUrl'] = redactUrl(row['networkUrl'] as String);
          }
          return row;
        }(),
    ];
  }

  Future<List<Map<String, dynamic>>> listSessionEvents(
    String projectId,
    String sessionId, {
    int limit = 200,
  }) async {
    return (await sessionTimelineEvents(projectId, sessionId, limit: limit))
        .events;
  }

  /// Enriched session events plus the navigation trail and project settings
  /// the grouped Session Timeline needs.
  Future<
      ({
        List<Map<String, dynamic>> events,
        bool truncated,
        List<Map<String, dynamic>> screenTrail,
        Map<String, dynamic> timelineConfig,
      })> sessionTimelineEvents(
    String projectId,
    String sessionId, {
    int limit = 200,
  }) async {
    final conn = await db.connect();
    final settingsRow = await conn.execute(
      Sql.named('SELECT settings FROM projects WHERE id = @id'),
      parameters: {'id': projectId},
    );
    final settings = _asMap(settingsRow.firstOrNull?[0]);
    final sdk = ProjectRemoteConfig.fromSettings(settings).sdk.resolved();
    final sdkJson = sdk.toJson();
    final timelineConfig = <String, dynamic>{
      'expectedNetworkResponses': sdkJson['expectedNetworkResponses'] ?? [],
      'networkFaultByStatusCode': sdkJson['networkFaultByStatusCode'] ?? {},
      'networkIgnoreStatusCodes': sdkJson['networkIgnoreStatusCodes'] ?? [],
      'networkSlowThresholdMs': sdk.networkSlowThresholdMs ?? 3000,
      'ignoredEndpoints': _frictionFromSettings(settings)['ignoredEndpoints'],
    };
    if (sessionId.isEmpty) {
      return (
        events: <Map<String, dynamic>>[],
        truncated: false,
        screenTrail: <Map<String, dynamic>>[],
        timelineConfig: timelineConfig,
      );
    }

    final lim = limit.clamp(1, 500);
    String steps(String key, [String where = '']) => '''
      (SELECT jsonb_agg(DISTINCT jsonb_build_object(
          'route', t->>'route',
          'screenName', COALESCE(t->>'screenName', t->'data'->>'screenName'),
          'navigationType', COALESCE(t->>'navigationType', t->>'navType', t->'data'->>'navigationType'),
          'at', COALESCE(t->>'at', t->>'timestamp')))
       FROM s,
       jsonb_array_elements(CASE WHEN jsonb_typeof(s.p->'$key') = 'array' THEN s.p->'$key' ELSE '[]'::jsonb END) t
       WHERE s.n <= @lim AND jsonb_typeof(t) = 'object' $where)''';

    final rows = await conn.execute(
      Sql.named('''
        WITH s AS MATERIALIZED (
          SELECT e.*, d.p, row_number() OVER (ORDER BY e.occurred_at ASC) AS n
          FROM (
            SELECT id, type, occurred_at, message, country, level, route,
                   status_code, category, content_type, issue_id, payload, received_at
            FROM events
            WHERE project_id = @pid AND session_id = @sid AND $sqlHideSessionHeartbeat
            ORDER BY occurred_at ASC
            LIMIT @lim::int + 1
          ) e
          CROSS JOIN LATERAL (SELECT ${_payload('e')} AS p OFFSET 0) d
        )
        SELECT s.id, s.type, s.occurred_at, s.message, s.country,
               COALESCE(s.level, s.p->>'level') AS level,
               COALESCE(s.route, s.p->'screen'->>'currentRoute') AS route,
               COALESCE(s.p->'network'->>'url', s.p->'network'->>'path') AS network_url,
               COALESCE(s.status_code::text, s.p->'network'->>'statusCode') AS status_code,
               COALESCE(s.category, s.p->>'category') AS category,
               s.content_type,
               jsonb_build_object(
                 'network', CASE WHEN jsonb_typeof(s.p->'network') = 'object' THEN jsonb_build_object(
                   'method', s.p->'network'->'method',
                   'durationMs', s.p->'network'->'durationMs',
                   'contentType', s.p->'network'->'contentType',
                   'content-type', s.p->'network'->'content-type',
                   'error', s.p->'network'->'error',
                   'errorType', s.p->'network'->'errorType',
                   'hasResponse', s.p->'network'->'hasResponse',
                   'failure', s.p->'network'->'failure',
                   'readable', jsonb_build_object('failureKind', s.p->'network'->'readable'->'failureKind'),
                   'traceId', s.p->'network'->'traceId',
                   'deviceOnline', s.p->'network'->'deviceOnline',
                   'headerType', (
                     SELECT h.value FROM jsonb_each_text(
                       CASE WHEN jsonb_typeof(s.p->'network'->'response'->'headers') = 'object'
                            THEN s.p->'network'->'response'->'headers' ELSE '{}'::jsonb END) h
                     WHERE lower(h.key) = 'content-type' LIMIT 1)
                 ) END,
                 'screen', s.p->'screen',
                 'action', CASE WHEN jsonb_typeof(s.p->'action') = 'object'
                                THEN jsonb_build_object('name', s.p->'action'->'name')
                                ELSE s.p->'action' END,
                 'traceId', s.p->'traceId',
                 'deviceOnline', s.p->'device'->'isOnline',
                 'errorType', COALESCE(s.p->>'errorType', s.p->>'exceptionType', s.p->>'exception'),
                 'reason', s.p->'reason',
                 'startedAt', s.p->'startedAt',
                 'sessionStartedAt', s.p->'session'->'startedAt'
               ) AS extra,
               i.status, i.title, s.p->'network'->>'url' IS NULL,
               CASE WHEN s.n = 1 THEN ${steps('screenTrail')} END AS trail,
               CASE WHEN s.n = 1 THEN ${steps('breadcrumbs', "AND t->>'type' = 'navigation'")} END AS crumbs
        FROM s
        LEFT JOIN issues i ON i.id = s.issue_id AND i.project_id = @pid
        ORDER BY s.n
      '''),
      parameters: {'pid': projectId, 'sid': sessionId, 'lim': lim},
    );

    final rules = IssueRules.fromSettings(settings);
    final keys = mergeExtraKeys(settings: settings);
    String? text(Object? v) {
      if (v == null || v is Map || v is List) return null;
      final s = v.toString().trim();
      return s.isEmpty ? null : redactText(s, extraKeys: keys);
    }

    String? urlText(Object? v) {
      if (v == null || v is Map || v is List) return null;
      final s = v.toString().trim();
      if (s.isEmpty) return null;
      return redactUrl(s, extraKeys: keys);
    }

    bool? flag(Object? v) => switch (v) {
          bool b => b,
          'true' => true,
          'false' => false,
          _ => null,
        };

    final events = <Map<String, dynamic>>[];
    for (final r in rows.take(lim)) {
      final event = _compactEventRow(r);
      if (event['networkUrl'] is String) {
        event['networkUrl'] =
            redactUrl(event['networkUrl'] as String, extraKeys: keys);
      }
      if (event['message'] is String) {
        event['message'] =
            redactText(event['message'] as String, extraKeys: keys);
      }
      if (event['route'] is String) {
        event['route'] = redactUrl(event['route'] as String, extraKeys: keys);
      }
      final extra = _asMap(_jsonField(r[11]));
      final network = _asMap(extra['network']);
      final screen = _asMap(extra['screen']);
      final action = extra['action'];
      final http = r[1] == 'network' || event['networkUrl'] != null;
      final rawDuration = network['durationMs'];
      final duration = rawDuration is num
          ? rawDuration
          : num.tryParse('${rawDuration ?? ''}'.trim());
      final error = network['error'] is Map
          ? text(_asMap(network['error'])['message'])
          : text(network['error']);
      final online =
          flag(network['deviceOnline']) ?? flag(extra['deviceOnline']);
      final ignored = r[12] == 'ignored' ||
          (rules.ignoresAnything &&
              rules.ignoreReason(
                    texts: [r[13]?.toString(), r[3]?.toString(), error],
                    culprit: r[1] == 'network' ? r[6]?.toString() : null,
                  ) !=
                  null);
      final screenName = text(screen['screenName']);
      events.add({
        ...event,
        'method': text(network['method']),
        'durationMs':
            duration != null && duration.isFinite && duration.abs() < 1e12
                ? duration.round()
                : null,
        'contentType': text(r[10]) ??
            text(network['contentType']) ??
            text(network['content-type']) ??
            text(network['headerType']),
        'error': error,
        'errorType': text(network['errorType']) ?? text(extra['errorType']),
        'hasResponse': flag(network['hasResponse']),
        'failureKind': http
            ? text(inferNetworkFailureKind({
                ...network,
                'statusCode': event['statusCode'],
                'hasResponse': flag(network['hasResponse']),
              }))
            : null,
        'traceId': text(network['traceId']) ?? text(extra['traceId']),
        if (online != null) 'deviceOnline': online,
        'screenRoute': text(screen['currentRoute']) ?? screenName,
        'screenName': screenName,
        'actionName': action is Map ? text(action['name']) : null,
        'sessionAction': action is String ? text(action) : null,
        if (ignored) 'ignoredByProject': true,
        if (_previousSessionEnd(r[1]?.toString(), action, extra))
          'previousSessionEnd': true,
      });
    }

    var trail = rows.isEmpty ? null : _jsonField(rows.first[15]);
    if (trail is! List || trail.isEmpty) {
      trail = rows.isEmpty ? null : _jsonField(rows.first[16]);
    }
    final seen = <String>{};
    final screenTrail = <({DateTime at, Map<String, dynamic> step})>[];
    if (trail is List) {
      for (final raw in trail) {
        final t = _asMap(raw);
        final at = DateTime.tryParse('${t['at'] ?? ''}')?.toUtc();
        final route = urlText(t['route']) ?? text(t['route']);
        final screenName = text(t['screenName']);
        if (at == null || (route == null && screenName == null)) continue;
        final nav = text(t['navigationType']);
        final iso = at.toIso8601String();
        if (!seen.add('${route ?? screenName}|$iso|$nav')) continue;
        screenTrail.add((
          at: at,
          step: {
            'route': route,
            'screenName': screenName,
            'navigationType': nav,
            'at': iso,
          },
        ));
      }
    }
    screenTrail.sort((a, b) => a.at.compareTo(b.at));

    return (
      events: events,
      truncated: rows.length > lim,
      screenTrail: [for (final t in screenTrail) t.step],
      timelineConfig: timelineConfig,
    );
  }

  Future<Map<String, dynamic>> sdkHealth(String projectId,
      {TimeWindow? window}) async {
    return db.timed(
        '3s', (conn) => _sdkHealth(conn, projectId, window: window));
  }

  Future<Map<String, dynamic>> _sdkHealth(Session conn, String projectId,
      {TimeWindow? window}) async {
    final w = window ?? TimeWindow.lastDays(7);
    if (rollupReads) {
      final rows = await conn.execute(
        Sql.named('''
          SELECT
            COALESCE(SUM(events), 0)::int,
            COALESCE(SUM(sessions), 0)::int,
            COALESCE(SUM(network_total), 0)::int,
            COALESCE(SUM(errors), 0)::int,
            COALESCE(SUM(crashes), 0)::int,
            COALESCE(SUM(network_success), 0)::int
          FROM rollup_project_hour
          WHERE project_id = @pid
            AND (@since::timestamptz IS NULL OR device_hour >= date_trunc('hour', @since::timestamptz))
            AND (@until::timestamptz IS NULL OR device_hour < @until::timestamptz)
        '''),
        parameters: {'pid': projectId, ...timeParams(w)},
      );
      int n(dynamic v) => v == null ? 0 : (v is int ? v : (v as num).toInt());
      final t = rows.first;
      final total = n(t[0]);
      final sessions = n(t[1]);
      final network = n(t[2]);
      final errors = n(t[3]);
      final crashes = n(t[4]);
      final success = n(t[5]);
      return {
        'total': total,
        'withSession': 0,
        'withInstall': 0,
        'withScreenTrail': 0,
        'withNavigationType': 0,
        'withSessionPct': 0,
        'withInstallPct': 0,
        'withScreenTrailPct': 0,
        'withNavigationTypePct': 0,
        'byLevel': {
          if (success > 0) 'success': success,
          if (errors > 0) 'error': errors,
        },
        'byType': {
          if (network > 0) 'network': network,
          if (sessions > 0) 'session': sessions,
          if (errors - crashes > 0) 'error': errors - crashes,
          if (crashes > 0) 'crash': crashes,
        },
        'hints': [
          if (total == 0)
            'No events in this period — verify the app DSN and ingest key.',
        ],
      };
    }
    // Full SDK health scans JSON on every event — too slow for Overview. Use a cheap signal.
    if (preferIdentityRollups(w)) {
      // Skip expensive JSON coverage scan on Overview (was a major wait).
      return const <String, dynamic>{};
    }
    final tp = timeParams(w);

    final totals = await conn.execute(
      Sql.named('''
        SELECT
          COUNT(*)::int,
          COUNT(*) FILTER (WHERE session_id IS NOT NULL AND session_id <> '')::int,
          COUNT(*) FILTER (WHERE install_id IS NOT NULL AND install_id <> '')::int,
          COUNT(*) FILTER (
            WHERE jsonb_array_length(COALESCE(${_payload()}->'screenTrail', ${_payload()}->'breadcrumbs', '[]'::jsonb)) > 0
          )::int,
          COUNT(*) FILTER (
            WHERE EXISTS (
              SELECT 1
              FROM jsonb_array_elements(COALESCE(${_payload()}->'screenTrail', ${_payload()}->'breadcrumbs', '[]'::jsonb)) elem
              WHERE COALESCE(elem->>'navigationType', elem->>'navType', elem->>'transition', elem->>'action') IS NOT NULL
            )
          )::int
        FROM events
        WHERE project_id = @pid
          AND $sqlHideSessionHeartbeat
          AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
      '''),
      parameters: {'pid': projectId, ...tp},
    );

    final levels = await conn.execute(
      Sql.named('''
        SELECT
          LOWER(COALESCE(NULLIF(payload->>'level', ''),
            CASE type WHEN 'log' THEN 'info' WHEN 'span' THEN 'info' ELSE 'error' END
          )) AS level,
          COUNT(*)::int
        FROM events
        WHERE project_id = @pid
          AND $sqlHideSessionHeartbeat
          AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
        GROUP BY 1 ORDER BY 2 DESC
      '''),
      parameters: {'pid': projectId, ...tp},
    );

    final types = await conn.execute(
      Sql.named('''
        SELECT type, COUNT(*)::int
        FROM events
        WHERE project_id = @pid
          AND $sqlHideSessionHeartbeat
          AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
        GROUP BY type ORDER BY 2 DESC
      '''),
      parameters: {'pid': projectId, ...tp},
    );

    int n(dynamic v) => v == null ? 0 : (v is int ? v : (v as num).toInt());
    double pct(int part, int total) =>
        total == 0 ? 100 : (part * 1000 / total).round() / 10;

    final t = totals.first;
    final total = n(t[0]);
    final withSession = n(t[1]);
    final withInstall = n(t[2]);
    final withTrail = n(t[3]);
    final withNav = n(t[4]);

    final hints = <String>[];
    if (total == 0) {
      hints
          .add('No events in this period — verify the app DSN and ingest key.');
    } else {
      if (pct(withSession, total) < 80) {
        hints.add(
            '${pct(withSession, total)}% of events have session_id — SDK should attach sessionId on every event.');
      }
      if (pct(withInstall, total) < 80) {
        hints.add(
            '${pct(withInstall, total)}% of events have install_id — needed for guest → logged-in merge.');
      }
      if (pct(withTrail, total) < 50) {
        hints.add(
            '${pct(withTrail, total)}% include screenTrail — enable navigation tracking in SDK settings.');
      }
      if (pct(withNav, total) < 40 && withTrail > 0) {
        hints.add(
            '${pct(withNav, total)}% of trails include navigationType — update SDK screenTrail steps.');
      }
      final byLevel = {for (final r in levels) r[0] as String: n(r[1])};
      if ((byLevel['success'] ?? 0) == 0 && (byLevel['info'] ?? 0) == 0) {
        hints.add(
            'No info/success logs — check enabledLevels and networkLogScope in project settings.');
      }
    }

    return {
      'total': total,
      'withSession': withSession,
      'withInstall': withInstall,
      'withScreenTrail': withTrail,
      'withNavigationType': withNav,
      'withSessionPct': pct(withSession, total),
      'withInstallPct': pct(withInstall, total),
      'withScreenTrailPct': pct(withTrail, total),
      'withNavigationTypePct': pct(withNav, total),
      'byLevel': {for (final r in levels) r[0] as String: n(r[1])},
      'byType': {for (final r in types) r[0] as String: n(r[1])},
      'hints': hints,
    };
  }

  Map<String, dynamic> _compactEventRow(ResultRow r, {String? highlightId}) => {
        'id': r[0],
        'type': r[1],
        'occurredAt': (r[2] as DateTime).toUtc().toIso8601String(),
        'message': r[3],
        'country': r[4],
        'level': r[5],
        'route': r[6],
        'networkUrl': r[7],
        'statusCode': r[8]?.toString(),
        'category': r[9],
        if (highlightId != null) 'isCurrent': r[0] == highlightId,
      };

  Future<Map<String, dynamic>> _projectSettings(
      Session conn, String projectId) async {
    final rows = await conn.execute(
      Sql.named('SELECT settings FROM projects WHERE id = @id'),
      parameters: {'id': projectId},
    );
    return _asMap(rows.firstOrNull?[0]);
  }

  Future<({List<String>? ids, String? textQ})> _sessionSearchIds(
    String projectId,
    String? q,
    TimeWindow w,
  ) async {
    final parsed = parseSessionSearchQuery(q);
    if (parsed == null) return (ids: null, textQ: q);
    try {
      final rows = await db.search(q, (s) async {
        if (parsed.fullId) {
          return s.execute(
            Sql.named('''
              SELECT id FROM app_sessions
              WHERE project_id = @pid AND id = @id
              LIMIT 1
            '''),
            parameters: {'pid': projectId, 'id': parsed.prefix},
          );
        }
        final since = w.since == null
            ? null
            : DateTime.parse(w.since!)
                .toUtc()
                .subtract(const Duration(hours: 24))
                .toIso8601String();
        return s.execute(
          Sql.named('''
            SELECT id FROM app_sessions
            WHERE project_id = @pid
              AND (@since::timestamptz IS NULL OR started_at >= @since::timestamptz)
              AND (@until::timestamptz IS NULL OR started_at < @until::timestamptz)
              AND id LIKE @like ESCAPE '\\'
            LIMIT 21
          '''),
          parameters: {
            'pid': projectId,
            'since': since,
            'until': w.until,
            'like': sqlLikePrefix(parsed.prefix),
          },
        );
      });
      if (rows.length > 20) {
        throw SessionPrefixException(
            'Session id prefix matches too many sessions; enter a longer prefix');
      }
      final ids = [for (final r in rows) r[0] as String];
      if (ids.isNotEmpty) return (ids: ids, textQ: null);
      if (parsed.explicit) return (ids: const <String>[], textQ: null);
      return (ids: null, textQ: q);
    } on SearchTimeoutException {
      rethrow;
    }
  }

  Map<String, dynamic> _emptyEventPage({
    required String view,
    required int lim,
    required int off,
  }) =>
      {
        'view': view,
        'events': const <Map<String, dynamic>>[],
        'groups': const <Map<String, dynamic>>[],
        'total': 0,
        'limit': lim,
        'offset': off,
        'hasMore': false,
      };

  void _annotateNetworkRow(
    Map<String, dynamic> e, {
    required ProjectSdkConfig sdk,
    required Set<String> ignored,
  }) {
    final type = e['type']?.toString() ?? '';
    if (type == 'crash' || type == 'error') return;
    if (type != 'network' && type != 'span') return;
    final url = e['networkUrl']?.toString() ?? e['route']?.toString();
    final method = e['method']?.toString();
    final status = int.tryParse('${e['statusCode'] ?? ''}');
    final failureKind =
        e['failureKind']?.toString() ?? e['faultKind']?.toString();
    final expected = matchExpectedNetworkResponse(
      rules: sdk.expectedNetworkRules,
      method: method,
      url: url,
      statusCode: status,
      failureKind: failureKind,
    );
    final route = normalizeRoute(url ?? '');
    final ignoredEndpoint = route.isNotEmpty && ignored.contains(route);
    final ignoreStatus = status != null &&
        (sdk.networkIgnoreStatusCodes ?? const []).contains(status);
    if (expected != null) {
      e['isExpected'] = true;
      final label = expected.displayLabel;
      if (label.isNotEmpty) e['expectedLabel'] = label;
    }
    if (ignoredEndpoint || ignoreStatus) e['isIgnored'] = true;
    final network = <String, dynamic>{
      if (status != null) 'statusCode': status,
      if (method != null) 'method': method,
      if (url != null) 'url': url,
      if (failureKind != null) 'failureKind': failureKind,
    };
    final fault = expected != null
        ? expectedNetworkFaultInfo(note: expected.displayLabel)
        : classifyNetworkFault(network,
            faultOverrides: sdk.networkFaultOverrides);
    e['faultClass'] = fault.faultClass.name;
    e['faultLabel'] = fault.label;
    e['displayFaultKind'] = fault.kind;
  }

  void _redactListFields(Map<String, dynamic> e, Set<String> keys) {
    for (final field in [
      'message',
      'route',
      'networkUrl',
      'title',
      'matchSnippet',
    ]) {
      final v = e[field];
      if (v is! String || v.isEmpty) continue;
      e[field] =
          field == 'message' || field == 'title' || field == 'matchSnippet'
              ? redactText(v, extraKeys: keys)
              : redactUrl(v, extraKeys: keys);
    }
  }

  Future<void> _annotateGroupedExpected(
    Session conn, {
    required String projectId,
    required List<Map<String, dynamic>> groups,
    required TimeWindow w,
    required ProjectSdkConfig sdk,
    required Set<String> ignored,
    required Set<String> keys,
  }) async {
    final ids = [
      for (final g in groups)
        if (g['sampleEventId'] != null) g['sampleEventId'].toString(),
    ];
    if (ids.isEmpty) return;
    final rows = await conn.execute(
      Sql.named('''
        SELECT id, type, route,
               COALESCE(status_code::text, payload->'network'->>'statusCode'),
               payload->'network'->>'method',
               payload->'network'->>'url',
               payload->'network'->'readable'->>'faultKind'
        FROM events
        WHERE project_id = @pid
          AND id = ANY(@ids::text[])
          AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
      '''),
      parameters: {
        'pid': projectId,
        'ids': ids,
        ...timeParams(w),
      },
    );
    final byId = {
      for (final r in rows)
        r[0].toString(): {
          'type': r[1],
          'route': r[2],
          'statusCode': r[3]?.toString(),
          'method': r[4],
          'networkUrl': r[5] ?? r[2],
          'faultKind': r[6],
        }
    };
    for (final g in groups) {
      _redactListFields(g, keys);
      if (g['type']?.toString() != 'network' || g['issueId'] != null) continue;
      final sample = byId[g['sampleEventId']?.toString()];
      if (sample == null) continue;
      _annotateNetworkRow(sample, sdk: sdk, ignored: ignored);
      if (sample['isExpected'] == true) {
        g['isExpected'] = true;
        if (sample['expectedLabel'] != null) {
          g['expectedLabel'] = sample['expectedLabel'];
        }
      }
      if (sample['isIgnored'] == true) g['isIgnored'] = true;
    }
  }

  Future<Map<String, dynamic>> listEvents(
    String projectId, {
    int limit = 50,
    int offset = 0,
    String? type,
    String? level,
    String? category,
    String? q,
    String? country,
    String? environment,
    String? appVersion,
    String? deviceName,
    int? days,
    TimeWindow? window,

    /// `focus` | `all` (default) | `grouped`
    String view = 'all',

    /// Drill into one Grouped bucket (forces flat event list).
    String? groupKey,
    String? cursor,
    String? userId,
  }) async {
    final conn = await db.connect();
    final w =
        window ?? (days == null ? TimeWindow.all : TimeWindow.lastDays(days));
    final kind = type;
    final uid = userId?.trim();
    final hasUser = uid != null && uid.isNotEmpty;
    final lim = limit.clamp(1, 100);
    final off = offset < 0 ? 0 : offset;
    final normalizedView = switch (view.toLowerCase()) {
      'all' || 'grouped' => view.toLowerCase(),
      _ => 'focus',
    };
    final grouped =
        normalizedView == 'grouped' && (groupKey == null || groupKey.isEmpty);
    final focus =
        normalizedView == 'focus' && (groupKey == null || groupKey.isEmpty);
    final groupKeyExpr = sqlEventGroupKey(payload: _payload());
    final isWaf = kind == 'waf';
    final promoted = (await db.ensureSchema()).networkColsReady;
    final cur = parseEventCursor(cursor);

    List<int> wafCodes = const [];
    List<String> wafTypes = const [];
    List<String> wafEnvs = const [];
    List<String> wafVers = const [];
    Map<String, dynamic>? wafClient;
    final settings = await _projectSettings(conn, projectId);
    final extraKeys = mergeExtraKeys(settings: settings);
    final sdk = ProjectRemoteConfig.fromSettings(settings).sdk.resolved();
    final ignored = {
      for (final e
          in (_frictionFromSettings(settings)['ignoredEndpoints'] as List? ??
              const []))
        normalizeRoute('$e'),
    }..remove('');
    final sessionSearch = await _sessionSearchIds(projectId, q, w);
    if (sessionSearch.ids != null && sessionSearch.ids!.isEmpty) {
      return _emptyEventPage(
          view: grouped ? 'grouped' : normalizedView, lim: lim, off: off);
    }
    final textQ = sessionSearch.textQ;
    final sessionIds = sessionSearch.ids;
    if (isWaf) {
      final waf = WafRejectConfig.fromJson(
        settings['waf'] is Map
            ? Map<String, dynamic>.from(settings['waf'] as Map)
            : null,
      ).resolved();
      wafClient = waf.toJson();
      wafCodes = List<int>.from(waf.statusCodes ?? const []);
      wafTypes = List<String>.from(waf.contentTypes ?? const []);
      wafEnvs = List<String>.from(waf.environments ?? const []);
      wafVers = List<String>.from(waf.appVersions ?? const []);
    }

    final filters = '''
        FROM events WHERE project_id = @pid
          AND $sqlHideSessionHeartbeat
          ${focus && !isWaf ? 'AND $sqlFocusWorthyEvent' : ''}
          AND (
            @kind::text IS NULL
            OR (@kind::text = 'errors' AND ${sqlIsErrorEvent()})
            -- Expected-response exclusion is applied at read time only: events.route
            -- is host+path and rules use normalized paths, so a pre-page SQL filter
            -- cannot match status+method+route reliably without hiding other 404s.
            OR (@kind::text = 'waf' AND ${sqlIsWafRejectEvent(statusCodes: wafCodes, contentTypes: wafTypes, promoted: promoted, payload: _payload())})
            OR (@kind::text <> 'errors' AND @kind::text <> 'waf' AND type = @kind::text)
          )
          ${isWaf ? sqlWafSettingsFacets(environments: wafEnvs, appVersions: wafVers) : ''}
          AND (
            @level::text IS NULL
            OR LOWER(COALESCE(NULLIF(level, ''), NULLIF(${_payload()}->>'level', ''),
                CASE type WHEN 'log' THEN 'info' WHEN 'span' THEN 'info' ELSE 'error' END
              )) = LOWER(@level::text)
          )
          AND (@category::text IS NULL OR COALESCE(category, ${_payload()}->>'category') = @category::text)
          AND (@q::text IS NULL OR ${sqlSearchMatch(sqlEventSearchText())})
          AND (@sids::text[] IS NULL OR session_id = ANY(@sids::text[]))
          AND (@country::text IS NULL OR country = @country::text)
          ${hasUser ? 'AND $userOrGuestEventsSql' : ''}
          ${sqlEventFacetFilters()}
          AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
          AND (@groupKey::text IS NULL OR ($groupKeyExpr) = @groupKey::text)
          AND (@ct::timestamptz IS NULL OR (occurred_at, id) < (@ct::timestamptz, @cid::text))
    ''';
    final params = {
      'pid': projectId,
      'kind': kind,
      'level': level,
      'category': category,
      'q': textQ,
      'sids': sessionIds,
      'country': country,
      'env': environment,
      'ver': appVersion,
      'device': deviceName,
      'groupKey': groupKey,
      'ct': cur?.at,
      'cid': cur?.id,
      if (hasUser) 'uid': uid,
      ...timeParams(w),
    };

    if (grouped) {
      Future<Result> loadGroups(Session s) => s.execute(
            Sql.named('''
          SELECT
            ($groupKeyExpr) AS group_key,
            COUNT(*)::int AS event_count,
            MAX(occurred_at) AS last_seen_at,
            MIN(occurred_at) AS first_seen_at,
            (ARRAY_AGG(type ORDER BY occurred_at DESC))[1] AS type,
            (ARRAY_AGG(COALESCE(NULLIF(payload->>'action', ''), NULLIF(message, ''), type) ORDER BY occurred_at DESC))[1] AS title,
            (ARRAY_AGG(id ORDER BY occurred_at DESC))[1] AS sample_event_id,
            (ARRAY_AGG(payload->>'level' ORDER BY occurred_at DESC))[1] AS level,
            (ARRAY_AGG(payload->>'category' ORDER BY occurred_at DESC))[1] AS category,
            (ARRAY_AGG(issue_id ORDER BY occurred_at DESC))[1] AS issue_id
          $filters
          GROUP BY ($groupKeyExpr)
          HAVING (@gct::timestamptz IS NULL OR (MAX(occurred_at), ($groupKeyExpr)) < (@gct::timestamptz, @gcid::text))
          ORDER BY last_seen_at DESC, group_key DESC
          LIMIT @lim
        '''),
            parameters: {
              ...params,
              'lim': lim + 1,
              'ct': null,
              'cid': null,
              'gct': cur?.at,
              'gcid': cur?.id
            },
          );
      final rows = (textQ != null && textQ.isNotEmpty)
          ? await db.search(textQ, loadGroups)
          : await db.timed('5s', loadGroups);
      final hasMore = rows.length > lim;
      final pageRows = hasMore ? rows.sublist(0, lim) : rows;
      final groups = pageRows.map((r) {
        final key = r[0] as String? ?? '';
        final title = r[5]?.toString() ?? key;
        return {
          'key': key,
          'count': r[1],
          'lastSeenAt': (r[2] as DateTime).toUtc().toIso8601String(),
          'firstSeenAt': (r[3] as DateTime).toUtc().toIso8601String(),
          'type': r[4],
          'title': title,
          'sampleEventId': r[6],
          'level': r[7],
          'category': r[8],
          'issueId': r[9],
        };
      }).toList();
      await _annotateGroupedExpected(
        conn,
        projectId: projectId,
        groups: groups,
        w: w,
        sdk: sdk,
        ignored: ignored,
        keys: extraKeys,
      );
      return {
        'view': 'grouped',
        'events': const <Map<String, dynamic>>[],
        'groups': groups,
        'total': off + groups.length + (hasMore ? 1 : 0),
        'limit': lim,
        'offset': off,
        'hasMore': hasMore,
        if (hasMore && groups.isNotEmpty)
          'nextCursor': encodeEventCursor(
            DateTime.parse(groups.last['lastSeenAt'] as String),
            groups.last['key'] as String,
          ),
        if (wafClient != null) 'waf': wafClient,
      };
    }

    // Skip COUNT(*) over 30d of events — that alone was multi-second. Use limit+1.
    // Without a text query this is an index read on events_project_time_nohb.
    // A seq scan of the bloated heap (search-text backfill) blows the 30s cap.
    Future<Result> loadRows(Session s) => s.execute(
          Sql.named('''
        SELECT id, type, occurred_at, issue_id, user_id, release, country, message,
               platform, environment, app_version,
               COALESCE(route, payload->'screen'->>'currentRoute') AS route,
               COALESCE(${_payload()}->'device'->>'deviceName', ${_payload()}->'device'->>'model') AS device_name,
               ${_payload()}->'network'->>'url' AS network_url,
               payload->'network'->>'statusCode' AS status_code,
               payload->>'category' AS category,
               payload->>'level' AS level,
               ${_payload()}->'device'->>'buildNumber' AS build_number,
               payload->'network'->'readable'->>'faultKind' AS fault_kind,
               payload->'network'->'readable'->>'operationalError' AS operational_error,
               payload->'network'->>'method' AS method
        $filters
        ORDER BY occurred_at DESC, id DESC LIMIT @lim OFFSET @off
      '''),
          parameters: {...params, 'lim': lim + 1, 'off': cur == null ? off : 0},
        );
    final rows = (textQ != null && textQ.isNotEmpty)
        ? await db.search(textQ, loadRows)
        : await db.timed('5s', (s) async {
            if (!isWaf && !hasUser)
              await s.execute('SET LOCAL enable_seqscan = off');
            return loadRows(s);
          });
    final hasMore = rows.length > lim;
    final pageRows = hasMore ? rows.sublist(0, lim) : rows;
    final events = pageRows.map((r) {
      final ver = r[10] as String?;
      final build = r[17]?.toString();
      final faultKind = r[18]?.toString();
      final opErr = r[19]?.toString();
      final method = r[20]?.toString();
      return {
        'id': r[0],
        'type': r[1],
        'occurredAt': (r[2] as DateTime).toUtc().toIso8601String(),
        'issueId': r[3],
        'userId': r[4],
        'release': r[5],
        'country': r[6],
        'message': r[7],
        'platform': r[8],
        'environment': r[9],
        'appVersion':
            composeAppVersion(appVersion: ver, buildNumber: build) ?? ver,
        if (build != null && build.isNotEmpty) 'buildNumber': build,
        'route': r[11],
        'deviceName': r[12],
        'networkUrl': r[13],
        'statusCode': r[14]?.toString(),
        'category': r[15],
        'level': r[16],
        if (method != null && method.isNotEmpty) 'method': method,
        if (faultKind != null && faultKind.isNotEmpty) 'faultKind': faultKind,
        if (opErr != null && opErr.isNotEmpty)
          'operationalError': opErr != 'false',
      };
    }).toList();
    for (final e in events) {
      _annotateNetworkRow(e, sdk: sdk, ignored: ignored);
      _redactListFields(e, extraKeys);
    }
    return {
      'view': groupKey != null && groupKey.isNotEmpty ? 'all' : normalizedView,
      'events': events,
      'groups': const <Map<String, dynamic>>[],
      'total': off + events.length + (hasMore ? 1 : 0),
      'limit': lim,
      'offset': off,
      'hasMore': hasMore,
      if (hasMore && events.isNotEmpty)
        'nextCursor': encodeEventCursor(
          DateTime.parse(events.last['occurredAt'] as String),
          events.last['id'] as String,
        ),
      if (wafClient != null) 'waf': wafClient,
    };
  }

  /// Advanced search over `events.search_text` (`events_search_text_trgm`).
  Future<Map<String, dynamic>> searchLogs(
    String projectId, {
    required String q,
    int limit = 50,
    int offset = 0,
    TimeWindow? window,
    String? cursor,
  }) async {
    final query = q.trim();
    final needle = query.toLowerCase();
    final lim = limit.clamp(1, 100);
    final off = offset < 0 ? 0 : offset;
    final w = window ?? TimeWindow.lastDays(7);
    final until = w.until ?? '9999-12-31T00:00:00.000Z';
    final since = w.since ?? '1970-01-01T00:00:00.000Z';
    final cur = parseEventCursor(cursor);
    final conn = await db.connect();
    final settings = await _projectSettings(conn, projectId);
    final extraKeys = mergeExtraKeys(settings: settings);
    final sdk = ProjectRemoteConfig.fromSettings(settings).sdk.resolved();
    final ignored = {
      for (final e
          in (_frictionFromSettings(settings)['ignoredEndpoints'] as List? ??
              const []))
        normalizeRoute('$e'),
    }..remove('');
    final sessionSearch = await _sessionSearchIds(projectId, query, w);
    if (sessionSearch.ids != null && sessionSearch.ids!.isEmpty) {
      return {
        'events': const <Map<String, dynamic>>[],
        'total': 0,
        'limit': lim,
        'offset': off,
        'hasMore': false,
      };
    }
    final textQ = sessionSearch.textQ;
    final sessionIds = sessionSearch.ids;
    Future<Result> loadSearch(Session s) => s.execute(
          Sql.named('''
        SELECT id, type, occurred_at, user_id, message,
               COALESCE(route, payload->'screen'->>'currentRoute'),
               COALESCE(${_payload()}->'device'->>'deviceName', ${_payload()}->'device'->>'model'),
               ${_payload()}->'network'->>'url',
               payload->'network'->>'statusCode',
               payload->>'level',
               payload->>'category',
               platform, environment, app_version,
               search_text,
               payload->'network'->>'method',
               payload->'network'->'readable'->>'faultKind'
        FROM events
        WHERE project_id = @pid
          AND $sqlHideSessionHeartbeat
          AND (@q::text IS NULL OR search_text ILIKE '%' || @q::text || '%')
          AND (@sids::text[] IS NULL OR session_id = ANY(@sids::text[]))
          AND occurred_at >= @since::timestamptz
          AND occurred_at < @until::timestamptz
          AND (@ct::timestamptz IS NULL OR (occurred_at, id) < (@ct::timestamptz, @cid::text))
        ORDER BY occurred_at DESC, id DESC
        LIMIT @lim OFFSET @off
      '''),
          parameters: {
            'pid': projectId,
            'q': textQ,
            'sids': sessionIds,
            'since': since,
            'until': until,
            'ct': cur?.at,
            'cid': cur?.id,
            'lim': lim + 1,
            'off': cur == null ? off : 0,
          },
        );
    final rows = (textQ != null && textQ.isNotEmpty)
        ? await db.search(query, loadSearch)
        : await db.timed('5s', loadSearch);
    final hasMore = rows.length > lim;
    final pageRows = hasMore ? rows.sublist(0, lim) : rows;
    final events = [
      for (final r in pageRows)
        {
          'id': r[0],
          'type': r[1],
          'occurredAt': (r[2] as DateTime).toUtc().toIso8601String(),
          'userId': r[3],
          'message': r[4],
          'route': r[5],
          'deviceName': r[6],
          'networkUrl': r[7],
          'statusCode': r[8]?.toString(),
          'level': r[9],
          'category': r[10],
          'platform': r[11],
          'environment': r[12],
          'appVersion': r[13],
          'matchSnippet': _jsonSearchSnippet(r[14]?.toString() ?? '', needle),
          if (r[15] != null) 'method': r[15].toString(),
          if (r[16] != null) 'faultKind': r[16].toString(),
        },
    ];
    for (final e in events) {
      _annotateNetworkRow(e, sdk: sdk, ignored: ignored);
      _redactListFields(e, extraKeys);
    }
    return {
      'events': events,
      'total': off + events.length + (hasMore ? 1 : 0),
      'limit': lim,
      'offset': off,
      'hasMore': hasMore,
      if (hasMore && events.isNotEmpty)
        'nextCursor': encodeEventCursor(
          DateTime.parse(events.last['occurredAt'] as String),
          events.last['id'] as String,
        ),
    };
  }

  static const _searchTextLock = 842150451;
  static const _searchTextBackfill = 'event_search_text_narrow';

  /// One batch of historical events. Returns -1 when the index is not ready yet
  /// or another process holds the lock.
  ///
  /// Uses its own connection so this rewrite cannot occupy a dashboard pool
  /// slot. Waits until `events_search_text_trgm` is valid so it does not write
  /// the table while that index is still building.
  Future<int> backfillSearchText({int limit = 20}) async {
    final conn = await Connection.open(
      db.endpoint,
      settings: const ConnectionSettings(sslMode: SslMode.disable),
    );
    try {
      await conn.execute("SET statement_timeout = '8s'");
      final ready = await conn.execute('''
        SELECT i.indisvalid
        FROM pg_class c
        JOIN pg_index i ON i.indexrelid = c.oid
        WHERE c.relname = 'events_search_text_trgm'
      ''');
      if (ready.isEmpty || ready.first[0] != true) return -1;
      final lock =
          await conn.execute('SELECT pg_try_advisory_lock($_searchTextLock)');
      if (lock.first[0] != true) return -1;
      final rows = await conn.execute(
        Sql.named('''
          SELECT e.id, e.message, e.user_id, e.session_id, e.install_id, ${_payload('e')}, p.settings
          FROM events e
          JOIN projects p ON p.id = e.project_id
          WHERE e.search_text IS NULL
             OR char_length(e.search_text) > 1024
             OR e.search_text LIKE '%{%'
          LIMIT @lim
        '''),
        parameters: {'lim': limit},
      );
      if (rows.isEmpty) return 0;
      final updates = <({Object? id, String text})>[];
      for (final r in rows) {
        final raw = _jsonField(r[5]);
        final payload =
            raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
        updates.add((
          id: r[0],
          text: eventSearchText(
            payload,
            message: r[1]?.toString(),
            userId: r[2]?.toString(),
            sessionId: r[3]?.toString(),
            installId: r[4]?.toString(),
            identityMode: identityModeFromSettings(
              r[6] is Map
                  ? Map<String, dynamic>.from(r[6] as Map)
                  : const <String, dynamic>{},
            ),
          ),
        ));
      }
      await conn.runTx((tx) async {
        for (final row in updates) {
          await tx.execute(
            Sql.named('UPDATE events SET search_text = @t WHERE id = @id'),
            parameters: {'id': row.id, 't': row.text},
          );
        }
      });
      return rows.length;
    } finally {
      await conn.close();
    }
  }

  Future<void> markSearchTextBackfillDone() async {
    await db.pool.execute(
      Sql.named(
          'INSERT INTO backfills (name) VALUES (@n) ON CONFLICT (name) DO NOTHING'),
      parameters: {'n': _searchTextBackfill},
    );
  }

  Future<bool> searchTextBackfillPending() async {
    final rows = await db.pool.execute(
      Sql.named('SELECT 1 FROM backfills WHERE name = @n'),
      parameters: {'n': _searchTextBackfill},
    );
    return rows.isEmpty;
  }

  /// WAF rejects with curl + response body for branded PDF export (max 500).
  Future<Map<String, dynamic>> listWafExport(
    String projectId, {
    String? q,
    String? environment,
    String? appVersion,
    TimeWindow? window,
    int limit = 500,
  }) async {
    final conn = await db.connect();
    final project = await fetchProjectById(projectId);
    if (project == null) throw ArgumentError('Project not found');

    final w = window ?? TimeWindow.lastDays(7);
    final lim = limit.clamp(1, 500);

    final settingsRows = await conn.execute(
      Sql.named('SELECT settings FROM projects WHERE id = @id'),
      parameters: {'id': projectId},
    );
    final raw = settingsRows.isEmpty ? null : settingsRows.first[0];
    final settings =
        raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
    final waf = WafRejectConfig.fromJson(
      settings['waf'] is Map
          ? Map<String, dynamic>.from(settings['waf'] as Map)
          : null,
    ).resolved();
    final wafCodes = List<int>.from(waf.statusCodes ?? const []);
    final wafTypes = List<String>.from(waf.contentTypes ?? const []);
    final wafEnvs = List<String>.from(waf.environments ?? const []);
    final wafVers = List<String>.from(waf.appVersions ?? const []);
    final promoted = (await db.ensureSchema()).networkColsReady;

    final filters = '''
        FROM events WHERE project_id = @pid
          AND $sqlHideSessionHeartbeat
          AND ${sqlIsWafRejectEvent(statusCodes: wafCodes, contentTypes: wafTypes, promoted: promoted, payload: _payload())}
          ${sqlWafSettingsFacets(environments: wafEnvs, appVersions: wafVers)}
          AND (@q::text IS NULL OR ${sqlSearchMatch(sqlEventSearchText())})
          ${sqlEventFacetFilters(applyDevice: false)}
          AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
    ''';
    final params = {
      'pid': projectId,
      'q': q,
      'env': environment,
      'ver': appVersion,
      ...timeParams(w),
    };

    final rows = await db.timed(
        '8s',
        (s) => s.execute(
              Sql.named('''
        SELECT id, occurred_at,
               COALESCE(${_payload()}->'network'->>'url', ${_payload()}->'network'->>'path', '') AS url,
               ${promoted ? "COALESCE(status_code::text, ${_payload()}->'network'->>'statusCode')" : "${_payload()}->'network'->>'statusCode'"} AS status_code,
               ${_payload()}->'network'->>'curl' AS curl,
               COALESCE(
                 ${_payload()}->'network'->'response'->>'body',
                 ${_payload()}->'network'->>'responseBody',
                 ''
               ) AS response_body,
               COALESCE(
                 ${_payload()}->'network'->'response'->'headers'->>'cf-ray',
                 ${_payload()}->'network'->'response'->'headers'->>'CF-Ray',
                 ${_payload()}->'network'->>'traceId',
                 ''
               ) AS header_ray
        $filters
        ORDER BY occurred_at DESC
        LIMIT @lim
      '''),
              parameters: {...params, 'lim': lim + 1},
            ));
    final hasMore = rows.length > lim;
    final pageRows = hasMore ? rows.sublist(0, lim) : rows;

    final events = pageRows.map((r) {
      final body = r[5]?.toString() ?? '';
      final headerRay = r[6]?.toString() ?? '';
      return {
        'id': r[0],
        'occurredAt': (r[1] as DateTime).toUtc().toIso8601String(),
        'url': r[2]?.toString() ?? '',
        'statusCode': r[3]?.toString(),
        'curl': r[4]?.toString() ?? '',
        'responseBody': body.length > 8000 ? body.substring(0, 8000) : body,
        'requestId': extractWafRequestId(body,
            headerRay: headerRay.isEmpty ? null : headerRay),
      };
    }).toList();

    return {
      'projectId': projectId,
      'projectName': project['name'] ?? projectId,
      'from': w.since,
      'to': w.until,
      'total': events.length + (hasMore ? 1 : 0),
      'exported': events.length,
      'hasMore': hasMore,
      'events': events,
      'waf': waf.toJson(),
    };
  }

  Future<Map<String, dynamic>> projectOverview(String projectId,
      {int days = 1,
      TimeWindow? window,
      bool includeTrend = true,
      bool hideNoise = false}) async {
    return db.timed('3s', (conn) async {
      // Stale-session cleanup runs on ingest — skip on dashboard reads (was adding latency).
      final project = await fetchProjectById(projectId);
      if (project == null) throw ArgumentError('Project not found');

      final w = window ?? TimeWindow.lastDays(days);
      final tp = timeParams(w);
      final dp = dateParams(w);
      final periodDays = w.approximateDays;
      final useRollups = rollupReads || preferIdentityRollups(w);

      final stats = rollupReads && w.usesHourlyTrend
          ? await conn.execute(Sql.named(overviewHourSql),
              parameters: {'pid': projectId, ...tp})
          : useRollups
              ? await conn.execute(
                  Sql.named('''
              SELECT
                COALESCE(SUM(events_total), 0)::int,
                COALESCE(SUM(errors), 0)::int,
                COALESCE(SUM(crashes), 0)::int
              FROM daily_stats
              WHERE project_id = @pid
                AND (@fromDate::date IS NULL OR date >= @fromDate::date)
                AND (@untilDate::date IS NULL OR date < @untilDate::date)
            '''),
                  parameters: {'pid': projectId, ...dp},
                )
              : await conn.execute(
                  Sql.named('''
              SELECT
                COUNT(*)::int,
                COUNT(*) FILTER (WHERE ${sqlIsErrorEvent()})::int,
                COUNT(*) FILTER (WHERE type = 'crash')::int
              FROM events
              WHERE project_id = @pid
                AND $sqlHideSessionHeartbeat
                AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
                AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
            '''),
                  parameters: {'pid': projectId, ...tp},
                );

      final uniqueUsers = useRollups
          ? await conn.execute(
              Sql.named('''
              SELECT COUNT(DISTINCT user_id)::int
              FROM user_daily_stats
              WHERE project_id = @pid
                AND (@fromDate::date IS NULL OR date >= @fromDate::date)
                AND (@untilDate::date IS NULL OR date < @untilDate::date)
            '''),
              parameters: {'pid': projectId, ...dp},
            )
          : await conn.execute(
              Sql.named('''
              SELECT COUNT(DISTINCT user_id) FILTER (WHERE ${identifiedUserSql()})::int
              FROM events
              WHERE project_id = @pid
                AND $sqlHideSessionHeartbeat
                AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
                AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
            '''),
              parameters: {'pid': projectId, ...tp},
            );
      final s = stats.first;
      final uniqueUserCount = uniqueUsers.first[0];

      final openRows = await conn.execute(
        Sql.named('''
        SELECT ${_issueSelect()} FROM issues
        WHERE project_id = @pid AND status = 'open'
          ${hideNoise ? ' AND $sqlSignalIssue' : ''}
          AND (@since::timestamptz IS NULL OR last_seen_at >= @since::timestamptz)
          AND (@until::timestamptz IS NULL OR last_seen_at < @until::timestamptz)
      '''),
        parameters: {'pid': projectId, ...tp},
      );
      final openCount = openRows.length;
      final openAllTime = (await conn.execute(
        Sql.named(
            "SELECT COUNT(*)::int FROM issues WHERE project_id = @pid AND status = 'open'${hideNoise ? ' AND $sqlSignalIssue' : ''}"),
        parameters: {'pid': projectId},
      ))
          .first[0] as int;
      final highSeverity =
          openRows.where((r) => _issueSeverity(r).severity == 'high').length;
      final knownCount = (await conn.execute(
        Sql.named(
            "SELECT COUNT(*)::int FROM issues WHERE project_id = @pid AND ($sqlKnownIssue)"),
        parameters: {'pid': projectId},
      ))
          .first[0] as int;
      final settingsRows = await conn.execute(
        Sql.named('SELECT settings FROM projects WHERE id = @id'),
        parameters: {'id': projectId},
      );
      final rawSettings = settingsRows.firstOrNull?[0];
      final networkLogScope = _sdkConfig(rawSettings is Map
              ? Map<String, dynamic>.from(rawSettings)
              : const {})
          .networkLogScope;
      final latest = (await conn.execute(
        Sql.named('''
        WITH r AS ($_latestReleaseSql LIMIT 1)
        SELECT release, (SELECT COUNT(*)::int FROM issues WHERE project_id = @pid AND first_seen_at >= r.since) FROM r
      '''),
        parameters: {'pid': projectId},
      ))
          .firstOrNull;

      final sessions = await conn.execute(
        Sql.named('''
        SELECT
          (SELECT COUNT(*)::int FROM app_sessions
            WHERE project_id = @pid AND ended_at IS NULL
              AND COALESCE(last_seen_at, started_at) >= (now() AT TIME ZONE 'utc') - make_interval(mins => $_sessionIdleMinutes)),
          (SELECT AVG(duration_ms)::int FROM app_sessions
            WHERE project_id = @pid AND ended_at IS NOT NULL
              AND (@since::timestamptz IS NULL OR started_at >= @since::timestamptz)
              AND (@until::timestamptz IS NULL OR started_at < @until::timestamptz)),
          (SELECT COUNT(*)::int FROM app_sessions
            WHERE project_id = @pid AND ended_at IS NOT NULL
              AND (@since::timestamptz IS NULL OR started_at >= @since::timestamptz)
              AND (@until::timestamptz IS NULL OR started_at < @until::timestamptz))
      '''),
        parameters: {'pid': projectId, ...tp},
      );
      final sess = sessions.first;

      final countries = rollupReads && w.usesHourlyTrend
          ? await conn.execute(
              Sql.named('''
              SELECT country, SUM(events)::int AS c
              FROM rollup_project_hour
              WHERE project_id = @pid AND country <> ''
                AND (@since::timestamptz IS NULL OR device_hour >= date_trunc('hour', @since::timestamptz))
                AND (@until::timestamptz IS NULL OR device_hour < @until::timestamptz)
              GROUP BY country ORDER BY c DESC LIMIT 10
            '''),
              parameters: {'pid': projectId, ...tp},
            )
          : useRollups
              ? await conn.execute(
                  Sql.named('''
              SELECT country, SUM(events_total)::int AS c
              FROM daily_stats
              WHERE project_id = @pid AND country <> ''
                AND (@fromDate::date IS NULL OR date >= @fromDate::date)
                AND (@untilDate::date IS NULL OR date < @untilDate::date)
              GROUP BY country ORDER BY c DESC LIMIT 10
            '''),
                  parameters: {'pid': projectId, ...dp},
                )
              : await conn.execute(
                  Sql.named('''
              SELECT country, COUNT(*)::int AS c
              FROM events
              WHERE project_id = @pid AND country IS NOT NULL
                AND $sqlHideSessionHeartbeat
                AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
                AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
              GROUP BY country ORDER BY c DESC LIMIT 10
            '''),
                  parameters: {'pid': projectId, ...tp},
                );

      final releases = await conn.execute(
        Sql.named('''
        SELECT release, environment, event_count, crash_count, last_seen_at
        FROM releases WHERE project_id = @pid ORDER BY last_seen_at DESC LIMIT 10
      '''),
        parameters: {'pid': projectId},
      );

      final trendWindow = w.usesHourlyTrend
          ? w
          : (w.since != null
              ? w
              : TimeWindow(
                  since:
                      '${utcDateDaysAgo((periodDays > 14 ? periodDays : 14) - 1)}T00:00:00.000Z'));
      final trend = includeTrend
          ? await fetchEventTrend(conn, projectId, trendWindow,
              rollupReads: rollupReads)
          : const <Map<String, dynamic>>[];

      return {
        'project': project,
        'days': periodDays,
        'eventsToday': _i(s[0]),
        'errorsToday': _i(s[1]),
        'crashesToday': _i(s[2]),
        'uniqueUsersToday': _i(uniqueUserCount),
        'activeSessions': _i(sess[0]),
        'avgSessionDurationMs': sess[1] == null ? null : _i(sess[1]),
        'sessionsCompletedToday': _i(sess[2]),
        'uniqueUsers7d': _i(uniqueUserCount),
        'openIssues': openCount,
        'openIssuesInPeriod': openCount,
        'openIssuesAllTime': openAllTime,
        'knownIssues': knownCount,
        'networkLogScope': networkLogScope,
        'highSeverityIssues': highSeverity,
        'latestRelease': latest?[0],
        'newIssuesSinceLatestRelease': latest?[1] ?? 0,
        'topCountries':
            countries.map((r) => {'country': r[0], 'count': r[1]}).toList(),
        'trendGranularity': trendGranularity(w),
        'dailyTrend': trend,
        'byRelease': releases
            .map((r) => {
                  'release': r[0],
                  'environment': r[1],
                  'eventCount': r[2],
                  'crashCount': r[3],
                  'lastSeenAt': (r[4] as DateTime).toUtc().toIso8601String(),
                })
            .toList(),
      };
    });
  }

  Future<List<Map<String, dynamic>>> geoBreakdown(String projectId,
      {int days = 7, TimeWindow? window}) async {
    final conn = await db.connect();
    final w = window ?? TimeWindow.lastDays(days);
    // Day+ windows read rollups; logged-in users count under each user's current
    // country there, so someone who moved shows only under the latest one.
    final rows = preferIdentityRollups(w)
        ? await conn.execute(
            Sql.named('''
              WITH c AS (
                SELECT CASE WHEN country = '' OR country IS NULL THEN 'Unknown' ELSE country END AS country,
                       SUM(events_total)::int AS n,
                       SUM(geo_locale)::int AS loc, SUM(geo_ip)::int AS ip, SUM(geo_profile)::int AS prof,
                       SUM(errors)::int AS errors
                FROM daily_stats
                WHERE project_id = @pid
                  AND (@fromDate::date IS NULL OR date >= @fromDate::date)
                  AND (@untilDate::date IS NULL OR date < @untilDate::date)
                GROUP BY 1
              ), u AS (
                SELECT s.country, COUNT(*)::int AS users
                FROM user_stats s
                WHERE s.project_id = @pid AND EXISTS (
                  SELECT 1 FROM user_daily_stats d
                  WHERE d.project_id = s.project_id AND d.user_id = s.user_id
                    AND (@fromDate::date IS NULL OR d.date >= @fromDate::date)
                    AND (@untilDate::date IS NULL OR d.date < @untilDate::date)
                )
                GROUP BY s.country
              )
              SELECT c.country, c.n, COALESCE(u.users, 0), c.loc, c.ip, c.prof, c.errors
              FROM c LEFT JOIN u ON u.country = c.country
              ORDER BY CASE WHEN c.n = 0 THEN 0 ELSE c.errors::float8 / c.n END DESC, c.errors DESC, c.n DESC, 1
            '''),
            parameters: {'pid': projectId, ...dateParams(w)},
          )
        : await conn.execute(
            Sql.named('''
              SELECT country,
                     COUNT(*)::int,
                     COUNT(DISTINCT user_id) FILTER (WHERE ${identifiedUserSql()} )::int,
                     COUNT(*) FILTER (WHERE ${sqlGeoSourceIn('locale')})::int,
                     COUNT(*) FILTER (WHERE ${sqlGeoSourceIn('ip')})::int,
                     COUNT(*) FILTER (WHERE ${sqlGeoSourceIn('profile')})::int,
                     COUNT(*) FILTER (WHERE ${sqlIsErrorEvent()})::int
              FROM events
              WHERE project_id = @pid AND country IS NOT NULL
                AND $sqlHideSessionHeartbeat
                AND (@since::timestamptz IS NULL OR occurred_at >= @since::timestamptz)
                AND (@until::timestamptz IS NULL OR occurred_at < @until::timestamptz)
              GROUP BY country
              ORDER BY CASE WHEN COUNT(*) = 0 THEN 0 ELSE COUNT(*) FILTER (WHERE ${sqlIsErrorEvent()})::float8 / COUNT(*) END DESC,
                       COUNT(*) FILTER (WHERE ${sqlIsErrorEvent()}) DESC, COUNT(*) DESC, 1
            '''),
            parameters: {'pid': projectId, ...timeParams(w)},
          );
    return rows.map((r) {
      final localeEvents = r[3] as int;
      final ipEvents = r[4] as int;
      final profileEvents = r[5] as int;
      final events = r[1] as int;
      final errors = r[6] as int? ?? 0;
      return {
        'country': r[0],
        'count': events,
        'users': r[2],
        'errors': errors,
        'errorRatePct': events == 0 ? 0.0 : errors / events * 100,
        'localeEvents': localeEvents,
        'ipEvents': ipEvents,
        'profileEvents': profileEvents,
        'countrySource': _geoSourceLabel(localeEvents, ipEvents, profileEvents),
      };
    }).toList();
  }

  static String _geoSourceLabel(
      int localeEvents, int ipEvents, int profileEvents) {
    final total = localeEvents + ipEvents + profileEvents;
    if (total == 0) return 'unknown';
    if (profileEvents == total) return 'profile';
    if (ipEvents == total) return 'ip';
    if (localeEvents == total) return 'locale';
    if (ipEvents >= localeEvents && ipEvents >= profileEvents) {
      return ipEvents == total ? 'ip' : 'mostly_ip';
    }
    if (profileEvents >= localeEvents && profileEvents >= ipEvents) {
      return profileEvents == total ? 'profile' : 'mostly_profile';
    }
    return 'mixed';
  }

  Future<List<Map<String, dynamic>>> _issueDevices(
      Session conn, String projectId, String issueId) async {
    final rows = await conn.execute(
      Sql.named('''
        SELECT ${sqlDeviceNameExpr(alias: 'e')} AS device,
               COUNT(*)::int,
               COUNT(DISTINCT install_id) FILTER (WHERE install_id IS NOT NULL)::int
        FROM events e
        WHERE project_id = @pid AND issue_id = @iid AND ${sqlIsErrorEvent(alias: 'e')}
          AND ${sqlDeviceNameExpr(alias: 'e')} IS NOT NULL AND ${sqlDeviceNameExpr(alias: 'e')} <> ''
        GROUP BY device ORDER BY COUNT(*) DESC
      '''),
      parameters: {'pid': projectId, 'iid': issueId},
    );
    return rows
        .map((r) => {'device': r[0], 'count': r[1], 'installs': r[2]})
        .toList();
  }

  Future<List<Map<String, dynamic>>> _issueGeo(
      Session conn, String projectId, String issueId) async {
    final rows = await conn.execute(
      Sql.named('''
        SELECT country, COUNT(*)::int FROM events e
        WHERE project_id = @pid AND issue_id = @iid AND country IS NOT NULL AND ${sqlIsErrorEvent(alias: 'e')}
        GROUP BY country ORDER BY COUNT(*) DESC
      '''),
      parameters: {'pid': projectId, 'iid': issueId},
    );
    return rows.map((r) => {'country': r[0], 'count': r[1]}).toList();
  }

  Future<Map<String, dynamic>> _issueNetworkBreakdown(
      Session conn, String projectId, String issueId) async {
    final rows = await conn.execute(
      Sql.named('''
        SELECT ${_payload('e')}, country FROM events e
        WHERE project_id = @pid AND issue_id = @iid AND type = 'network'
        ORDER BY occurred_at DESC LIMIT 500
      '''),
      parameters: {'pid': projectId, 'iid': issueId},
    );
    final kinds = <String, int>{};
    final statuses = <String, int>{};
    final connectivity = <String, int>{};
    final countries = <String, int>{};
    void bump(Map<String, int> m, String? key) {
      final k = key?.trim() ?? '';
      if (k.isEmpty) return;
      m[k] = (m[k] ?? 0) + 1;
    }

    List<Map<String, dynamic>> ranked(Map<String, int> m) {
      final entries = m.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      return [
        for (final e in entries) {'key': e.key, 'count': e.value}
      ];
    }

    for (final r in rows) {
      final payload = _jsonField(r[0]);
      final network = payload['network'] is Map
          ? Map<String, dynamic>.from(payload['network'] as Map)
          : <String, dynamic>{};
      final readable = network['readable'] is Map
          ? Map<String, dynamic>.from(network['readable'] as Map)
          : <String, dynamic>{};
      final failure = network['failure'] is Map
          ? Map<String, dynamic>.from(network['failure'] as Map)
          : <String, dynamic>{};
      final device = payload['device'] is Map
          ? Map<String, dynamic>.from(payload['device'] as Map)
          : <String, dynamic>{};
      bump(
          kinds,
          readable['failureKind']?.toString() ??
              inferNetworkFailureKind(network));
      final status = network['statusCode']?.toString();
      if (status != null && status.isNotEmpty && status != 'null')
        bump(statuses, status);
      final connMap = failure['connectivity'] is Map
          ? Map<String, dynamic>.from(failure['connectivity'] as Map)
          : <String, dynamic>{};
      bump(connectivity,
          connMap['type']?.toString() ?? device['connectivity']?.toString());
      bump(countries, r[1]?.toString());
    }
    return {
      'kinds': ranked(kinds),
      'statuses': ranked(statuses),
      'connectivity': ranked(connectivity),
      'countries': ranked(countries),
    };
  }

  Future<RouteHealth> _issueRouteHealth(
      Session conn, String projectId, String issueId) async {
    final routeRow = await conn.execute(
      Sql.named(
          'SELECT route FROM events WHERE project_id = @pid AND issue_id = @iid AND route IS NOT NULL LIMIT 1'),
      parameters: {'pid': projectId, 'iid': issueId},
    );
    final route = routeRow.firstOrNull?[0] as String?;
    if (route == null || route.isEmpty) {
      return routeHealthVerdict(
        failures: 0,
        installs: 0,
        networks: {},
        countries: {},
        successBefore: 1,
        successAfter: 1,
      );
    }
    final rows = await conn.execute(
      Sql.named('''
        SELECT install_id, country, is_error, occurred_at, ${_payload('e')}
        FROM events e
        WHERE project_id = @pid AND route = @route AND occurred_at >= now() - interval '60 minutes'
      '''),
      parameters: {'pid': projectId, 'route': route},
    );
    final now = DateTime.now().toUtc();
    var failAfter = 0, okAfter = 0, failBefore = 0, okBefore = 0;
    final installs = <String>{};
    final networks = <String>{};
    final countries = <String>{};
    for (final r in rows) {
      final at = (r[3] as DateTime).toUtc();
      final recent = now.difference(at) <= const Duration(minutes: 10);
      final err = r[2] == true;
      if (recent) {
        if (err) {
          failAfter++;
        } else {
          okAfter++;
        }
        final install = r[0]?.toString();
        if (install != null && install.isNotEmpty) installs.add(install);
        final country = r[1]?.toString();
        if (country != null && country.isNotEmpty) countries.add(country);
        final payload = _jsonField(r[4]);
        final network = payload['network'] is Map
            ? Map<String, dynamic>.from(payload['network'] as Map)
            : <String, dynamic>{};
        final failure = network['failure'] is Map
            ? Map<String, dynamic>.from(network['failure'] as Map)
            : <String, dynamic>{};
        final connMap = failure['connectivity'] is Map
            ? Map<String, dynamic>.from(failure['connectivity'] as Map)
            : <String, dynamic>{};
        final device = payload['device'] is Map
            ? Map<String, dynamic>.from(payload['device'] as Map)
            : <String, dynamic>{};
        final net =
            connMap['type']?.toString() ?? device['connectivity']?.toString();
        if (net != null && net.isNotEmpty) networks.add(net);
      } else if (err) {
        failBefore++;
      } else {
        okBefore++;
      }
    }
    double share(int ok, int fail) {
      final n = ok + fail;
      return n == 0 ? 1 : ok / n;
    }

    return routeHealthVerdict(
      failures: failAfter,
      installs: installs.length,
      networks: networks,
      countries: countries,
      successBefore: share(okBefore, failBefore),
      successAfter: share(okAfter, failAfter),
    );
  }

  Map<String, dynamic> _eventRow(ResultRow r) {
    final payload = _jsonField(r[7]);
    final device = payload['device'] is Map
        ? Map<String, dynamic>.from(payload['device'] as Map)
        : <String, dynamic>{};
    final deviceName = device['deviceName']?.toString() ??
        device['deviceModel']?.toString() ??
        device['model']?.toString();
    return {
      'id': r[0],
      'type': r[1],
      'occurredAt': (r[2] as DateTime).toUtc().toIso8601String(),
      'userId': r[3],
      'release': r[4],
      'country': r[5],
      'message': r[6],
      'payload': payload,
      'enrichment': _jsonField(r[8]),
      if (deviceName != null) 'deviceName': deviceName,
      if (device['platform'] != null) 'platform': device['platform'],
    };
  }

  Map<String, dynamic> _eventRowFull(ResultRow r) => {
        'id': r[0],
        'type': r[1],
        'occurredAt': (r[2] as DateTime).toUtc().toIso8601String(),
        'issueId': r[3],
        'userId': r[4],
        'sessionId': r[5],
        'installId': r[6],
        'release': r[7],
        'environment': r[8],
        'platform': r[9],
        'appVersion': r[10],
        'country': r[11],
        'region': r[12],
        'city': r[13],
        'message': r[14],
        'payload': _jsonField(r[15]),
        'enrichment': _jsonField(r[16]),
        'createdAt': (r[17] as DateTime).toUtc().toIso8601String(),
      };

  dynamic _jsonField(dynamic value) {
    if (value is String) {
      try {
        return jsonDecode(value);
      } catch (_) {
        return value;
      }
    }
    return value;
  }

  int _i(dynamic v) => v == null ? 0 : (v is int ? v : (v as num).toInt());

  Future<int> closeStaleSessions({String? projectId, Session? conn}) async {
    final c = conn ?? await db.connect();
    final friction = (await db.ensureSchema()).frictionReady;
    final markStale = friction && !ingestV2;
    final rows = await c.execute(
      Sql.named('''
        UPDATE app_sessions SET
          ended_at = COALESCE(last_seen_at, started_at),
          duration_ms = GREATEST(0, EXTRACT(EPOCH FROM (COALESCE(last_seen_at, started_at) - started_at)) * 1000)::int
          ${markStale ? ', friction_stale = true, friction_rev = friction_rev + 1' : ''}
        WHERE ended_at IS NULL
          AND (@pid::text IS NULL OR project_id = @pid::text)
          AND COALESCE(last_seen_at, started_at) < (now() AT TIME ZONE 'utc') - make_interval(mins => @mins)
        RETURNING id, project_id
      '''),
      parameters: {'pid': projectId, 'mins': _sessionIdleMinutes},
    );
    if (ingestV2 && rows.isNotEmpty) {
      await c.execute(
        Sql.named('''
          INSERT INTO session_dirty (project_id, session_id)
          SELECT p, s FROM unnest(@pids::text[], @sids::text[]) AS t(p, s)
          ON CONFLICT DO NOTHING
        '''),
        parameters: {
          'pids': [for (final r in rows) r[1]],
          'sids': [for (final r in rows) r[0]],
        },
      );
    }
    return rows.length;
  }

  bool _recoveredPreviousEnd(Map<String, dynamic> payload) {
    if (payload['reason']?.toString() != 'recovered') return false;
    final started = payload['startedAt']?.toString();
    final session = payload['session'];
    final current = session is Map ? session['startedAt']?.toString() : null;
    return started != null &&
        started.isNotEmpty &&
        current != null &&
        current.isNotEmpty &&
        started != current;
  }

  bool _previousSessionEnd(String? type, Object? action, Map extra) {
    if (type != 'session') return false;
    final act = action is String ? action : extra['action']?.toString();
    if (act != 'end') return false;
    return _recoveredPreviousEnd({
      'reason': extra['reason'],
      'startedAt': extra['startedAt'],
      'session': {'startedAt': extra['sessionStartedAt']},
    });
  }

  Future<void> _trackAppSession(
    Session conn, {
    required String projectId,
    String? userId,
    required Map<String, dynamic> payload,
    required DateTime occurredAt,
  }) async {
    final action = payload['action']?.toString();
    final sid = payload['sessionId']?.toString();
    if (sid == null || action == null) return;
    final rawRoute = payload['screen'] is Map
        ? (payload['screen'] as Map)['currentRoute']?.toString()
        : payload['route']?.toString();
    final route =
        rawRoute == null || rawRoute.isEmpty ? rawRoute : redactUrl(rawRoute);
    // Append route with consecutive dedupe; keep last 50.
    const appendTrail = '''
      route_trail = CASE
        WHEN @route::text IS NULL OR @route = '' THEN route_trail
        WHEN route_trail IS NULL THEN ARRAY[@route]::text[]
        WHEN route_trail[cardinality(route_trail)] = @route THEN route_trail
        ELSE (route_trail || @route)[
          GREATEST(1, cardinality(route_trail) + 1 - 49)
          :
        ]
      END
    ''';

    if (action == 'start') {
      await conn.execute(
        Sql.named('''
          INSERT INTO app_sessions (id, project_id, user_id, started_at, last_seen_at, route_trail)
          VALUES (@id, @pid, @uid, @at, @at, CASE WHEN @route::text IS NULL OR @route = '' THEN NULL ELSE ARRAY[@route]::text[] END)
          ON CONFLICT (id) DO UPDATE SET
            last_seen_at = GREATEST(app_sessions.last_seen_at, EXCLUDED.last_seen_at),
            user_id = COALESCE(app_sessions.user_id, EXCLUDED.user_id),
            route_trail = COALESCE(EXCLUDED.route_trail, app_sessions.route_trail)
        '''),
        parameters: {
          'id': sid,
          'pid': projectId,
          'uid': userId,
          'at': occurredAt,
          'route': route
        },
      );
      return;
    }

    if (action == 'heartbeat') {
      await conn.execute(
        Sql.named('''
          UPDATE app_sessions SET
            $appendTrail,
            last_seen_at = @at,
            user_id = COALESCE(user_id, @uid)
          WHERE id = @id AND project_id = @pid AND ended_at IS NULL
            AND COALESCE(last_seen_at, started_at) >= (now() AT TIME ZONE 'utc') - make_interval(mins => $_sessionIdleMinutes)
        '''),
        parameters: {
          'id': sid,
          'pid': projectId,
          'uid': userId,
          'at': occurredAt,
          'route': route
        },
      );
      return;
    }

    if (action == 'end') {
      if (_recoveredPreviousEnd(payload)) return;
      final durationMs = payload['durationMs'] is int
          ? payload['durationMs'] as int
          : int.tryParse('${payload['durationMs']}');
      await conn.execute(
        Sql.named('''
          UPDATE app_sessions SET
            ended_at = @at,
            last_seen_at = @at,
            duration_ms = COALESCE(@dur, EXTRACT(EPOCH FROM (@at - started_at)) * 1000)::int,
            user_id = COALESCE(user_id, @uid)
          WHERE id = @id AND project_id = @pid
        '''),
        parameters: {
          'id': sid,
          'pid': projectId,
          'uid': userId,
          'at': occurredAt,
          'dur': durationMs
        },
      );
    }
  }

  Future<Map<String, dynamic>> getProjectSettings(String projectId) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('SELECT name, settings FROM projects WHERE id = @id'),
      parameters: {'id': projectId},
    );
    if (rows.isEmpty) throw ArgumentError('Project not found');
    final name = rows.first[0] as String?;
    final raw = rows.first[1];
    final settings =
        raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
    final remote = ProjectRemoteConfig.fromSettings(settings);
    final waf = WafRejectConfig.fromJson(
      settings['waf'] is Map
          ? Map<String, dynamic>.from(settings['waf'] as Map)
          : null,
    );
    return {
      ...remote.toClientResponse(),
      if (name != null) 'projectName': name,
      'retention': retentionFromSettings(settings).toClientJson(),
      'waf': waf.resolved().toJson(),
      'apiHits': _apiHitsConfig(settings).toJson(),
      'issueRules': IssueRules.fromSettings(settings).toJson(),
      'inAppPackages': inAppPackagesFromSettings(settings) ?? const <String>[],
      'identityMode': identityModeFromSettings(settings),
      'ingest': {
        'requireEncrypted': settings['ingest'] is Map &&
            (settings['ingest'] as Map)['requireEncrypted'] == true,
        if (settings['ingest'] is Map &&
            (settings['ingest'] as Map)['lastPlaintextIngestAt'] != null)
          'lastPlaintextIngestAt':
              (settings['ingest'] as Map)['lastPlaintextIngestAt'],
        if (settings['ingest'] is Map &&
            (settings['ingest'] as Map)['lastEncryptedIngestAt'] != null)
          'lastEncryptedIngestAt':
              (settings['ingest'] as Map)['lastEncryptedIngestAt'],
      },
      'uiVisibility': settings['uiVisibility'] is Map
          ? Map<String, dynamic>.from(settings['uiVisibility'] as Map)
          : const <String, dynamic>{},
      'redaction': {
        'extraKeys': [
          for (final e in extraKeysFromSettings(settings)) e,
        ],
      },
      'friction': _frictionFromSettings(settings),
    };
  }

  Future<Map<String, dynamic>> getClientConfig(String projectId) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('SELECT settings FROM projects WHERE id = @id'),
      parameters: {'id': projectId},
    );
    if (rows.isEmpty) throw ArgumentError('Project not found');
    final raw = rows.first[0];
    final settings =
        raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
    return ProjectRemoteConfig.fromSettings(settings).toClientResponse();
  }

  Future<Map<String, dynamic>> updateProjectSettings(
      String projectId, Map<String, dynamic> patch) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('SELECT settings FROM projects WHERE id = @id FOR UPDATE'),
      parameters: {'id': projectId},
    );
    if (rows.isEmpty) throw ArgumentError('Project not found');
    final raw = rows.first[0];
    final settings =
        raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
    final prev = ProjectRemoteConfig.fromSettings(settings);

    final retentionPatch = patch['retention'];
    final retention = retentionPatch is Map
        ? retentionFromSettings(settings)
            .mergePatch(Map<String, dynamic>.from(retentionPatch))
        : retentionFromSettings(settings);

    final prevWaf = WafRejectConfig.fromJson(
      settings['waf'] is Map
          ? Map<String, dynamic>.from(settings['waf'] as Map)
          : null,
    );
    var waf = prevWaf;
    if (patch['waf'] is Map) {
      waf = prevWaf.mergePatch(Map<String, dynamic>.from(patch['waf'] as Map));
    }
    final apiHitsPatch = patch['apiHits'];
    final apiHits = _apiHitsConfig(settings).mergePatch(
        apiHitsPatch is Map ? Map<String, dynamic>.from(apiHitsPatch) : null);

    final rulesPatch = patch['issueRules'];
    if (rulesPatch != null && rulesPatch is! Map)
      throw const FormatException('issueRules must be an object');
    final issueRules = IssueRules.fromSettings(settings);
    final nextRules =
        rulesPatch is Map ? issueRules.mergePatch(rulesPatch) : issueRules;
    final identityMode = patch.containsKey('identityMode')
        ? identityModeFromSettings({'identityMode': patch['identityMode']})
        : identityModeFromSettings(settings);
    final ingestPatch = patch['ingest'];
    if (ingestPatch != null && ingestPatch is! Map)
      throw const FormatException('ingest must be an object');
    final currentIngest = settings['ingest'] is Map
        ? Map<String, dynamic>.from(settings['ingest'] as Map)
        : <String, dynamic>{};
    var requireEncrypted = currentIngest['requireEncrypted'] == true;
    if (ingestPatch is Map && ingestPatch.containsKey('requireEncrypted')) {
      final want = ingestPatch['requireEncrypted'] == true;
      if (want && !requireEncrypted) {
        final block = await IngestCrypto(db, _cipher ?? KeyCipher(''))
            .cutoffBlockReason(projectId);
        if (block != null) throw FormatException(block);
      }
      requireEncrypted = want;
    }
    final nextIngest = {
      ...currentIngest,
      'requireEncrypted': requireEncrypted,
    };

    var next = prev;
    if (patch.containsKey('sdk') ||
        patch.containsKey('retention') ||
        patch.containsKey('waf')) {
      next = ProjectRemoteConfig(
        configVersion: prev.configVersion + 1,
        updatedAt: DateTime.now().toUtc().toIso8601String(),
        sdk: patch.containsKey('sdk') ? prev.sdk.mergePatch(patch) : prev.sdk,
      );
    }
    // Top-level jsonb merge — never replace the whole document (that wiped
    // notifications webhooks and healthCheck uptime URLs on settings save / post-deploy).
    final settingsPatch = {
      ...next.toSettingsJson(),
      'retention': retention.toJson(),
      'waf': waf.resolved().toJson(),
      'apiHits': apiHits.toJson(),
      'issueRules': nextRules.toJson(),
      'identityMode': identityMode,
      if (patch.containsKey('inAppPackages'))
        'inAppPackages': [
          for (final e in (patch['inAppPackages'] is List
              ? patch['inAppPackages'] as List
              : const []))
            if (e.toString().trim().isNotEmpty) e.toString().trim(),
        ],
      if (patch.containsKey('uiVisibility') && patch['uiVisibility'] is Map)
        'uiVisibility': Map<String, dynamic>.from(patch['uiVisibility'] as Map),
      if (patch.containsKey('redaction') && patch['redaction'] is Map)
        'redaction': {
          'extraKeys': [
            for (final e in ((patch['redaction'] as Map)['extraKeys'] is List
                ? (patch['redaction'] as Map)['extraKeys'] as List
                : const []))
              if (e.toString().trim().isNotEmpty) e.toString().trim(),
          ],
        },
      if (patch.containsKey('friction') && patch['friction'] is Map)
        'friction': _frictionFromSettings({
          'friction': {
            ..._frictionFromSettings(settings),
            ...Map<String, dynamic>.from(patch['friction'] as Map),
          },
        }),
    };
    await conn.execute(
      Sql.named('''
        UPDATE projects
        SET settings = jsonb_set(
          COALESCE(settings, '{}'::jsonb) || @patch::jsonb,
          '{ingest}',
          COALESCE(settings->'ingest', '{}'::jsonb) || @ingest::jsonb,
          true
        )
        WHERE id = @id
      '''),
      parameters: {
        'id': projectId,
        'patch': jsonEncode(settingsPatch),
        'ingest': jsonEncode({'requireEncrypted': requireEncrypted}),
      },
    );

    if (patch.containsKey('sdk') && patch['sdk'] is Map) {
      final sdkPatch = patch['sdk'] as Map;
      if (sdkPatch.containsKey('expectedNetworkResponses') ||
          sdkPatch.containsKey('networkFaultByStatusCode')) {
        // Re-stamp retained network events so Errors/Issues follow the new mapping — after the response.
        _reclassifyInBackground(projectId);
        await _markProjectFrictionStale(conn, projectId);
      }
    }
    if (patch.containsKey('friction')) {
      await _markProjectFrictionStale(conn, projectId);
    }

    final uiVisibility =
        patch.containsKey('uiVisibility') && patch['uiVisibility'] is Map
            ? Map<String, dynamic>.from(patch['uiVisibility'] as Map)
            : (settings['uiVisibility'] is Map
                ? Map<String, dynamic>.from(settings['uiVisibility'] as Map)
                : const <String, dynamic>{});

    return {
      ...next.toClientResponse(),
      'retention': retention.toClientJson(),
      'waf': waf.resolved().toJson(),
      'apiHits': apiHits.toJson(),
      'issueRules': nextRules.toJson(),
      'inAppPackages': patch.containsKey('inAppPackages')
          ? [
              for (final e in (patch['inAppPackages'] is List
                  ? patch['inAppPackages'] as List
                  : const []))
                if (e.toString().trim().isNotEmpty) e.toString().trim(),
            ]
          : inAppPackagesFromSettings(settings) ?? const <String>[],
      'identityMode': identityMode,
      'ingest': nextIngest,
      'uiVisibility': uiVisibility,
      'redaction': {
        'extraKeys': [
          for (final e
              in (patch.containsKey('redaction') && patch['redaction'] is Map
                  ? extraKeysFromSettings({'redaction': patch['redaction']})
                  : extraKeysFromSettings(settings)))
            e,
        ],
      },
      'friction': patch.containsKey('friction') && patch['friction'] is Map
          ? _frictionFromSettings({
              'friction': {
                ..._frictionFromSettings(settings),
                ...Map<String, dynamic>.from(patch['friction'] as Map),
              },
            })
          : _frictionFromSettings(settings),
    };
  }

  Map<String, dynamic> _frictionFromSettings(Map<String, dynamic> settings) {
    final raw = settings['friction'] is Map
        ? Map<String, dynamic>.from(settings['friction'] as Map)
        : const <String, dynamic>{};
    return {
      'hubScreens': [
        for (final e in (raw['hubScreens'] is List
            ? raw['hubScreens'] as List
            : const []))
          if ('$e'.trim().isNotEmpty) normalizeScreenKey('$e'),
      ],
      'ignoredEndpoints': [
        for (final e in (raw['ignoredEndpoints'] is List
            ? raw['ignoredEndpoints'] as List
            : const []))
          if (normalizeRoute('$e').isNotEmpty) normalizeRoute('$e'),
      ],
    };
  }

  ApiHitsConfig _apiHitsConfig(Map<String, dynamic> settings) =>
      ApiHitsConfig.fromJson(
        settings['apiHits'] is Map
            ? Map<String, dynamic>.from(settings['apiHits'] as Map)
            : null,
      );

  Future<void> _markProjectFrictionStale(Session conn, String projectId) async {
    if (!(await db.ensureSchema()).frictionReady) return;
    await conn.execute(
      Sql.named('''
        UPDATE app_sessions
        SET friction_stale = true, friction_rev = friction_rev + 1
        WHERE project_id = @pid
      '''),
      parameters: {'pid': projectId},
    );
  }

  /// One run per project at a time; a request during a run queues one more run
  /// (it may carry newer rules). In-process only: a restart drops a pending run.
  void _reclassifyInBackground(String projectId) {
    if (_reclassifyAgain.containsKey(projectId)) {
      _reclassifyAgain[projectId] = true;
      return;
    }
    lastReclassify = () async {
      do {
        _reclassifyAgain[projectId] = false;
        try {
          await reclassifyExpectedNetworkEvents(projectId);
        } catch (e) {
          stderr.writeln(
              'reclassify expected network events failed (project $projectId): $e');
        }
      } while (_reclassifyAgain[projectId]!);
      _reclassifyAgain.remove(projectId);
    }();
  }

  /// Recompute network readable from current mapping + expected rules, then
  /// issues and error rollups (overview / reports / error rate use daily_stats).
  Future<int> reclassifyExpectedNetworkEvents(
    String projectId, {
    Session? conn,
    int lookbackDays = 90,
    int limit = 500,
  }) async {
    final c = conn ?? await db.connect();
    _detailsPartitioned =
        payloadSplit && await _isPartitioned(c, 'event_details');
    final settingsRows = await c.execute(
      Sql.named('SELECT settings FROM projects WHERE id = @id'),
      parameters: {'id': projectId},
    );
    final rawSettings = settingsRows.firstOrNull?[0];
    final settingsMap = rawSettings is Map
        ? Map<String, dynamic>.from(rawSettings)
        : <String, dynamic>{};
    final sdk = _sdkConfig(settingsMap);
    final identityMode = identityModeFromSettings(settingsMap);
    final rules = sdk.expectedNetworkRules;
    final overrides = sdk.networkFaultOverrides;

    final since = DateTime.now().toUtc().subtract(Duration(days: lookbackDays));
    final days = <DateTime>{};
    var updated = 0;
    var after = '';
    while (true) {
      final rows = await c.execute(
        Sql.named('''
          SELECT id, issue_id, ${_payload()}, occurred_at
          FROM events
          WHERE project_id = @pid
            AND type = 'network'
            AND occurred_at >= @since
            AND id > @after
          ORDER BY id
          LIMIT @lim
        '''),
        parameters: {
          'pid': projectId,
          'since': since,
          'after': after,
          'lim': limit
        },
      );
      if (rows.isEmpty) break;
      after = rows.last[0] as String;

      for (final row in rows) {
        final id = row[0] as String;
        final issueId = row[1] as String?;
        final raw = row[2];
        if (raw is! Map) continue;
        final payload = Map<String, dynamic>.from(raw);
        final network = payload['network'];
        if (network is! Map) continue;
        final nextPayload = _payloadWithNetworkReadable(
          payload,
          'network',
          faultOverrides: overrides,
          expectedResponses: rules,
        );
        final nextNet = nextPayload['network'] is Map
            ? Map<String, dynamic>.from(nextPayload['network'] as Map)
            : const {};
        final same = _readableCanon(network['readable']) ==
            _readableCanon(nextNet['readable']);
        final worthy = _qualifiesForIssue('network', nextPayload);
        final detach = !worthy && issueId != null;
        if (same && !detach) continue;

        final at = row[3];
        if (at is DateTime)
          days.add(
              DateTime.utc(at.toUtc().year, at.toUtc().month, at.toUtc().day));
        await c.execute(
          Sql.named('''
            UPDATE events
            SET payload = @hot::jsonb,
                search_text = @search,
                issue_id = CASE WHEN @detach THEN NULL ELSE issue_id END,
                level = @lvl,
                category = @cat,
                failure_kind = @fk,
                is_error = @ierr,
                is_success = @isucc
            WHERE id = @id AND project_id = @pid
          '''),
          parameters: {
            'id': id,
            'pid': projectId,
            'hot': jsonEncode(
                payloadSplit ? eventSummary(nextPayload) : nextPayload),
            'search': eventSearchText(nextPayload, identityMode: identityMode),
            'detach': detach || !worthy,
            'lvl': nextPayload['level']?.toString(),
            'cat': nextPayload['category']?.toString(),
            'fk': eventFailureKind(nextPayload),
            'ierr': isErrorEvent('network', nextPayload),
            'isucc': isSuccessEvent('network', nextPayload),
          },
        );
        if (payloadSplit) {
          await c.execute(
            Sql.named('''
              INSERT INTO event_details (event_id, received_at, payload, enrichment)
              VALUES (@id, now(), @payload::jsonb, NULL)
              ON CONFLICT ${_detailsConflict()} DO UPDATE SET payload = EXCLUDED.payload
            '''),
            parameters: {'id': id, 'payload': jsonEncode(nextPayload)},
          );
        } else {
          await c.execute(
            Sql.named(
                'UPDATE events SET payload = @payload::jsonb WHERE id = @id AND project_id = @pid'),
            parameters: {
              'id': id,
              'pid': projectId,
              'payload': jsonEncode(nextPayload)
            },
          );
        }
        updated++;
      }
      if (rows.length < limit) break;
    }

    // Ignore only when retained events exist and none are errors. Skip purged
    // issues (zero retained rows) so a later recurrence can still alert.
    await c.execute(
      Sql.named('''
        UPDATE issues i SET
          status = 'ignored',
          resolved_at = COALESCE(resolved_at, now()),
          auto_status_at = now(),
          auto_status_reason = 'expected_rule'
        WHERE i.project_id = @pid
          AND i.type = 'network'
          AND i.status = 'open'
          AND EXISTS (
            SELECT 1 FROM events e
            WHERE e.project_id = @pid AND e.issue_id = i.id
          )
          AND NOT EXISTS (
            SELECT 1 FROM events e
            WHERE e.project_id = @pid
              AND e.issue_id = i.id
              AND ${sqlIsErrorEvent(alias: 'e')}
          )
      '''),
      parameters: {'pid': projectId},
    );

    if (days.isEmpty) {
      await _rebuildErrorRollups(c, projectId, since: since);
    } else {
      for (final day in days) {
        await _rebuildErrorRollupsBetween(c, {
          'pid': projectId,
          'since': day,
          'until': day.add(const Duration(days: 1)),
        });
      }
    }
    return updated;
  }

  /// Recount error metrics used by overview / reports / stats after reclassify.
  Future<void> _rebuildErrorRollups(
    Session conn,
    String projectId, {
    required DateTime since,
  }) async {
    // One UTC day per round keeps each statement well under statement_timeout.
    final end = DateTime.now().toUtc().add(const Duration(days: 1));
    for (var from = since.toUtc(); from.isBefore(end);) {
      final until = DateTime.utc(from.year, from.month, from.day + 1);
      await _rebuildErrorRollupsBetween(
          conn, {'pid': projectId, 'since': from, 'until': until});
      from = until;
    }
  }

  Future<void> _rebuildErrorRollupsBetween(
      Session conn, Map<String, Object> params) async {
    await conn.execute(
      Sql.named('''
        WITH agg AS (
          SELECT
            ((occurred_at AT TIME ZONE 'UTC')::date) AS day,
            COALESCE(country, '') AS country,
            COUNT(*) FILTER (WHERE ${sqlIsErrorEvent()})::int AS errors,
            COUNT(*) FILTER (WHERE type = 'crash')::int AS crashes,
            COUNT(*) FILTER (WHERE type = 'network' AND ${sqlIsErrorEvent()})::int AS network_error,
            COUNT(*) FILTER (WHERE type = 'network' AND ${sqlIsSuccessEvent()})::int AS network_success
          FROM events
          WHERE project_id = @pid
            AND $sqlHideSessionHeartbeat
            AND occurred_at >= @since AND occurred_at < @until
          GROUP BY 1, 2
        )
        UPDATE daily_stats ds SET
          errors = agg.errors,
          crashes = agg.crashes,
          network_error = agg.network_error,
          network_success = agg.network_success
        FROM agg
        WHERE ds.project_id = @pid
          AND ds.date = agg.day
          AND ds.country = agg.country
      '''),
      parameters: params,
    );

    await conn.execute(
      Sql.named('''
        WITH agg AS (
          SELECT
            user_id,
            ((occurred_at AT TIME ZONE 'UTC')::date) AS day,
            COUNT(*) FILTER (WHERE ${sqlIsErrorEvent()})::int AS error_count,
            COUNT(*) FILTER (WHERE type = 'crash')::int AS crash_count
          FROM events
          WHERE project_id = @pid
            AND $sqlHideSessionHeartbeat
            AND occurred_at >= @since AND occurred_at < @until
            AND user_id IS NOT NULL
            AND user_id <> ''
          GROUP BY 1, 2
        )
        UPDATE user_daily_stats u SET
          error_count = agg.error_count,
          crash_count = agg.crash_count
        FROM agg
        WHERE u.project_id = @pid
          AND u.user_id = agg.user_id
          AND u.date = agg.day
      '''),
      parameters: params,
    );

    await conn.execute(
      Sql.named('''
        WITH agg AS (
          SELECT
            install_id,
            ((occurred_at AT TIME ZONE 'UTC')::date) AS day,
            COUNT(*) FILTER (WHERE ${sqlIsErrorEvent()})::int AS error_count,
            COUNT(*) FILTER (WHERE type = 'crash')::int AS crash_count
          FROM events
          WHERE project_id = @pid
            AND $sqlHideSessionHeartbeat
            AND occurred_at >= @since AND occurred_at < @until
            AND install_id IS NOT NULL
            AND install_id <> ''
          GROUP BY 1, 2
        )
        UPDATE device_daily_stats d SET
          error_count = agg.error_count,
          crash_count = agg.crash_count
        FROM agg
        WHERE d.project_id = @pid
          AND d.install_id = agg.install_id
          AND d.date = agg.day
      '''),
      parameters: params,
    );
  }

  /// Recompute priority / spike / noise (insights.dart [issueSignals]) for issues
  /// active in the last 8 days, spiking, or due to turn stale, and apply the
  /// project's [IssueRules] (auto-resolve / ignore, once per issue so a manual
  /// reopen sticks). Writes only changed rows, locked in ingest's fingerprint order.
  Future<int> refreshIssueSignals() async {
    final pool = db.pool;
    var changed = 0;
    for (final p in await pool
        .execute('SELECT id, settings FROM projects ORDER BY id')) {
      final params = {'pid': p[0] as String};
      final rules = IssueRules.fromSettings(
          p[1] is Map ? Map<String, dynamic>.from(p[1] as Map) : const {});
      final quiet = rules.autoResolveQuietDays;
      final rel = (await pool.execute(Sql.named('$_latestReleaseSql LIMIT 1'),
              parameters: params))
          .firstOrNull;
      final release = rel == null
          ? null
          : (name: rel[0] as String, since: rel[1] as DateTime);
      final issues = await pool.execute(
        Sql.named('''
          SELECT id, type, status,
                 GREATEST(affected_users, COALESCE((SELECT COUNT(DISTINCT e.user_id) FILTER (WHERE ${identifiedUserSql(alias: 'e')})::int FROM events e WHERE e.issue_id = issues.id), 0)),
                 GREATEST(event_count, COALESCE((SELECT SUM(r.events)::int FROM rollup_issue_hour r WHERE r.issue_id = issues.id), 0)),
                 first_seen_at, last_seen_at,
                 priority, priority_reasons, spike, noise_reason, title, culprit, auto_status_at, auto_status_reason,
                 suspects,
                 COALESCE((SELECT MAX(h.receive_hour) FROM rollup_issue_hour h WHERE h.issue_id = issues.id), last_seen_at),
                 first_release
          FROM issues WHERE project_id = @pid
            AND (last_seen_at >= now() - interval '8 days' OR spike
                 OR (status = 'open' AND noise_reason IS DISTINCT FROM 'stale' AND last_seen_at < now() - make_interval(days => ${staleAfter.inDays}))
                 ${quiet == 0 ? '' : '''OR (status = 'open'
                     AND COALESCE((SELECT MAX(h.receive_hour) FROM rollup_issue_hour h WHERE h.issue_id = issues.id), last_seen_at)
                         < now() - make_interval(days => $quiet)
                     AND (auto_status_at IS NULL OR auto_status_at < COALESCE((SELECT MAX(h.receive_hour) FROM rollup_issue_hour h WHERE h.issue_id = issues.id), last_seen_at)))'''})
        '''),
        parameters: params,
      );
      if (issues.isEmpty) continue;
      final window = {
        ...params,
        'ids': [for (final r in issues) r[0] as String]
      };
      final hourly = <String, List<int>>{};
      for (final r in await pool.execute(
        Sql.named('''
          SELECT issue_id, hour, SUM(LEAST(n, 20))::int FROM (
            SELECT issue_id,
                   GREATEST(0, floor(extract(epoch FROM now() - occurred_at) / 3600))::int AS hour,
                   COALESCE(NULLIF(user_id, ''), install_id, id) AS actor,
                   COUNT(*)::int AS n
            FROM events
            WHERE project_id = @pid AND issue_id = ANY(@ids) AND occurred_at >= now() - interval '192 hours'
            GROUP BY 1, 2, 3
          ) capped
          GROUP BY 1, 2
        '''),
        parameters: window,
      )) {
        (hourly[r[0] as String] ??=
            List.filled(192, 0))[(r[1] as int).clamp(0, 191)] += r[2] as int;
      }
      if (hourly.isEmpty && rollupReads) {
        for (final r in await pool.execute(
          Sql.named('''
            SELECT issue_id, GREATEST(0, floor(extract(epoch FROM now() - device_hour) / 3600))::int, SUM(events)::int
            FROM rollup_issue_hour WHERE project_id = @pid AND issue_id = ANY(@ids) AND device_hour >= now() - interval '192 hours'
            GROUP BY 1, 2
          '''),
          parameters: window,
        )) {
          (hourly[r[0] as String] ??=
              List.filled(192, 0))[(r[1] as int).clamp(0, 191)] += r[2] as int;
        }
      }
      final traits = {
        for (final r in await pool.execute(
          Sql.named('''
            SELECT issue_id, COUNT(DISTINCT COALESCE(NULLIF(user_id, ''), install_id))::int,
                   bool_and(COALESCE(${_payload()}->'device'->>'isSimulator' = 'true', false)),
                   bool_and(COALESCE(${_payload()}->'network'->'readable'->>'faultClass' = 'auth', false)),
                   COUNT(DISTINCT COALESCE(NULLIF(user_id, ''), install_id)) FILTER (WHERE occurred_at >= now() - interval '24 hours')::int,
                   COUNT(DISTINCT COALESCE(NULLIF(user_id, ''), install_id)) FILTER (WHERE occurred_at >= now() - interval '7 days')::int,
                   bool_and(COALESCE(${_payload()}->'network'->'readable'->>'faultKind' = 'expected' OR (${_payload()}->'network'->'readable'->>'operationalError') = 'false', false)),
                   MIN(${_payload()}->'network'->'readable'->>'faultClass')
            FROM events WHERE project_id = @pid AND issue_id = ANY(@ids) AND occurred_at >= now() - interval '192 hours'
            GROUP BY 1
          '''),
          parameters: window,
        ))
          r[0] as String: (
            actors: r[1] as int,
            sim: r[2] as bool,
            auth: r[3] as bool,
            actors24h: r[4] as int,
            actors7d: r[5] as int,
            expected: r[6] as bool,
            faultClass: r[7] as String?,
          ),
      };
      final loops = <String>{};
      final actorCounts = <String, List<int>>{};
      for (final r in await pool.execute(
        Sql.named('''
          SELECT issue_id, COUNT(*)::int
          FROM events
          WHERE project_id = @pid AND issue_id = ANY(@ids) AND occurred_at >= now() - interval '192 hours'
          GROUP BY issue_id, COALESCE(NULLIF(user_id, ''), install_id, id)
        '''),
        parameters: window,
      )) {
        (actorCounts[r[0] as String] ??= []).add(r[1] as int);
      }
      for (final e in actorCounts.entries) {
        final counts = e.value..sort((a, b) => b.compareTo(a));
        final total = counts.fold<int>(0, (a, b) => a + b);
        if (total == 0 || counts.length < 20) continue;
        final tiny = (counts.length * 0.01).ceil().clamp(1, counts.length);
        final top = counts.take(tiny).fold<int>(0, (a, b) => a + b);
        if (top / total >= 0.8) loops.add(e.key);
      }
      final messages = rules.ignoreMessageRegexes.isEmpty
          ? const <String, String?>{}
          : {
              for (final r in await pool.execute(
                Sql.named('''
                  SELECT DISTINCT ON (issue_id) issue_id, message
                  FROM events WHERE project_id = @pid AND issue_id = ANY(@ids) AND occurred_at >= now() - interval '192 hours'
                  ORDER BY issue_id, occurred_at DESC
                '''),
                parameters: window,
              ))
                r[0] as String: r[1] as String?,
            };
      // Same rule as issue insights correlations, over the job's 8-day window.
      final suspects = <String, List<Map<String, Object>>>{};
      for (final r in await pool.execute(
        Sql.named('''
          SELECT DISTINCT ON (e.issue_id, x.col) e.issue_id, x.col,
                 COALESCE(NULLIF(x.raw, ''), 'unknown') AS v,
                 COUNT(*)::int AS c,
                 SUM(COUNT(*)) OVER (PARTITION BY e.issue_id, x.col)::int AS total
          FROM events e
          CROSS JOIN LATERAL (VALUES
            ('app_version', e.app_version), ('platform', e.platform),
            ('country', e.country), ('environment', e.environment)
          ) x(col, raw)
          WHERE e.project_id = @pid AND e.issue_id = ANY(@ids) AND e.occurred_at >= now() - interval '192 hours'
            AND ${sqlIsErrorEvent(alias: 'e')}
          GROUP BY e.issue_id, x.col, v ORDER BY e.issue_id, x.col, c DESC
        '''),
        parameters: window,
      )) {
        final list = suspects[r[0] as String] ??= [];
        final share = (r[3] as int) / (r[4] as int);
        if (share >= _suspectShare && r[2] != 'unknown') {
          list.add({
            'dimension': r[1] as String,
            'value': r[2] as String,
            'share': (share * 1000).round() / 1000
          });
        }
      }
      String suspectKey(List<Object?> list) => [
            for (final m in list.cast<Map>())
              '${m['dimension']}=${m['value']}=${m['share']}'
          ].join('\n');
      final now = DateTime.now().toUtc();
      final rows = <Map<String, Object?>>[];
      for (final r in issues) {
        final id = r[0] as String;
        final t = traits[id];
        final lastSeen = (r[6] as DateTime).toUtc();
        final received = (r[16] as DateTime).toUtc();
        final autoAt = r[13] as DateTime?;
        var status = r[2] as String? ?? 'open';
        String? auto;
        if (status == 'open') {
          final wasIgnored = (r[14] as String?)?.startsWith('ignored') ?? false;
          final why = rules.ignoresAnything && !wasIgnored
              ? rules.ignoreReason(
                  texts: [r[11] as String?, messages[id]],
                  culprit: r[12] as String?)
              : null;
          if (why != null) {
            (status, auto) = ('ignored', 'ignored: $why');
          } else if (quiet > 0 &&
              now.difference(received).inDays >= quiet &&
              (autoAt == null || autoAt.isBefore(received))) {
            (status, auto) = ('resolved', 'resolved: quiet for $quiet days');
          }
        }
        final s = issueSignals(
          type: r[1] as String,
          status: status,
          affectedUsers: r[3] as int,
          eventCount: r[4] as int,
          firstSeenAt: (r[5] as DateTime).toUtc(),
          lastSeenAt: lastSeen,
          hourly: hourly[id] ?? const [],
          actors: t?.actors ?? 0,
          actors24h: t?.actors24h,
          actors7d: t?.actors7d,
          simulatorOnly: t?.sim ?? false,
          authOnly: t?.auth ?? false,
          deviceLoop: loops.contains(id),
          expected: t?.expected ?? false,
          faultClass: t?.faultClass,
          issueRelease: r[17] as String?,
          release: release,
          now: now,
        );
        final found = suspects[id];
        final newSuspects =
            found != null && suspectKey(found) != suspectKey(r[15] as List)
                ? found
                : null;
        if (auto == null &&
            newSuspects == null &&
            s.priority == r[7] &&
            s.spike == r[9] &&
            s.noise == r[10] &&
            s.reasons.join('\n') == (r[8] as List).join('\n')) {
          continue;
        }
        rows.add({
          'id': id,
          'priority': s.priority,
          'reasons': s.reasons,
          'spike': s.spike,
          'noise': s.noise,
          'status': auto == null ? null : status,
          'auto': auto,
          'seen': (auto != null && auto.startsWith('resolved: quiet')
                  ? received
                  : lastSeen)
              .toIso8601String(),
          'suspects': newSuspects,
        });
      }
      for (var i = 0; i < rows.length; i += 500) {
        final chunk = rows.sublist(i, (i + 500).clamp(0, rows.length));
        await pool.runTx((tx) async {
          await tx.execute(
            Sql.named(
                'SELECT 1 FROM issues WHERE id = ANY(@ids) ORDER BY fingerprint COLLATE "C" FOR UPDATE'),
            parameters: {
              'ids': [for (final c in chunk) c['id'] as String]
            },
          );
          await tx.execute(
            Sql.named('''
              UPDATE issues i SET
                priority = s.priority,
                priority_reasons = ARRAY(SELECT jsonb_array_elements_text(s.reasons)),
                spike = s.spike,
                spike_at = CASE WHEN s.spike AND NOT i.spike THEN now() ELSE i.spike_at END,
                noise_reason = s.noise,
                status = CASE WHEN s.apply THEN s.status ELSE i.status END,
                resolved_at = CASE WHEN s.apply THEN (CASE WHEN s.status = 'resolved' THEN now() END) ELSE i.resolved_at END,
                resolved_in_release = CASE WHEN s.apply AND s.status = 'resolved' THEN (
                  SELECT release FROM releases
                  WHERE project_id = i.project_id AND lower(environment) IN ('production', 'prod', 'release')
                  GROUP BY release ORDER BY MIN(first_seen_at) DESC LIMIT 1
                ) ELSE i.resolved_in_release END,
                auto_status_at = CASE WHEN s.apply THEN now() ELSE i.auto_status_at END,
                auto_status_reason = CASE WHEN s.apply THEN s.auto ELSE i.auto_status_reason END,
                suspects = COALESCE(s.suspects, i.suspects)
              FROM (
                SELECT r.*, i.status = 'open' AND r.status IS NOT NULL AND (
                  CASE WHEN r.auto LIKE 'resolved: quiet%'
                    THEN COALESCE((SELECT MAX(h.receive_hour) FROM rollup_issue_hour h WHERE h.issue_id = i.id), i.last_seen_at) <= r.seen
                    ELSE i.last_seen_at <= r.seen
                  END
                ) AS apply
                FROM jsonb_to_recordset(@rows::jsonb)
                  AS r(id text, priority int, reasons jsonb, spike boolean, noise text, status text, auto text, seen timestamptz,
                     suspects jsonb)
                JOIN issues i ON i.id = r.id
              ) s
              WHERE i.project_id = @pid AND i.id = s.id
            '''),
            parameters: {...params, 'rows': jsonEncode(chunk)},
          );
        });
      }
      changed += rows.length;
    }
    return changed;
  }

  /// Delete expired raw events for every project. Rollups and issue counts are kept.
  Future<Map<String, int>> runEventRetentionForAllProjects(
      {int batchSize = 10000}) async {
    final conn = await db.connect();
    final rows = await conn.execute('SELECT id, settings FROM projects');
    final out = <String, int>{};
    for (final row in rows) {
      final projectId = row[0] as String;
      final settings = row[1] is Map
          ? Map<String, dynamic>.from(row[1] as Map)
          : <String, dynamic>{};
      final retention = retentionFromSettings(settings);
      if (!retention.enabled) continue;
      final deleted = await purgeExpiredEvents(projectId,
          retention: retention, batchSize: batchSize);
      if (deleted > 0) out[projectId] = deleted;
    }
    return out;
  }

  /// Purge raw events past per-project retention windows. Does not touch rollups.
  Future<int> purgeExpiredEvents(
    String projectId, {
    required ProjectRetentionConfig retention,
    int batchSize = 10000,
  }) async {
    if (!retention.enabled) return 0;
    final conn = await db.connect();
    var total = 0;
    final partitioned =
        eventsPartitions && await _isPartitioned(conn, 'events');
    if (partitioned) {
      final keepDays = retention.errorDays == 0
          ? retention.routineDays
          : (retention.errorDays > retention.routineDays
              ? retention.errorDays
              : retention.routineDays);
      if (retention.errorDays != 0) {
        total += await PartitionManager(db).dropExpiredPartitions(
          cutoff: DateTime.now().toUtc().subtract(Duration(days: keepDays)),
        );
      }
    }
    final routineCutoff =
        DateTime.now().toUtc().subtract(Duration(days: retention.routineDays));
    total += await _deleteExpiredEventBatch(
      conn,
      projectId: projectId,
      cutoff: routineCutoff,
      predicate: sqlRoutineRetentionEvent,
      batchSize: batchSize,
    );
    if (retention.errorDays > 0) {
      final errorCutoff =
          DateTime.now().toUtc().subtract(Duration(days: retention.errorDays));
      total += await _deleteExpiredEventBatch(
        conn,
        projectId: projectId,
        cutoff: errorCutoff,
        predicate: sqlErrorRetentionEvent,
        batchSize: batchSize,
      );
    }
    await _deleteExpiredSessionBatch(
      conn,
      projectId: projectId,
      cutoff: routineCutoff,
      batchSize: batchSize,
    );
    return total;
  }

  /// Drop aged operational rows. Daily identity stats stay unless [identityDailyStatsDays] > 0.
  Future<int> purgeOperationalTables({
    int batchSize = 10000,
    int? uptimeProbeDays,
    int? notificationDeliveryDays,
    int? healthCheckRunDays,
    int? dashboardLogDays,
    int? identityDailyStatsDays,
  }) async {
    final conn = await db.connect();
    var total = 0;
    total += await _deleteAgedRows(
      conn,
      table: 'uptime_probes',
      timeCol: 'checked_at',
      days: uptimeProbeDays ?? this.uptimeProbeDays,
      batchSize: batchSize,
    );
    total += await _deleteAgedRows(
      conn,
      table: 'notification_deliveries',
      timeCol: 'created_at',
      days: notificationDeliveryDays ?? this.notificationDeliveryDays,
      batchSize: batchSize,
    );
    total += await _deleteAgedRows(
      conn,
      table: 'health_check_runs',
      timeCol: 'started_at',
      days: healthCheckRunDays ?? this.healthCheckRunDays,
      batchSize: batchSize,
    );
    total += await _deleteAgedRows(
      conn,
      table: 'dashboard_logs',
      timeCol: 'created_at',
      days: dashboardLogDays ?? this.dashboardLogDays,
      batchSize: batchSize,
    );
    total += await expireIdentityPii();
    final hasEventIds =
        await conn.execute("SELECT to_regclass('event_ids_recent')::text");
    if (hasEventIds.first[0] != null) {
      total += await _deleteAgedRows(
        conn,
        table: 'event_ids_recent',
        timeCol: 'received_at',
        days: 45,
        batchSize: batchSize,
      );
    }
    final identityDays = identityDailyStatsDays ?? this.identityDailyStatsDays;
    total += await _deleteAgedRows(
      conn,
      table: 'user_daily_stats',
      timeCol: 'date',
      days: identityDays,
      batchSize: batchSize,
      dateCol: true,
    );
    total += await _deleteAgedRows(
      conn,
      table: 'device_daily_stats',
      timeCol: 'date',
      days: identityDays,
      batchSize: batchSize,
      dateCol: true,
    );
    final hits =
        await conn.execute("SELECT to_regclass('pattern_session_hits')::text");
    if (hits.first[0] != null) {
      total += await _deleteAgedRows(
        conn,
        table: 'pattern_session_hits',
        timeCol: 'received_at',
        days: 14,
        batchSize: batchSize,
      );
    }
    final scans =
        await conn.execute("SELECT to_regclass('onboarding_scans')::text");
    if (scans.first[0] != null) {
      total += await _deleteAgedRows(
        conn,
        table: 'onboarding_reports',
        timeCol: 'created_at',
        days: 180,
        batchSize: batchSize,
      );
      total += await _deleteAgedRows(
        conn,
        table: 'onboarding_scans',
        timeCol: 'created_at',
        days: 180,
        batchSize: batchSize,
      );
    }
    final problems =
        await conn.execute("SELECT to_regclass('detected_problems')::text");
    if (problems.first[0] != null) {
      while (true) {
        final rows = await conn.execute(
          Sql.named('''
            DELETE FROM detected_problems
            WHERE ctid IN (
              SELECT ctid FROM detected_problems
              WHERE status = 'resolved'
                AND COALESCE(resolved_at, updated_at) < now() - interval '180 days'
              LIMIT @limit
            )
            RETURNING 1
          '''),
          parameters: {'limit': batchSize},
        );
        total += rows.length;
        if (rows.length < batchSize) break;
      }
    }
    return total;
  }

  /// Null identity PII on user_stats whose last seen is older than 90 days.
  Future<int> expireIdentityPii({Session? conn}) async {
    final c = conn ?? await db.connect();
    final rows = await c.execute('''
      UPDATE user_stats
      SET email = NULL, display_name = NULL, phone = NULL, username = NULL
      WHERE last_seen_at < now() - interval '90 days'
        AND (email IS NOT NULL OR display_name IS NOT NULL OR phone IS NOT NULL OR username IS NOT NULL)
    ''');
    return rows.affectedRows;
  }

  Future<void> _deleteExpiredSessionBatch(
    Session conn, {
    required String projectId,
    required DateTime cutoff,
    required int batchSize,
  }) async {
    while (true) {
      final rows = await conn.execute(
        Sql.named('''
          DELETE FROM app_sessions
          WHERE id IN (
            SELECT id FROM app_sessions
            WHERE project_id = @pid AND started_at < @cutoff::timestamptz
            LIMIT @limit
          )
          RETURNING id
        '''),
        parameters: {'pid': projectId, 'cutoff': cutoff, 'limit': batchSize},
      );
      if (rows.length < batchSize) break;
    }
  }

  Future<int> _deleteAgedRows(
    Session conn, {
    required String table,
    required String timeCol,
    required int days,
    required int batchSize,
    bool dateCol = false,
  }) async {
    if (days <= 0) return 0;
    var total = 0;
    final cutoff = dateCol
        ? '(CURRENT_DATE - @days::int)'
        : "now() - (@days::text || ' days')::interval";
    while (true) {
      final rows = await conn.execute(
        Sql.named('''
          DELETE FROM $table
          WHERE ctid IN (
            SELECT ctid FROM $table
            WHERE $timeCol < $cutoff
            LIMIT @limit
          )
          RETURNING 1
        '''),
        parameters: {'days': days, 'limit': batchSize},
      );
      total += rows.length;
      if (rows.length < batchSize) break;
    }
    return total;
  }

  Future<int> _deleteExpiredEventBatch(
    Session conn, {
    required String projectId,
    required DateTime cutoff,
    required String predicate,
    required int batchSize,
  }) async {
    var total = 0;
    while (true) {
      final rows = await conn.execute(
        Sql.named('''
          DELETE FROM events
          WHERE id IN (
            SELECT id FROM events
            WHERE project_id = @pid
              AND occurred_at < @cutoff::timestamptz
              AND $predicate
            LIMIT @limit
          )
          RETURNING id
        '''),
        parameters: {'pid': projectId, 'cutoff': cutoff, 'limit': batchSize},
      );
      total += rows.length;
      if (rows.length < batchSize) break;
    }
    return total;
  }

  Future<void> appendDashboardLog({
    required String projectId,
    String? userId,
    required String level,
    required String message,
    String? route,
    Map<String, dynamic>? context,
  }) async {
    final conn = await db.connect();
    final lvl = {'error', 'warning', 'info'}.contains(level) ? level : 'error';
    await conn.execute(
      Sql.named('''
        INSERT INTO dashboard_logs (id, project_id, user_id, level, message, route, context)
        VALUES (@id, @pid, @uid, @lvl, @msg, @route, @ctx::jsonb)
      '''),
      parameters: {
        'id': newId(),
        'pid': projectId,
        'uid': userId,
        'lvl': lvl,
        'msg': message.length > 4000 ? message.substring(0, 4000) : message,
        'route': route,
        'ctx': jsonEncode(context ?? {}),
      },
    );
  }

  Future<List<Map<String, dynamic>>> listDashboardLogs(
    String projectId, {
    int limit = 100,
    String? level,
  }) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('''
        SELECT l.id, l.level, l.message, l.route, l.context, l.created_at, u.email
        FROM dashboard_logs l
        LEFT JOIN dashboard_users u ON u.id = l.user_id
        WHERE l.project_id = @pid
          AND (@lvl::text IS NULL OR l.level = @lvl::text)
        ORDER BY l.created_at DESC
        LIMIT @lim
      '''),
      parameters: {'pid': projectId, 'lvl': level, 'lim': limit.clamp(1, 500)},
    );
    return rows
        .map((r) => {
              'id': r[0],
              'level': r[1],
              'message': r[2],
              'route': r[3],
              'context': r[4] is Map
                  ? Map<String, dynamic>.from(r[4] as Map)
                  : <String, dynamic>{},
              'createdAt': (r[5] as DateTime).toUtc().toIso8601String(),
              'userEmail': r[6],
            })
        .toList();
  }

  Future<String?> projectDisplayName(String projectId) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('SELECT name FROM projects WHERE id = @pid'),
      parameters: {'pid': projectId},
    );
    if (rows.isEmpty) return null;
    return rows.first[0] as String;
  }

  Future<Map<String, dynamic>?> createShareToken({
    required String projectId,
    required String resourceType,
    required String resourceId,
    String? createdBy,
    int expiresInDays = 30,
  }) async {
    if (!{'event', 'issue'}.contains(resourceType))
      throw ArgumentError('Invalid resource type');

    if (resourceType == 'event') {
      if (await getEvent(projectId, resourceId) == null) return null;
    } else if (await getIssue(projectId, resourceId) == null) {
      return null;
    }

    final token = newToken();
    final expiresAt =
        DateTime.now().toUtc().add(Duration(days: expiresInDays.clamp(1, 365)));
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        INSERT INTO share_tokens (id, project_id, resource_type, resource_id, token_hash, expires_at, created_by)
        VALUES (@id, @pid, @type, @rid, @hash, @exp, @uid)
      '''),
      parameters: {
        'id': newId(),
        'pid': projectId,
        'type': resourceType,
        'rid': resourceId,
        'hash': hashToken(token),
        'exp': expiresAt,
        'uid': createdBy,
      },
    );
    return {
      'token': token,
      'expiresAt': expiresAt.toIso8601String(),
      'resourceType': resourceType,
      'resourceId': resourceId,
    };
  }

  /// Read-only notification link — filters live in [payload], not the URL.
  Future<Map<String, dynamic>?> createAlertShareToken({
    required String projectId,
    required String dedupKey,
    required Map<String, dynamic> payload,
    int expiresInHours = 168,
  }) async {
    final token = newToken();
    final expiresAt = DateTime.now()
        .toUtc()
        .add(Duration(hours: expiresInHours.clamp(1, 8760)));
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        INSERT INTO share_tokens (id, project_id, resource_type, resource_id, token_hash, expires_at, payload)
        VALUES (@id, @pid, 'alert', @rid, @hash, @exp, @payload::jsonb)
      '''),
      parameters: {
        'id': newId(),
        'pid': projectId,
        'rid': dedupKey,
        'hash': hashToken(token),
        'exp': expiresAt,
        'payload': jsonEncode(payload),
      },
    );
    return {'token': token, 'expiresAt': expiresAt.toIso8601String()};
  }

  Future<Map<String, dynamic>> createReportShareToken({
    required String projectId,
    required Map<String, dynamic> payload,
    String? createdBy,
    int expiresInDays = 30,
  }) async {
    final token = newToken();
    final expiresAt =
        DateTime.now().toUtc().add(Duration(days: expiresInDays.clamp(1, 365)));
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        INSERT INTO share_tokens (id, project_id, resource_type, resource_id, token_hash, expires_at, created_by, payload)
        VALUES (@id, @pid, 'report', @pid, @hash, @exp, @uid, @payload::jsonb)
      '''),
      parameters: {
        'id': newId(),
        'pid': projectId,
        'hash': hashToken(token),
        'exp': expiresAt,
        'uid': createdBy,
        'payload': jsonEncode(payload),
      },
    );
    return {'token': token, 'expiresAt': expiresAt.toIso8601String()};
  }

  /// Read-only WAF rejects page — filters live in [payload], resolved on open.
  Future<Map<String, dynamic>> createWafShareToken({
    required String projectId,
    required Map<String, dynamic> filters,
    String? createdBy,
    int expiresInDays = 30,
  }) async {
    final token = newToken();
    final expiresAt =
        DateTime.now().toUtc().add(Duration(days: expiresInDays.clamp(1, 365)));
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        INSERT INTO share_tokens (id, project_id, resource_type, resource_id, token_hash, expires_at, created_by, payload)
        VALUES (@id, @pid, 'waf', @pid, @hash, @exp, @uid, @payload::jsonb)
      '''),
      parameters: {
        'id': newId(),
        'pid': projectId,
        'hash': hashToken(token),
        'exp': expiresAt,
        'uid': createdBy,
        'payload': jsonEncode({'filters': filters}),
      },
    );
    return {'token': token, 'expiresAt': expiresAt.toIso8601String()};
  }

  /// Share live uptime history for [days] (resolved at view time).
  Future<Map<String, dynamic>> createUptimeShareToken({
    required String projectId,
    int days = kUptimeHistoryDefaultDays,
    String? createdBy,
    int expiresInDays = 30,
  }) async {
    final token = newToken();
    final expiresAt =
        DateTime.now().toUtc().add(Duration(days: expiresInDays.clamp(1, 90)));
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        INSERT INTO share_tokens (id, project_id, resource_type, resource_id, token_hash, expires_at, created_by, payload)
        VALUES (@id, @pid, 'uptime', @pid, @hash, @exp, @uid, @payload::jsonb)
      '''),
      parameters: {
        'id': newId(),
        'pid': projectId,
        'hash': hashToken(token),
        'exp': expiresAt,
        'uid': createdBy,
        'payload':
            jsonEncode({'days': days.clamp(1, kUptimeProbeRetentionDays)}),
      },
    );
    return {
      'token': token,
      'expiresAt': expiresAt.toIso8601String(),
      'days': days.clamp(1, kUptimeProbeRetentionDays)
    };
  }

  /// Stable per-project share link — payload updates on each health check run.
  Future<Map<String, dynamic>> upsertHealthCheckShareSnapshot({
    required String projectId,
    required Map<String, dynamic> snapshot,
    String? createdBy,
    int expiresInDays = 365,
  }) async {
    final conn = await db.connect();
    final projRows = await conn.execute(
      Sql.named('SELECT settings FROM projects WHERE id = @id FOR UPDATE'),
      parameters: {'id': projectId},
    );
    if (projRows.isEmpty) throw ArgumentError('Project not found');

    final settings = projRows.first[0] is Map
        ? Map<String, dynamic>.from(projRows.first[0] as Map)
        : <String, dynamic>{};
    final healthCheck = settings['healthCheck'] is Map
        ? Map<String, dynamic>.from(settings['healthCheck'] as Map)
        : <String, dynamic>{};
    final shareMeta = healthCheck['share'] is Map
        ? Map<String, dynamic>.from(healthCheck['share'] as Map)
        : <String, dynamic>{};

    final expiresAt = DateTime.now()
        .toUtc()
        .add(Duration(days: expiresInDays.clamp(30, 365)));
    final token = (shareMeta['token'] as String?)?.trim();
    final useToken = token != null && token.isNotEmpty ? token : newToken();
    final payloadJson = jsonEncode(snapshot);

    final existing = await conn.execute(
      Sql.named('''
        SELECT 1 FROM share_tokens
        WHERE project_id = @pid AND resource_type = 'health_check' AND token_hash = @hash
          AND revoked_at IS NULL
        LIMIT 1
      '''),
      parameters: {'pid': projectId, 'hash': hashToken(useToken)},
    );

    if (existing.isNotEmpty) {
      await conn.execute(
        Sql.named('''
          UPDATE share_tokens
          SET payload = @payload::jsonb, expires_at = @exp
          WHERE project_id = @pid AND resource_type = 'health_check' AND token_hash = @hash
            AND revoked_at IS NULL
        '''),
        parameters: {
          'payload': payloadJson,
          'exp': expiresAt,
          'pid': projectId,
          'hash': hashToken(useToken),
        },
      );
    } else {
      await conn.execute(
        Sql.named('''
          INSERT INTO share_tokens (id, project_id, resource_type, resource_id, token_hash, expires_at, created_by, payload)
          VALUES (@id, @pid, 'health_check', @pid, @hash, @exp, @uid, @payload::jsonb)
        '''),
        parameters: {
          'id': newId(),
          'pid': projectId,
          'hash': hashToken(useToken),
          'exp': expiresAt,
          'uid': createdBy,
          'payload': payloadJson,
        },
      );
    }

    final share = {
      'token': useToken,
      'expiresAt': expiresAt.toIso8601String(),
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
    };
    healthCheck['share'] = share;
    await conn.execute(
      Sql.named('''
        UPDATE projects SET settings = jsonb_set(
          COALESCE(settings, '{}'::jsonb),
          '{healthCheck}',
          @hc::jsonb,
          true
        )
        WHERE id = @id
      '''),
      parameters: {'id': projectId, 'hc': jsonEncode(healthCheck)},
    );
    return share;
  }

  Future<Map<String, dynamic>?> getHealthCheckShareMeta(
      String projectId) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named("SELECT settings->'healthCheck' FROM projects WHERE id = @id"),
      parameters: {'id': projectId},
    );
    if (rows.isEmpty) return null;
    final raw = rows.first[0];
    if (raw is! Map) return null;
    final healthCheck = Map<String, dynamic>.from(raw);
    final share = healthCheck['share'];
    if (share is! Map) return null;
    final token = share['token']?.toString();
    if (token == null || token.isEmpty) return null;

    final valid = await conn.execute(
      Sql.named('''
        SELECT expires_at FROM share_tokens
        WHERE project_id = @pid AND resource_type = 'health_check' AND token_hash = @hash
          AND revoked_at IS NULL AND expires_at > now()
        LIMIT 1
      '''),
      parameters: {'pid': projectId, 'hash': hashToken(token)},
    );
    if (valid.isEmpty) return null;

    return {
      'token': token,
      'expiresAt': (valid.first[0] as DateTime).toUtc().toIso8601String(),
      'updatedAt': share['updatedAt'],
    };
  }

  Future<Map<String, dynamic>?> resolveShareToken(String rawToken) async {
    if (rawToken.isEmpty || rawToken.length > 128) return null;
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('''
        SELECT project_id, resource_type, resource_id, expires_at, payload
        FROM share_tokens
        WHERE token_hash = @hash AND revoked_at IS NULL AND expires_at > now()
        LIMIT 1
      '''),
      parameters: {'hash': hashToken(rawToken)},
    );
    if (rows.isEmpty) return null;
    final r = rows.first;
    return {
      'projectId': r[0],
      'resourceType': r[1],
      'resourceId': r[2],
      'expiresAt': (r[3] as DateTime).toUtc().toIso8601String(),
      if (r[4] != null) 'payload': r[4],
    };
  }
}
