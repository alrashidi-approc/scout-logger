import 'dart:convert';

import 'package:postgres/postgres.dart';
import 'package:scout_server/db/scout_db.dart';

import 'event_filters.dart';
import 'ids.dart';
import 'insights.dart';

class RegroupReport {
  const RegroupReport({
    required this.issues,
    required this.groups,
    required this.written,
    required this.lines,
  });

  final int issues;
  final int groups;
  final bool written;
  final List<String> lines;

  String get text => ['$issues issues → $groups groups', ...lines].join('\n');
}

/// Recompute v3 fingerprints for [projectId]. Dry-run writes nothing.
Future<RegroupReport> regroupIssues(
  ScoutDb db, {
  required String projectId,
  required bool apply,
  bool payloadSplit = true,
}) async {
  final conn = await db.connect();
  await _requireEventDetails(conn, projectId: projectId, payloadSplit: payloadSplit);

  final settingsRow = await conn.execute(
    Sql.named('SELECT settings FROM projects WHERE id = @id'),
    parameters: {'id': projectId},
  );
  if (settingsRow.isEmpty) throw ArgumentError('Project not found');
  final raw = settingsRow.first[0];
  final settings = raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
  final packages = inAppPackagesFromSettings(settings) ?? await _projectPackages(conn, projectId, payloadSplit);

  final issueRows = await conn.execute(
    Sql.named('''
      SELECT id, fingerprint, type, title, status, first_seen_at, event_count
      FROM issues
      WHERE project_id = @pid AND status <> 'ignored'
      ORDER BY first_seen_at, id
    '''),
    parameters: {'pid': projectId},
  );

  final snaps = [
    for (final r in issueRows)
      _IssueSnap(
        id: r[0] as String,
        fingerprint: r[1] as String,
        type: r[2] as String,
        title: r[3] as String,
        status: r[4] as String? ?? 'open',
        firstSeenAt: r[5] as DateTime,
        eventCount: r[6] as int? ?? 0,
      ),
  ];

  final splitLines = <String>[];
  final eventGroups = <String>{};
  for (final snap in snaps) {
    final buckets = await _eventFingerprints(conn, projectId, snap, packages, payloadSplit);
    eventGroups.addAll(buckets.keys);
    if (snap.type == 'network' && buckets.length > 1) {
      final counts = [for (final e in buckets.entries) '${_groupLabel(e.key, e.value.sample)}=${e.value.count}'];
      splitLines.add('split ${snap.id}: ${counts.join(' ')}');
    }
  }

  final groups = <String, List<_IssueSnap>>{};
  for (final snap in snaps) {
    final v3 = await _v3ForIssue(conn, projectId, snap, packages, payloadSplit);
    groups.putIfAbsent(v3, () => []).add(snap);
  }

  final lines = <String>[
    ...splitLines,
    for (final e in groups.entries)
      if (!(e.value.length == 1 && e.value.first.fingerprint == e.key))
        '${e.value.length} → ${e.key.substring(0, e.key.length.clamp(0, 18))}…  ${e.value.map((i) => i.title).take(3).join(' | ')}',
  ];
  final groupCount = eventGroups.isEmpty ? groups.length : eventGroups.length;

  if (!apply) {
    return RegroupReport(issues: issueRows.length, groups: groupCount, written: false, lines: lines);
  }

  for (final snap in snaps) {
    await _splitIssue(db, projectId, snap, packages, payloadSplit);
  }

  final afterSplit = await conn.execute(
    Sql.named('''
      SELECT id, fingerprint, type, title, status, first_seen_at, event_count
      FROM issues
      WHERE project_id = @pid AND status <> 'ignored'
      ORDER BY first_seen_at, id
    '''),
    parameters: {'pid': projectId},
  );
  final merged = <String, List<_IssueSnap>>{};
  for (final r in afterSplit) {
    final snap = _IssueSnap(
      id: r[0] as String,
      fingerprint: r[1] as String,
      type: r[2] as String,
      title: r[3] as String,
      status: r[4] as String? ?? 'open',
      firstSeenAt: r[5] as DateTime,
      eventCount: r[6] as int? ?? 0,
    );
    final v3 = await _v3ForIssue(conn, projectId, snap, packages, payloadSplit);
    merged.putIfAbsent(v3, () => []).add(snap);
  }
  for (final e in merged.entries) {
    await _mergeGroup(db, projectId, e.key, e.value);
  }
  return RegroupReport(issues: issueRows.length, groups: groupCount, written: true, lines: lines);
}

