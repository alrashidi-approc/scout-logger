import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';

import '../db/scout_db.dart';
import '../detectors/traffic_drop_groups.dart';
import '../patterns/aggregate_evaluator.dart';
import '../patterns/journey_evaluator.dart';
import '../patterns/journey_event.dart';
import '../patterns/pattern_catalog.dart';
import '../store/role_store.dart';
import '../util/ids.dart';
import '../util/issue_rules.dart';
import '../util/redaction.dart';
import 'chunk_reader.dart';
import 'contrast_miner.dart';
import 'flow_miner.dart';
import 'incidents.dart';
import 'noise.dart';
import 'scan_key.dart';
import 'session_outcome.dart';
import 'tokens.dart';

const _phases = [
  'rollups',
  'screens',
  'sessions',
  'clusters',
  'mine',
  'noise',
  'flows',
  'incidents',
  'replay',
  'report',
];

Map<String, dynamic> buildReport({
  required Map<String, dynamic> health,
  required List<Map<String, dynamic>> topProblems,
  required List<Map<String, dynamic>> candidates,
  required List<Map<String, dynamic>> noise,
  required List<Map<String, dynamic>> incidents,
  required Map<String, dynamic> signals,
  required List<Map<String, dynamic>> flows,
  required int screensCount,
  required Map<String, dynamic> clusters,
  List<String> stuckMarkers = const [],
}) {
  return {
    'health': health,
    'topProblems': topProblems,
    'candidates': candidates,
    'noise': noise,
    'incidents': incidents,
    'signals': signals,
    'flows': flows,
    'screens': {
      'count': screensCount,
      'criticalScreensLink': '$screensCount screens found; choose which are critical',
    },
    'clusters': clusters,
    'stuckMarkers': stuckMarkers,
  };
}

class OnboardingScanJob {
  OnboardingScanJob(
    this.db, {
    required this.patternsEnabled,
    this.ignoreOffPeak = false,
    this.scanHourStart = 1,
    this.scanHourEnd = 6,
    this.payloadSplit = true,
  });

  final ScoutDb db;
  final bool patternsEnabled;
  final bool ignoreOffPeak;
  final int scanHourStart;
  final int scanHourEnd;
  final bool payloadSplit;

  Future<String> enqueue(String projectId, {bool manual = true}) async {
    if (!patternsEnabled) throw StateError('patterns disabled');
    final schema = await db.ensureSchema();
    if (!schema.patternsReady || !schema.scanReady) throw StateError('scan schema not ready');
    final conn = await db.connect();
    final active = await conn.execute(
      Sql.named('''
        SELECT id FROM onboarding_scans
        WHERE project_id = @pid AND status IN ('queued', 'running', 'paused')
        ORDER BY created_at DESC LIMIT 1
      '''),
      parameters: {'pid': projectId},
    );
    if (active.isNotEmpty) {
      final id = active.first[0] as String;
      if (manual) {
        await conn.execute(
          Sql.named('''
            UPDATE onboarding_scans
            SET stats = COALESCE(stats, '{}'::jsonb) || '{"manual": true}'::jsonb, updated_at = now()
            WHERE id = @id
          '''),
          parameters: {'id': id},
        );
      }
      return id;
    }
    final id = newId();
    final to = DateTime.now().toUtc();
    final from = to.subtract(const Duration(days: 30));
    await conn.execute(
      Sql.named('''
        INSERT INTO onboarding_scans (id, project_id, status, window_from, window_to, stats)
        VALUES (@id, @pid, 'queued', @from, @to, @stats::jsonb)
      '''),
      parameters: {
        'id': id,
        'pid': projectId,
        'from': from,
        'to': to,
        'stats': jsonEncode({'manual': manual}),
      },
    );
    return id;
  }

  Future<void> pause(String scanId) => _setStatus(scanId, 'paused');
  Future<void> cancel(String scanId) => _setStatus(scanId, 'cancelled');
  Future<void> resume(String scanId) => _setStatus(scanId, 'queued');