class _IssueSnap {
  const _IssueSnap({
    required this.id,
    required this.fingerprint,
    required this.type,
    required this.title,
    required this.status,
    required this.firstSeenAt,
    required this.eventCount,
  });

  final String id;
  final String fingerprint;
  final String type;
  final String title;
  final String status;
  final DateTime firstSeenAt;
  final int eventCount;
}

class _Bucket {
  _Bucket(this.sample);
  final Map<String, dynamic> sample;
  var count = 0;
}

String _groupLabel(String fp, Map<String, dynamic> payload) {
  final network = payload['network'] is Map ? Map<String, dynamic>.from(payload['network'] as Map) : payload;
  return networkFailureGroup(network);
}

String _payloadExpr({required bool payloadSplit}) => sqlFullPayload(details: payloadSplit);

Future<void> _requireEventDetails(
  Session conn, {
  required String projectId,
  required bool payloadSplit,
}) async {
  if (!payloadSplit) return;
  final missing = await conn.execute(
    Sql.named('''
      SELECT count(*)::int FROM events e
      WHERE e.project_id = @pid
        AND NOT EXISTS (
          SELECT 1 FROM event_details d
          WHERE d.event_id = e.id AND d.received_at = e.received_at
        )
    '''),
    parameters: {'pid': projectId},
  );
  final n = missing.first[0] as int? ?? 0;
  if (n > 0) {
    throw StateError(
      'PAYLOAD_SPLIT on but $n event(s) in project $projectId lack event_details — refusing regroup',
    );
  }
}

Future<Map<String, _Bucket>> _eventFingerprints(
  Session conn,
  String projectId,
  _IssueSnap issue,
  List<String>? packages,
  bool payloadSplit,
) async {
  final rows = await conn.execute(
    Sql.named('''
      SELECT type, ${_payloadExpr(payloadSplit: payloadSplit)}
      FROM events
      WHERE project_id = @pid AND issue_id = @id
    '''),
    parameters: {'pid': projectId, 'id': issue.id},
  );
  final buckets = <String, _Bucket>{};
  for (final r in rows) {
    final type = r[0] as String? ?? issue.type;
    final payload = _payload(r[1]);
    final fp = eventFingerprint(type, payload, inAppPackages: packages);
    final bucket = buckets.putIfAbsent(fp, () => _Bucket(payload));
    bucket.count++;
  }
  return buckets;
}

Future<void> _splitIssue(
  ScoutDb db,
  String projectId,
  _IssueSnap issue,
  List<String>? packages,
  bool payloadSplit,
) async {
  final conn = await db.connect();
  final buckets = await _eventFingerprints(conn, projectId, issue, packages, payloadSplit);
  if (buckets.length <= 1) return;
  final ranked = buckets.entries.toList()..sort((a, b) => b.value.count.compareTo(a.value.count));
  final keeperFp = ranked.first.key;
  await db.pool.runTx((tx) async {
    if (issue.fingerprint != keeperFp) {
      await tx.execute(
        Sql.named('UPDATE issues SET fingerprint = @fp WHERE id = @id'),
        parameters: {'id': issue.id, 'fp': keeperFp},
      );
    }
    for (final extra in ranked.skip(1)) {
      final id = newId();
      final title = eventTitle(issue.type, extra.value.sample);
      await tx.execute(
        Sql.named('''
          INSERT INTO issues (id, project_id, fingerprint, type, title, first_seen_at, last_seen_at, event_count, status)
          SELECT @id, project_id, @fp, type, @title, first_seen_at, last_seen_at, @n, status
          FROM issues WHERE id = @src
        '''),
        parameters: {
          'id': id,
          'fp': extra.key,
          'title': title,
          'n': extra.value.count,
          'src': issue.id,
        },
      );
      await tx.execute(
        Sql.named('''
          UPDATE events SET issue_id = @to
          WHERE project_id = @pid AND issue_id = @from
            AND id IN (
              SELECT id FROM events WHERE project_id = @pid AND issue_id = @from
            )
        '''),
        parameters: {'to': id, 'pid': projectId, 'from': issue.id},
      );
      // Re-point only events whose fingerprint matches this bucket.
      final events = await tx.execute(
        Sql.named('''
          SELECT id, type, ${_payloadExpr(payloadSplit: payloadSplit)}
          FROM events WHERE project_id = @pid AND issue_id = @to
        '''),
        parameters: {'pid': projectId, 'to': id},
      );
      for (final r in events) {
        final payload = _payload(r[2]);
        final fp = eventFingerprint(r[1] as String? ?? issue.type, payload, inAppPackages: packages);
        if (fp == extra.key) continue;
        await tx.execute(
          Sql.named('UPDATE events SET issue_id = @from WHERE id = @id'),
          parameters: {'from': issue.id, 'id': r[0]},
        );
      }
    }
    final n = await tx.execute(
      Sql.named('SELECT count(*)::int FROM events WHERE project_id = @pid AND issue_id = @id'),
      parameters: {'pid': projectId, 'id': issue.id},
    );
    await tx.execute(
      Sql.named('UPDATE issues SET event_count = @n WHERE id = @id'),
      parameters: {'id': issue.id, 'n': n.first[0]},
    );
  });
}

Future<String> _v3ForIssue(
  Session conn,
  String projectId,
  _IssueSnap issue,
  List<String>? packages,
  bool payloadSplit,
) async {
  final rows = await conn.execute(
    Sql.named('''
      SELECT type, ${_payloadExpr(payloadSplit: payloadSplit)}
      FROM events
      WHERE project_id = @pid AND issue_id = @id
      ORDER BY occurred_at DESC
      LIMIT 20
    '''),
    parameters: {'pid': projectId, 'id': issue.id},
  );
  if (rows.isEmpty) {
    return issue.fingerprint.startsWith('v3:') ? issue.fingerprint : issue.fingerprint;
  }
  final counts = <String, int>{};
  for (final r in rows) {
    final type = r[0] as String? ?? issue.type;
    final payload = _payload(r[1]);
    final fp = eventFingerprint(type, payload, inAppPackages: packages);
    counts[fp] = (counts[fp] ?? 0) + 1;
  }
  return counts.entries.reduce((a, b) => a.value >= b.value ? a : b).key;
}

Map<String, dynamic> _payload(dynamic raw) {
  if (raw is Map) return Map<String, dynamic>.from(raw);
  if (raw is String) return Map<String, dynamic>.from(jsonDecode(raw) as Map);
  return <String, dynamic>{};
}

Future<List<String>?> _projectPackages(Session conn, String projectId, bool payloadSplit) async {
  final rows = await conn.execute(
    Sql.named('''
      SELECT ${_payloadExpr(payloadSplit: payloadSplit)}
      FROM events
      WHERE project_id = @pid AND type IN ('error', 'crash')
      ORDER BY occurred_at DESC
      LIMIT 200
    '''),
    parameters: {'pid': projectId},
  );
  final counts = <String, int>{};
  for (final r in rows) {
    for (final pkg in inferInAppPackages(
      (_payload(r[0])['stack'] ?? _payload(r[0])['stackTrace'])?.toString(),
    )) {
      counts[pkg] = (counts[pkg] ?? 0) + 1;
    }
  }
  if (counts.isEmpty) return null;
  final top = counts.values.reduce((a, b) => a > b ? a : b);
  return [for (final e in counts.entries) if (e.value == top) e.key]..sort();
}