  Future<Map<String, dynamic>?> latestScan(String projectId) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('''
        SELECT id, status, progress, cursor, error,
               EXISTS (SELECT 1 FROM onboarding_reports r WHERE r.project_id = @pid)
        FROM onboarding_scans
        WHERE project_id = @pid
        ORDER BY created_at DESC
        LIMIT 1
      '''),
      parameters: {'pid': projectId},
    );
    if (rows.isEmpty) return null;
    return {
      'id': rows.first[0],
      'status': rows.first[1],
      'progress': rows.first[2],
      'cursor': _map(rows.first[3]),
      'error': rows.first[4] == null ? null : redactText('${rows.first[4]}'),
      'hasReport': rows.first[5] == true,
    };
  }

  Future<Map<String, dynamic>?> latestReport(String projectId) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('''
        SELECT report FROM onboarding_reports
        WHERE project_id = @pid
        ORDER BY created_at DESC
        LIMIT 1
      '''),
      parameters: {'pid': projectId},
    );
    if (rows.isEmpty) return null;
    return _map(rows.first[0]);
  }

  Future<String?> latestScanId(String projectId) async {
    final scan = await latestScan(projectId);
    return scan?['id']?.toString();
  }

  /// Returns false when the pattern is missing. Throws [ArgumentError] if it is not a candidate.
  Future<bool> promote(String projectId, String patternId) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('SELECT status, definition FROM project_patterns WHERE project_id = @pid AND pattern_id = @id'),
      parameters: {'pid': projectId, 'id': patternId},
    );
    if (rows.isEmpty) return false;
    if (rows.first[0] != 'candidate') throw ArgumentError('not a candidate');
    final def = _map(rows.first[1]);
    def['status'] = 'shadow';
    await conn.execute(
      Sql.named('''
        UPDATE project_patterns
        SET status = 'shadow', definition = @d::jsonb
        WHERE project_id = @pid AND pattern_id = @id
      '''),
      parameters: {'pid': projectId, 'id': patternId, 'd': jsonEncode(def)},
    );
    return true;
  }

  Future<bool> setNoiseStatus(String projectId, String token, String status) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('''
        UPDATE noise_suggestions SET status = @s
        WHERE project_id = @pid AND token = @t
        RETURNING token
      '''),
      parameters: {'pid': projectId, 't': token, 's': status},
    );
    return rows.isNotEmpty;
  }

  Future<bool> confirmIncident(String projectId, String labelId) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('''
        UPDATE incident_labels SET confirmed = TRUE
        WHERE project_id = @pid AND id = @id
        RETURNING id
      '''),
      parameters: {'pid': projectId, 'id': labelId},
    );
    return rows.isNotEmpty;
  }

  Future<void> runDue({DateTime? now}) async {
    if (!patternsEnabled) return;
    final schema = await db.ensureSchema(refresh: true);
    if (!schema.patternsReady || !schema.scanReady) return;
    final at = (now ?? DateTime.now()).toUtc();
    await _autoEnqueue();
    final conn = await db.connect();
    final rows = await conn.execute('''
      SELECT id, project_id, status, window_from, window_to, cursor, stats
      FROM onboarding_scans
      WHERE status IN ('queued', 'running')
      ORDER BY (status = 'running') DESC, created_at
    ''');
    final allowAuto = ignoreOffPeak || _inOffPeak(at);
    final row = rows
        .where((r) => r[2] == 'running' || allowAuto || _map(r[6])['manual'] == true)
        .firstOrNull;
    if (row == null) return;
    await _runScan(
      id: row[0] as String,
      projectId: row[1] as String,
      from: (row[3] as DateTime).toUtc(),
      to: (row[4] as DateTime).toUtc(),
      cursor: _map(row[5]),
      stats: _map(row[6]),
    );
  }

  Future<void> _autoEnqueue() async {
    final conn = await db.connect();
    final projects = await conn.execute('''
      SELECT p.id FROM projects p
      WHERE EXISTS (SELECT 1 FROM events e WHERE e.project_id = p.id)
        AND NOT EXISTS (
          SELECT 1 FROM onboarding_scans s
          WHERE s.project_id = p.id AND s.status IN ('queued', 'running', 'paused', 'done')
        )
    ''');
    for (final r in projects) {
      try {
        await enqueue(r[0] as String, manual: false);
      } catch (_) {}
    }
  }

  bool _inOffPeak(DateTime utc) {
    final kuwait = utc.add(const Duration(hours: 3));
    return kuwait.hour >= scanHourStart && kuwait.hour < scanHourEnd;
  }

  Future<void> _setStatus(String scanId, String status) async {
    final conn = await db.connect();
    await conn.execute(
      Sql.named('UPDATE onboarding_scans SET status = @s, updated_at = now() WHERE id = @id'),
      parameters: {'s': status, 'id': scanId},
    );
  }

  Future<void> _runScan({
    required String id,
    required String projectId,
    required DateTime from,
    required DateTime to,
    required Map<String, dynamic> cursor,
    Map<String, dynamic> stats = const {},
  }) async {
    final conn = await db.connect();
    await conn.execute(
      Sql.named("UPDATE onboarding_scans SET status = 'running', updated_at = now() WHERE id = @id"),
      parameters: {'id': id},
    );
    try {
      var phase = cursor['phase']?.toString() ?? 'rollups';
      final rawFrom = to.subtract(const Duration(days: 14));
      final ctx = await _context(projectId);
      final acc = stats['acc'] is Map ? Map<String, dynamic>.from(stats['acc'] as Map) : <String, dynamic>{};
      final samples = <SessionSample>[
        for (final raw in (acc['samples'] is List ? acc['samples'] as List : const []))
          if (raw is Map)
            SessionSample(
              tokens: [for (final t in (raw['tokens'] is List ? raw['tokens'] as List : const [])) t.toString()],
              outcome: SessionOutcome.values.firstWhere(
                (o) => o.name == '${raw['outcome']}',
                orElse: () => SessionOutcome.neutral,
              ),
              day: '${raw['day'] ?? ''}',
            ),
      ];
      final goodPaths = <List<String>>[
        for (final raw in (acc['goodPaths'] is List ? acc['goodPaths'] as List : const []))
          if (raw is List) [for (final s in raw) s.toString()],
      ];
      final noiseRows = <NoiseObs>[
        for (final raw in (acc['noiseRows'] is List ? acc['noiseRows'] as List : const []))
          if (raw is Map)
            NoiseObs(
              token: '${raw['token'] ?? ''}',
              day: '${raw['day'] ?? ''}',
              bad: raw['bad'] == true,
              continued: raw['continued'] == true,
            ),
      ];
      var screensCount = (acc['screensCount'] as num?)?.toInt() ?? 0;
      var sessionsN = (acc['sessionsN'] as num?)?.toInt() ?? 0;
      var badN = (acc['badN'] as num?)?.toInt() ?? 0;
      var crashN = (acc['crashN'] as num?)?.toInt() ?? 0;
      final routeFails = <String, int>{
        if (acc['routeFails'] is Map)
          for (final e in (acc['routeFails'] as Map).entries) e.key.toString(): (e.value as num?)?.toInt() ?? 0,
      };
      final tokenDays = <String, Set<String>>{
        if (acc['tokenDays'] is Map)
          for (final e in (acc['tokenDays'] as Map).entries)
            e.key.toString(): {for (final d in (e.value is List ? e.value as List : const [])) d.toString()},
      };
      final journeyHits = <String, List<DateTime>>{
        if (acc['journeyHits'] is Map)
          for (final e in (acc['journeyHits'] as Map).entries)
            e.key.toString(): [
              for (final t in (e.value is List ? e.value as List : const []))
                if (DateTime.tryParse('$t') != null) DateTime.parse('$t').toUtc(),
            ],
      };
      final goodPerDay = <String, int>{
        if (acc['goodPerDay'] is Map)
          for (final e in (acc['goodPerDay'] as Map).entries) e.key.toString(): (e.value as num?)?.toInt() ?? 0,
      };
      final starters = loadStarterPatterns();

      Future<bool> stopped() async {
        final st = await conn.execute(
          Sql.named('SELECT status FROM onboarding_scans WHERE id = @id'),
          parameters: {'id': id},
        );
        final s = st.first[0] as String;
        return s == 'paused' || s == 'cancelled';
      }

      Future<void> checkpoint(String next, {DateTime? hour, double? progress}) async {
        await conn.execute(
          Sql.named('''
            UPDATE onboarding_scans
            SET cursor = @c::jsonb, progress = @p, updated_at = now()
            WHERE id = @id
          '''),
          parameters: {
            'id': id,
            'c': jsonEncode({'phase': next, if (hour != null) 'hour': hour.toIso8601String()}),
            'p': progress ?? (_phases.indexOf(next) / _phases.length),
          },
        );
      }

      if (phase == 'rollups') {
        await _writeBaselines(projectId, from, to);
        phase = 'screens';
        await checkpoint(phase);
      }
      if (await stopped()) return;

      if (phase == 'screens') {
        screensCount = await _backfillScreens(projectId, rawFrom, to);
        phase = 'sessions';
        await checkpoint(phase);
      }
      if (await stopped()) return;

      if (phase == 'sessions') {
        var hour = DateTime.tryParse('${cursor['hour'] ?? ''}')?.toUtc() ??
            DateTime.utc(rawFrom.year, rawFrom.month, rawFrom.day, rawFrom.hour);
        var hoursThisTick = 0;
        const hoursPerTick = 6;
        Future<void> persistAcc() async {
          await conn.execute(
            Sql.named('''
              UPDATE onboarding_scans
              SET stats = COALESCE(stats, '{}'::jsonb) || @acc::jsonb, updated_at = now()
              WHERE id = @id
            '''),
            parameters: {
              'id': id,
              'acc': jsonEncode({
                'acc': {
                  'screensCount': screensCount,
                  'sessionsN': sessionsN,
                  'badN': badN,
                  'crashN': crashN,
                  'routeFails': routeFails,
                  'tokenDays': {for (final e in tokenDays.entries) e.key: e.value.toList()},
                  'journeyHits': {
                    for (final e in journeyHits.entries) e.key: [for (final t in e.value) t.toIso8601String()],
                  },
                  'goodPerDay': goodPerDay,
                  'samples': [
                    for (final s in samples) {'tokens': s.tokens, 'outcome': s.outcome.name, 'day': s.day},
                  ],
                  'goodPaths': goodPaths,
                  'noiseRows': [
                    for (final n in noiseRows) {'token': n.token, 'day': n.day, 'bad': n.bad, 'continued': n.continued},
                  ],
                },
              }),
            },
          );
        }
        while (hour.isBefore(to)) {
          if (await stopped()) return;
          final end = hour.add(const Duration(hours: 1));
          final chunk = await readEventChunk(
            db: db,
            projectId: projectId,
            from: hour,
            to: end.isBefore(to) ? end : to,
            payloadSplit: payloadSplit,
          );
          if (!chunk.skipped) {
            final bySession = <String, List<Map<String, dynamic>>>{};
            for (final e in chunk.events) {
              final sid = e['sessionId']?.toString();
              if (sid == null || sid.isEmpty) continue;
              bySession.putIfAbsent(sid, () => []).add(e);
            }
            for (final entry in bySession.entries) {
              final journey = buildJourney(events: entry.value, ctx: ctx);
              for (final hit in evaluateJourneys(patterns: starters, events: journey, ctx: ctx)) {
                journeyHits.putIfAbsent(hit.patternId, () => []).add(hit.at);
              }
              final outcome = classifySession(events: journey, ctx: ctx, terminalScreens: const ['/home', '/']);
              sessionsN++;
              if (journey.any((e) => e.type == 'crash')) crashN++;
              if (outcome == SessionOutcome.neutral) continue;
              final day = (journey.isEmpty ? hour : journey.first.at).toIso8601String().substring(0, 10);
              if (outcome == SessionOutcome.good) {
                final n = goodPerDay[day] ?? 0;
                if (n >= 3000) continue;
                goodPerDay[day] = n + 1;
                goodPaths.add([
                  for (final e in journey)
                    if (e.screen != null) e.screen!,
                ]);
              } else {
                badN++;
              }
              final tokens = sessionTokens(events: journey, ctx: ctx, clusterByIssue: const {});
              samples.add(SessionSample(
                tokens: tokens,
                outcome: outcome,
                day: day,
                weight: 1,
              ));
              for (final t in tokens) {
                tokenDays.putIfAbsent(t, () => {}).add(day);
                noiseRows.add(NoiseObs(
                  token: t,
                  day: day,
                  bad: outcome == SessionOutcome.bad,
                  continued: outcome != SessionOutcome.bad,
                ));
              }
              for (final e in journey) {
                if (e.type == 'network' && e.isError && ctx.isProblemSignal(e) && e.route != null) {
                  routeFails[e.route!] = (routeFails[e.route!] ?? 0) + 1;
                }
              }
            }
          }
          hour = end;
          hoursThisTick++;
          await persistAcc();
          await checkpoint('sessions', hour: hour, progress: 0.3);
          await Future<void>.delayed(const Duration(milliseconds: 200));
          if (hoursThisTick >= hoursPerTick && hour.isBefore(to)) return;
        }
        phase = 'clusters';
        await checkpoint(phase);
      }
      if (await stopped()) return;

      final clusters = await _writeClusters(projectId, from, to);
      phase = 'mine';
      await checkpoint(phase);
      if (await stopped()) return;

      final mined = mineCandidates(samples);
      await _writeCandidates(projectId, mined);
      phase = 'noise';
      await checkpoint(phase);
      if (await stopped()) return;

      final windowDays = to.difference(rawFrom).inDays.clamp(1, 30);
      final noise = suggestNoise(noiseRows, ctx: ctx, windowDays: windowDays);
      await _writeNoise(projectId, noise);
      phase = 'flows';
      await checkpoint(phase);
      if (await stopped()) return;

      final flows = mineFlows(goodPaths);
      await _writeFlows(projectId, flows);
      phase = 'incidents';
      await checkpoint(phase);
      if (await stopped()) return;

      final incidents = await _writeIncidents(projectId, from, to);
      phase = 'replay';
      await checkpoint(phase);
      if (await stopped()) return;

      final caught = await _replay(projectId, ctx, incidents, journeyHits, starters);

      screensCount = screensCount == 0 ? await _screenCount(projectId) : screensCount;
      final topRoutes = routeFails.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
      final timeoutSeen = samples.any((s) => s.tokens.any((t) => t.contains('timeout') || t.contains('empCardImageM')));
      final report = buildReport(
        health: {
          'sessions': sessionsN,
          'badRate': sessionsN == 0 ? 0 : badN / sessionsN,
          'crashFree': sessionsN == 0 ? 1 : 1 - crashN / sessionsN,
          'topFailingRoutes': [
            for (final e in topRoutes.take(5)) {'route': e.key, 'failures': e.value},
          ],
        },
        topProblems: [
          if (timeoutSeen)
            {
              'title': 'Timeouts on /empCardImageM',
              'severity': 'medium',
              'signal': 'timeout',
              'where': '/empCardImageM',
              'cause': 'No response from server',
              'action': 'Check empCardImageM timeouts',
            },
          for (final c in mined.take(5))
            {
              'title': redactText(c.key),
              'severity': 'medium',
              'signal': 'lift ${c.lift.toStringAsFixed(1)}',
              'where': c.key,
              'cause': 'Associated with bad sessions',
              'action': 'Try in shadow',
            },
        ],
        candidates: [
          for (final c in mined)
            {
              'id': _candidateId(c.key),
              'title': redactText(c.key),
              'support': c.support,
              'confidence': c.confidence,
              'lift': c.lift,
              'q': c.q,
              'excess': c.excess,
            },
        ],
        noise: [
          for (final n in noise)
            {
              'token': n.token,
              'daysShare': n.daysShare,
              'cv': n.cv,
              'lift': n.lift,
              'noResponse': n.noResponse,
            },
        ],
        incidents: [
          for (final i in incidents)
            {
              'id': i.id,
              'metric': i.metric,
              'startedAt': i.startedAt.toIso8601String(),
              'endedAt': i.endedAt.toIso8601String(),
              'caughtBy': caught['${i.metric}|${i.startedAt.toIso8601String()}'] ?? const <String>[],
            },
        ],
        signals: await _signals(projectId),
        flows: [
          for (final f in flows)
            {
              'flowId': f.flowId,
              'path': f.path,
              'support': f.support,
              'completionScreens': f.completionScreens,
            },
        ],
        screensCount: screensCount,
        clusters: {
          'openIssues': clusters.fold<int>(0, (n, c) => n + c.issueIds.length),
          'clusterCount': clusters.length,
          'top': [
            for (final c in clusters.take(5))
              {'scanKey': redactText(c.scanKey), 'sessions': c.sessions, 'events': c.events},
          ],
          'mergeSuggestions': [
            for (final c in clusters)
              if (c.issueIds.length >= 2) {'scanKey': redactText(c.scanKey), 'issues': c.issueIds.length},
          ],
        },
        stuckMarkers: [
          for (final c in clusters)
            if (_stuckTitle(c.scanKey)) redactText(c.scanKey.split('|').first),
        ],
      );

      await conn.execute(
        Sql.named('''
          INSERT INTO onboarding_reports (scan_id, project_id, report)
          VALUES (@id, @pid, @r::jsonb)
          ON CONFLICT (scan_id) DO UPDATE SET report = EXCLUDED.report
        '''),
        parameters: {'id': id, 'pid': projectId, 'r': jsonEncode(report)},
      );
      await conn.execute(
        Sql.named("UPDATE onboarding_scans SET status = 'done', progress = 1, updated_at = now() WHERE id = @id"),
        parameters: {'id': id},
      );
    } catch (e, st) {
      stderr.writeln('onboarding scan $id: $e\n$st');
      await conn.execute(
        Sql.named("UPDATE onboarding_scans SET status = 'failed', error = @e, updated_at = now() WHERE id = @id"),
        parameters: {'id': id, 'e': redactText('$e')},
      );
    }
  }

  Future<JourneyContext> _context(String projectId) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('SELECT settings FROM projects WHERE id = @id'),
      parameters: {'id': projectId},
    );
    final settings = rows.firstOrNull?[0] is Map ? Map<String, dynamic>.from(rows.first[0] as Map) : <String, dynamic>{};
    final sdk = ProjectSdkConfig.fromJson(settings['sdk'] is Map ? Map<String, dynamic>.from(settings['sdk'] as Map) : null);
    final patterns = settings['patterns'] is Map ? Map<String, dynamic>.from(settings['patterns'] as Map) : <String, dynamic>{};
    final ignored = await conn.execute(
      Sql.named("SELECT id FROM issues WHERE project_id = @pid AND status = 'ignored'"),
      parameters: {'pid': projectId},
    );
    final roles = await loadConfirmedRoles(conn, projectId);
    final ignores = journeyIgnoresFromSettings(settings);
    return JourneyContext(
      expected: sdk.expectedNetworkRules,
      faultOverrides: sdk.networkFaultOverrides,
      issueRules: IssueRules.fromSettings(settings),
      ignoredIssueIds: {for (final r in ignored) r[0] as String},
      criticalScreens: [
        for (final s in (patterns['criticalScreens'] is List ? patterns['criticalScreens'] as List : const []))
          normalizeScreenKey(s.toString()),
      ],
      slowThresholdMs: 3000,
      roleScreens: roles.screens,
      roleEndpoints: roles.endpoints,
      ignoredEndpoints: ignores.endpoints,
      ignoredStatusCodes: ignores.statusCodes,
    );
  }

  Future<void> _writeBaselines(String projectId, DateTime from, DateTime to) async {
    final conn = await db.connect();
    final hours = await conn.execute(
      Sql.named('''
        SELECT receive_hour, SUM(events)::int, SUM(errors)::int
        FROM rollup_project_hour
        WHERE project_id = @pid AND receive_hour >= @from AND receive_hour < @to
        GROUP BY receive_hour
      '''),
      parameters: {'pid': projectId, 'from': from, 'to': to},
    );
    final bySlot = <int, List<double>>{};
    for (final r in hours) {
      final at = (r[0] as DateTime).toUtc();
      final events = (r[1] as int?) ?? 0;
      final errors = (r[2] as int?) ?? 0;
      final slot = at.weekday * 24 + at.hour;
      bySlot.putIfAbsent(slot, () => []).add(events == 0 ? 0 : errors / events);
    }
    for (final e in bySlot.entries) {
      final values = [...e.value]..sort();
      final mid = values[values.length ~/ 2];
      await conn.execute(
        Sql.named('''
          INSERT INTO pattern_baselines (project_id, metric, group_key, how_slot, median, mad, n)
          VALUES (@pid, 'project_error_rate', '*', @slot, @med, 0, @n)
          ON CONFLICT (project_id, metric, group_key, how_slot)
          DO UPDATE SET median = EXCLUDED.median, n = EXCLUDED.n, computed_at = now()
        '''),
        parameters: {'pid': projectId, 'slot': e.key, 'med': mid, 'n': values.length},
      );
    }
  }

  Future<int> _backfillScreens(String projectId, DateTime from, DateTime to) async {
    var hour = DateTime.utc(from.year, from.month, from.day, from.hour);
    final conn = await db.connect();
    while (hour.isBefore(to)) {
      final end = hour.add(const Duration(hours: 1));
      final chunk = await readEventChunk(
        db: db,
        projectId: projectId,
        from: hour,
        to: end.isBefore(to) ? end : to,
        payloadSplit: payloadSplit,
        screensOnly: true,
      );
      final screens = <String, String>{};
      for (final e in chunk.events) {
        final p = e['payload'] is Map ? Map<String, dynamic>.from(e['payload'] as Map) : <String, dynamic>{};
        final screen = p['screen'];
        if (screen is Map) {
          final raw = screen['currentRoute']?.toString();
          if (raw != null && raw.trim().isNotEmpty) screens[normalizeScreenKey(raw)] = raw.trim();
        }
        final trail = p['screenTrail'];
        if (trail is List) {
          for (final step in trail) {
            if (step is Map) {
              final raw = step['route']?.toString();
              if (raw != null && raw.trim().isNotEmpty) screens[normalizeScreenKey(raw)] = raw.trim();
            }
          }
        }
      }
      for (final e in screens.entries) {
        if (isUnnamedScreenRoute(e.value) || isUnnamedScreenRoute(e.key)) continue;
        final display = e.value.length > 120 ? e.value.substring(0, 120) : e.value;
        await conn.execute(
          Sql.named('''
            INSERT INTO project_screens (project_id, canonical_key, display_name, sources, events, sessions)
            VALUES (@pid, @key, @name, ARRAY['scan'], 1, 1)
            ON CONFLICT (project_id, canonical_key) DO UPDATE SET
              last_seen = now(),
              sources = ARRAY(SELECT DISTINCT unnest(project_screens.sources || ARRAY['scan']))
          '''),
          parameters: {'pid': projectId, 'key': e.key, 'name': redactText(display)},
        );
      }
      hour = end;
    }
    return _screenCount(projectId);
  }

  Future<int> _screenCount(String projectId) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('SELECT count(*)::int FROM project_screens WHERE project_id = @pid'),
      parameters: {'pid': projectId},
    );
    return rows.first[0] as int;
  }

  Future<List<ErrorCluster>> _writeClusters(String projectId, DateTime from, DateTime to) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('''
        SELECT id, title, type, event_count, first_seen_at, last_seen_at
        FROM issues
        WHERE project_id = @pid AND last_seen_at >= @from AND last_seen_at < @to
          AND status <> 'ignored'
      '''),
      parameters: {'pid': projectId, 'from': from, 'to': to},
    );
    final clusters = clusterIssues([
      for (final r in rows)
        IssueScanRow(
          id: r[0] as String,
          title: r[1] as String,
          type: r[2] as String,
          eventCount: r[3] as int,
          firstSeen: (r[4] as DateTime).toUtc(),
          lastSeen: (r[5] as DateTime).toUtc(),
        ),
    ]);
    for (final c in clusters) {
      await conn.execute(
        Sql.named('''
          INSERT INTO error_clusters (project_id, scan_key, issue_ids, sessions, events, first_seen, last_seen)
          VALUES (@pid, @k, @ids, @s, @e, @f, @l)
          ON CONFLICT (project_id, scan_key) DO UPDATE SET
            issue_ids = EXCLUDED.issue_ids, sessions = EXCLUDED.sessions, events = EXCLUDED.events,
            first_seen = EXCLUDED.first_seen, last_seen = EXCLUDED.last_seen
        '''),
        parameters: {
          'pid': projectId,
          'k': c.scanKey,
          'ids': c.issueIds,
          's': c.sessions,
          'e': c.events,
          'f': c.firstSeen,
          'l': c.lastSeen,
        },
      );
    }
    return clusters;
  }

  Future<void> _writeCandidates(String projectId, List<MinedCandidate> mined) async {
    final conn = await db.connect();
    for (final c in mined) {
      final id = _candidateId(c.key);
      final def = {
        'id': id,
        'version': 1,
        'family': 'journey',
        'kind': 'journey.sequence',
        'status': 'candidate',
        'origin': 'mined',
        'title': c.key,
        'match': {
          'steps': [
            {'id': 'hit', 'where': _whereForToken(c.key)},
          ],
        },
      };
      await conn.execute(
        Sql.named('''
          INSERT INTO project_patterns (project_id, pattern_id, version, status, origin, definition, stats)
          VALUES (@pid, @id, 1, 'candidate', 'mined', @d::jsonb, @s::jsonb)
          ON CONFLICT (project_id, pattern_id) DO UPDATE SET definition = EXCLUDED.definition, stats = EXCLUDED.stats
        '''),
        parameters: {
          'pid': projectId,
          'id': id,
          'd': jsonEncode(def),
          's': jsonEncode({
            'support': c.support,
            'confidence': c.confidence,
            'lift': c.lift,
            'q': c.q,
            'excess': c.excess,
          }),
        },
      );
    }
  }

  Map<String, dynamic> _whereForToken(String key) {
    final fail = RegExp(r'^fail:(\S+) (\S+):').firstMatch(key);
    if (fail != null) {
      return {'type': 'network', 'isError': true, 'network.method': fail.group(1), 'network.route': fail.group(2)};
    }
    return {'type': 'error'};
  }

  Future<void> _writeNoise(String projectId, List<NoiseSuggestion> noise) async {
    final conn = await db.connect();
    for (final n in noise) {
      await conn.execute(
        Sql.named('''
          INSERT INTO noise_suggestions (project_id, token, stats, status)
          VALUES (@pid, @t, @s::jsonb, 'suggested')
          ON CONFLICT (project_id, token) DO UPDATE SET stats = EXCLUDED.stats
        '''),
        parameters: {
          'pid': projectId,
          't': n.token,
          's': jsonEncode({
            'daysShare': n.daysShare,
            'cv': n.cv,
            'lift': n.lift,
            'noResponse': n.noResponse,
          }),
        },
      );
    }
  }

  Future<void> _writeFlows(String projectId, List<LearnedFlow> flows) async {
    final conn = await db.connect();
    await conn.execute(Sql.named('DELETE FROM project_flows WHERE project_id = @pid'), parameters: {'pid': projectId});
    for (final f in flows) {
      await conn.execute(
        Sql.named('''
          INSERT INTO project_flows (project_id, flow_id, path, support, sessions, completion_screens)
          VALUES (@pid, @id, @path, @sup, @n, @done)
        '''),
        parameters: {
          'pid': projectId,
          'id': f.flowId,
          'path': f.path,
          'sup': f.support,
          'n': f.sessions,
          'done': f.completionScreens,
        },
      );
    }
  }

  Future<List<({String id, String metric, DateTime startedAt, DateTime endedAt})>> _writeIncidents(
    String projectId,
    DateTime from,
    DateTime to,
  ) async {
    final conn = await db.connect();
    final rows = await conn.execute(
      Sql.named('''
        SELECT receive_hour, SUM(events)::int, SUM(errors)::int, SUM(crashes)::int
        FROM rollup_project_hour
        WHERE project_id = @pid AND receive_hour >= @from AND receive_hour < @to
        GROUP BY receive_hour
        ORDER BY receive_hour
      '''),
      parameters: {'pid': projectId, 'from': from, 'to': to},
    );
    final errorRate = <({DateTime at, double value})>[];
    final crashRate = <({DateTime at, double value})>[];
    final volume = <({DateTime at, double value})>[];
    for (final r in rows) {
      final at = (r[0] as DateTime).toUtc();
      final events = ((r[1] as int?) ?? 0).toDouble();
      errorRate.add((at: at, value: events == 0 ? 0 : ((r[2] as int?) ?? 0) / events));
      crashRate.add((at: at, value: events == 0 ? 0 : ((r[3] as int?) ?? 0) / events));
      volume.add((at: at, value: events));
    }
    final found = [
      ...findIncidents(errorRate, metric: 'error_rate'),
      ...findIncidents(crashRate, metric: 'crash_rate'),
      ...findIncidents(volume, metric: 'volume'),
    ];
    final out = <({String id, String metric, DateTime startedAt, DateTime endedAt})>[];
    for (final i in found) {
      final id = newId();
      await conn.execute(
        Sql.named('''
          INSERT INTO incident_labels (id, project_id, kind, started_at, ended_at, note, source, confirmed, metric)
          VALUES (@id, @pid, @k, @s, @e, @n, 'scan', false, @m)
          ON CONFLICT (project_id, kind, started_at) DO NOTHING
        '''),
        parameters: {
          'id': id,
          'pid': projectId,
          'k': i.metric,
          's': i.startedAt,
          'e': i.endedAt,
          'n': 'scan',
          'm': i.metric,
        },
      );
      final row = await conn.execute(
        Sql.named('''
          SELECT id FROM incident_labels
          WHERE project_id = @pid AND kind = @k AND started_at = @s
        '''),
        parameters: {'pid': projectId, 'k': i.metric, 's': i.startedAt},
      );
      out.add((
        id: row.isEmpty ? id : row.first[0] as String,
        metric: i.metric,
        startedAt: i.startedAt,
        endedAt: i.endedAt,
      ));
    }
    return out;
  }

  Future<Map<String, List<String>>> _replay(
    String projectId,
    JourneyContext ctx,
    List<({String id, String metric, DateTime startedAt, DateTime endedAt})> incidents,
    Map<String, List<DateTime>> journeyHits,
    List<PatternDef> starters,
  ) async {
    final caught = <String, List<String>>{};
    void mark(String key, String patternId) {
      final list = caught.putIfAbsent(key, () => []);
      if (!list.contains(patternId)) list.add(patternId);
    }

    for (final i in incidents) {
      final key = '${i.metric}|${i.startedAt.toIso8601String()}';
      for (final e in journeyHits.entries) {
        if (e.value.any((t) => !t.isBefore(i.startedAt) && !t.isAfter(i.endedAt.add(const Duration(hours: 1))))) {
          mark(key, e.key);
        }
      }
    }

    final conn = await db.connect();
    for (final pattern in starters) {
      if (pattern.family == 'journey' || pattern.kind == 'journey.sequence' || pattern.kind == 'plugin') continue;
      if (pattern.source['table'] != 'project_hour') continue;
      for (final i in incidents) {
        var hour = DateTime.utc(i.startedAt.year, i.startedAt.month, i.startedAt.day, i.startedAt.hour);
        final end = i.endedAt.add(const Duration(hours: 1));
        while (hour.isBefore(end)) {
          late final List<AggregateGroup> groups;
          if (pattern.kind == 'aggregate.count') {
            final eventsByHour = await loadProjectHourEvents(
              conn,
              projectId,
              from: hour.subtract(trafficDropLookback),
              until: hour.add(const Duration(hours: 1)),
            );
            groups = trafficDropCountGroups(
              now: hour.add(const Duration(hours: 1)),
              eventsByHour: eventsByHour,
              minBaseline: 200,
            );
          } else {
            final rows = await conn.execute(
              Sql.named('''
                SELECT COALESCE(SUM(events),0)::int, COALESCE(SUM(errors),0)::int
                FROM rollup_project_hour
                WHERE project_id = @pid AND receive_hour = @hr
              '''),
              parameters: {'pid': projectId, 'hr': hour},
            );
            final events = rows.first[0] as int;
            final errors = rows.first[1] as int;
            final base = await conn.execute(
              Sql.named('''
                SELECT COALESCE(SUM(events),0)::int, COALESCE(SUM(errors),0)::int
                FROM rollup_project_hour
                WHERE project_id = @pid AND receive_hour >= @from AND receive_hour < @hr
              '''),
              parameters: {'pid': projectId, 'from': hour.subtract(const Duration(days: 14)), 'hr': hour},
            );
            final numerator = pattern.source['numerator'] == 'errors' ? errors : events;
            final baselineNum = pattern.source['numerator'] == 'errors' ? base.first[1] as int : base.first[0] as int;
            groups = [
              AggregateGroup(
                scope: const {},
                numerator: numerator,
                denominator: events,
                baselineNumerator: baselineNum,
                baselineDenominator: base.first[0] as int,
              ),
            ];
          }
          final found = evaluateAggregate(
            pattern,
            AggregateInput(
              now: hour.add(const Duration(minutes: 10)),
              coldStart: false,
              groups: groups,
              countMinBaseline: pattern.kind == 'aggregate.count' ? 200 : 50,
            ),
            ctx,
          );
          if (found.isNotEmpty) {
            mark('${i.metric}|${i.startedAt.toIso8601String()}', pattern.id);
            break;
          }
          hour = hour.add(const Duration(hours: 1));
        }
      }
    }
    return caught;
  }

  Future<Map<String, dynamic>> _signals(String projectId) async {
    final conn = await db.connect();
    try {
      final rows = await conn.execute(
        Sql.named('SELECT caps FROM project_capabilities WHERE project_id = @pid'),
        parameters: {'pid': projectId},
      );
      if (rows.isEmpty || rows.first[0] is! Map) return {};
      return Map<String, dynamic>.from(rows.first[0] as Map);
    } catch (_) {
      return {};
    }
  }

  String _candidateId(String key) => 'mined_${sha1.convert(utf8.encode(key)).toString().substring(0, 12)}';

  bool _stuckTitle(String key) {
    final t = key.toLowerCase();
    return t.contains('stuck') || t.contains('loading') || t.contains('timeout');
  }

  Map<String, dynamic> _map(Object? raw) {
    if (raw is String) {
      try {
        raw = jsonDecode(raw);
      } on FormatException {
        return {};
      }
    }
    return raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
  }
}