Future<void> _mergeGroup(ScoutDb db, String projectId, String v3, List<_IssueSnap> group) async {
  group.sort((a, b) {
    final t = a.firstSeenAt.compareTo(b.firstSeenAt);
    return t != 0 ? t : a.id.compareTo(b.id);
  });
  final keeper = group.first;
  final open = group.any((i) => i.status == 'open');
  final status = open ? 'open' : keeper.status;
  // Lifetime counts survive retention; don't collapse to retained-row COUNT.
  final lifetime = group.fold<int>(0, (sum, i) => sum + i.eventCount);

  await db.pool.runTx((tx) async {
    for (final donor in group.skip(1)) {
      await _repoint(tx, 'events', donor.id, keeper.id);
      await _repoint(tx, 'issue_notes', donor.id, keeper.id);
      await _repointIssueRollups(tx, donor.id, keeper.id);
      await tx.execute(
        Sql.named('''
          INSERT INTO issue_aliases (project_id, old_fingerprint, issue_id)
          VALUES (@pid, @fp, @id)
          ON CONFLICT (project_id, old_fingerprint) DO UPDATE SET issue_id = EXCLUDED.issue_id
        '''),
        parameters: {'pid': projectId, 'fp': donor.fingerprint, 'id': keeper.id},
      );
      await tx.execute(
        Sql.named("UPDATE issues SET status = 'ignored', event_count = 0, fingerprint = @fp WHERE id = @id"),
        parameters: {'id': donor.id, 'fp': 'merged:${donor.id}'},
      );
    }
    if (keeper.fingerprint != v3) {
      await tx.execute(
        Sql.named('''
          INSERT INTO issue_aliases (project_id, old_fingerprint, issue_id)
          VALUES (@pid, @fp, @id)
          ON CONFLICT (project_id, old_fingerprint) DO UPDATE SET issue_id = EXCLUDED.issue_id
        '''),
        parameters: {'pid': projectId, 'fp': keeper.fingerprint, 'id': keeper.id},
      );
    }
    final bounds = await tx.execute(
      Sql.named('''
        SELECT MIN(occurred_at),
               MAX(occurred_at),
               COUNT(DISTINCT user_id) FILTER (WHERE user_id IS NOT NULL AND user_id <> '')::int
        FROM events WHERE project_id = @pid AND issue_id = @id
      '''),
      parameters: {'pid': projectId, 'id': keeper.id},
    );
    await tx.execute(
      Sql.named('''
        UPDATE issues SET
          fingerprint = @fp,
          status = @status,
          event_count = @n,
          affected_users = GREATEST(affected_users, @au),
          first_seen_at = COALESCE(@first, first_seen_at),
          last_seen_at = COALESCE(@last, last_seen_at)
        WHERE id = @id
      '''),
      parameters: {
        'id': keeper.id,
        'fp': v3,
        'status': status,
        'n': lifetime,
        'au': bounds.first[2] as int? ?? 0,
        'first': bounds.first[0],
        'last': bounds.first[1],
      },
    );
  });
}

Future<void> _repoint(Session conn, String table, String from, String to) async {
  while (true) {
    final updated = await conn.execute(
      Sql.named('''
        UPDATE $table SET issue_id = @to
        WHERE id IN (SELECT id FROM $table WHERE issue_id = @from LIMIT 5000)
      '''),
      parameters: {'from': from, 'to': to},
    );
    if (updated.affectedRows == 0) return;
  }
}

Future<void> _repointIssueRollups(Session conn, String from, String to) async {
  await conn.execute(
    Sql.named('''
      INSERT INTO rollup_issue_hour (project_id, issue_id, receive_hour, device_hour, events, errors, crashes)
      SELECT project_id, @to, receive_hour, device_hour, events, errors, crashes
      FROM rollup_issue_hour WHERE issue_id = @from
      ON CONFLICT (issue_id, receive_hour, device_hour) DO UPDATE SET
        events = rollup_issue_hour.events + EXCLUDED.events,
        errors = rollup_issue_hour.errors + EXCLUDED.errors,
        crashes = rollup_issue_hour.crashes + EXCLUDED.crashes
    '''),
    parameters: {'from': from, 'to': to},
  );
  await conn.execute(
    Sql.named('DELETE FROM rollup_issue_hour WHERE issue_id = @from'),
    parameters: {'from': from},
  );
  await conn.execute(
    Sql.named('''
      INSERT INTO issue_actors (issue_id, actor_hash, first_seen_at)
      SELECT @to, actor_hash, first_seen_at
      FROM issue_actors WHERE issue_id = @from
      ON CONFLICT (issue_id, actor_hash) DO NOTHING
    '''),
    parameters: {'from': from, 'to': to},
  );
  await conn.execute(
    Sql.named('DELETE FROM issue_actors WHERE issue_id = @from'),
    parameters: {'from': from},
  );
}
