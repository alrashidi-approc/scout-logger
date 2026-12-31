@Tags(['db'])
library;

import 'dart:convert';

import 'package:postgres/postgres.dart';
import 'package:scout_server/app.dart';
import 'package:scout_server/config/server_config.dart';
import 'package:scout_server/store/problem_store.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();

  final store = ScoutStore(db);
  final problems = ProblemStore(db);
  final config = ServerConfig(
    host: '127.0.0.1',
    port: 8080,
    dbConfig: db.config,
    dashboardApiKey: 'k' * 32,
    publicUrl: 'http://localhost:8080',
    geoEnabled: false,
    dashboardWebDir: '',
    dashboardWebPath: 'scout/dashboard',
    jwtSecret: 'a' * 64,
    jwtSessionTtlDays: 1,
    jwtRememberTtlDays: 30,
    smtpHost: '',
    smtpPort: 587,
    smtpUser: '',
    smtpPassword: '',
    smtpFrom: '',
    smtpAllowInsecure: false,
    encryptionKey: 'b' * 64,
    platformOwnerEmail: 'owner@test.com',
    slackSigningSecret: '',
  );

  Future<Response> api(String method, String path, {Object? body}) async {
    return await createApp(config: config, store: store)(Request(
      method,
      Uri.parse('http://localhost$path'),
      headers: {
        'X-API-Key': config.dashboardApiKey,
        if (body != null) 'Content-Type': 'application/json',
      },
      body: body == null ? null : jsonEncode(body),
    ));
  }

  test('migration creates detected_problems', () async {
    final rows = await (await db.connect()).execute(
      "SELECT 1 FROM information_schema.tables WHERE table_name = 'detected_problems'",
    );
    expect(rows, isNotEmpty);
  });

  test('GET lists shadow problems and PATCH stores a label without sending',
      () async {
    final project = await store.createProject(
        name: 's4-problems', publicUrl: config.publicUrl);
    final pid = project['id'] as String;
    final id = await problems.upsert(
      projectId: pid,
      detector: 'error_rate',
      fingerprint: 'err-1h',
      title: 'Error rate spike',
      severity: 'high',
      payload: {'window': '1h'},
    );

    final listed = await api('GET', '/api/projects/$pid/problems');
    expect(listed.statusCode, 200);
    final body =
        jsonDecode(await listed.readAsString()) as Map<String, dynamic>;
    expect(body['ok'], isTrue);
    final items = (body['problems'] as List).cast<Map>();
    expect(items, hasLength(1));
    expect(items.first['id'], id);
    expect(items.first['shadow'], isTrue);
    expect(items.first['label'], isNull);
    expect(items.first['title'], 'Error rate spike');

    final patched = await api('PATCH', '/api/projects/$pid/problems/$id',
        body: {'label': 'false_alarm'});
    expect(patched.statusCode, 200);
    final patchedBody =
        jsonDecode(await patched.readAsString()) as Map<String, dynamic>;
    expect(patchedBody['problem']['label'], 'false_alarm');

    final after = await api('GET', '/api/projects/$pid/problems');
    final afterItems =
        ((jsonDecode(await after.readAsString()) as Map)['problems'] as List)
            .cast<Map>();
    expect(afterItems.single['label'], 'false_alarm');

    final deliveries = await (await db.connect()).execute(
      Sql.named(
          'SELECT count(*)::int FROM notification_deliveries WHERE project_id = @pid'),
      parameters: {'pid': pid},
    );
    expect(deliveries.first[0], 0);
  });

  test('PATCH rejects unknown labels', () async {
    final project = await store.createProject(
        name: 's4-bad-label', publicUrl: config.publicUrl);
    final pid = project['id'] as String;
    final id = await problems.upsert(
      projectId: pid,
      detector: 'traffic_drop',
      fingerprint: 'drop',
      title: 'Traffic drop',
    );
    final res = await api('PATCH', '/api/projects/$pid/problems/$id',
        body: {'label': 'maybe'});
    expect(res.statusCode, 400);
  });

  test('PATCH stores feedback reason and writes problem_feedback', () async {
    final project = await store.createProject(
        name: 's4-feedback', publicUrl: config.publicUrl);
    final pid = project['id'] as String;
    final id = await problems.upsert(
      projectId: pid,
      detector: 'retry_loop',
      fingerprint: 'POST|/pay',
      title: 'Retry loop',
    );
    final patched =
        await api('PATCH', '/api/projects/$pid/problems/$id', body: {
      'label': 'real',
      'reason': 'Users retry checkout after timeouts',
    });
    expect(patched.statusCode, 200);
    final rows = await (await db.connect()).execute(
      Sql.named(
          'SELECT label, reason FROM problem_feedback WHERE problem_id = @id'),
      parameters: {'id': id},
    );
    expect(rows, hasLength(1));
    expect(rows.first[0], 'real');
    expect(rows.first[1], 'Users retry checkout after timeouts');
  });

  test('changing a label counts once with the latest label', () async {
    final project = await store.createProject(
        name: 's4-relabel', publicUrl: config.publicUrl);
    final pid = project['id'] as String;
    final id = await problems.upsert(
      projectId: pid,
      detector: 'retry_loop',
      fingerprint: 'POST|/pay',
      title: 'Retry loop',
    );
    await problems.label(pid, id, 'real');
    await problems.label(pid, id, 'false_alarm');
    final rows = await (await db.connect()).execute(
      Sql.named('''
        SELECT label FROM (
          SELECT DISTINCT ON (problem_id) label
          FROM problem_feedback
          WHERE problem_id = @id
          ORDER BY problem_id, created_at DESC
        ) latest
      '''),
      parameters: {'id': id},
    );
    expect(rows, hasLength(1));
    expect(rows.first[0], 'false_alarm');

    await problems.label(pid, id, 'not_actionable');
    await (await db.connect()).execute(
      Sql.named(
          'UPDATE detected_problems SET pattern_id = @pat, pattern_ver = 2, last_detected_at = now() WHERE id = @id'),
      parameters: {'id': id, 'pat': 'retry_loop'},
    );
    await (await db.connect()).execute(
      Sql.named(
          'UPDATE problem_feedback SET pattern_ver = 2 WHERE problem_id = @id'),
      parameters: {'id': id},
    );
    final patterns = jsonDecode(
        await (await api('GET', '/api/projects/$pid/patterns'))
            .readAsString()) as Map;
    final retry = [
      for (final p in (patterns['patterns'] as List))
        if (p is Map && p['id'] == 'retry_loop') p,
    ];
    expect(retry, isNotEmpty);
    expect(retry.single['labeled'], 1);
    expect(retry.single['notActionable'], 1);
    expect(retry.single['useful'], 0);
  });

  test(
      'resolved findings are hidden by default and listed with includeResolved',
      () async {
    final project = await store.createProject(
        name: 's4-resolved', publicUrl: config.publicUrl);
    final pid = project['id'] as String;
    final openId = await problems.upsert(
      projectId: pid,
      detector: 'retry_loop',
      fingerprint: 'open',
      title: 'Open retry',
    );
    final resolvedId = await problems.upsert(
      projectId: pid,
      detector: 'retry_loop',
      fingerprint: 'resolved',
      title: 'Resolved retry',
      status: 'resolved',
    );
    final listed = jsonDecode(
        await (await api('GET', '/api/projects/$pid/problems'))
            .readAsString()) as Map;
    final ids = [for (final p in listed['problems'] as List) (p as Map)['id']];
    expect(ids, contains(openId));
    expect(ids, isNot(contains(resolvedId)));
    final all = jsonDecode(await (await api('GET',
            '/api/projects/$pid/problems?includeResolved=1&includeStale=1'))
        .readAsString()) as Map;
    final allIds = [for (final p in all['problems'] as List) (p as Map)['id']];
    expect(allIds, containsAll([openId, resolvedId]));
  });

  test('GET problems returns first/last seen, version, and stale', () async {
    final project =
        await store.createProject(name: 's4-seen', publicUrl: config.publicUrl);
    final pid = project['id'] as String;
    await problems.upsert(
      projectId: pid,
      detector: 'screen_bounce',
      fingerprint: 'bounce',
      title: 'Bounce',
    );
    final listed = jsonDecode(
        await (await api('GET', '/api/projects/$pid/problems'))
            .readAsString()) as Map;
    final item = (listed['problems'] as List).single as Map;
    expect(item['detectedAt'], isNotNull);
    expect(item.containsKey('stale'), isTrue);
  });

  test('stale version-1 findings are hidden by default and ignored in precision', () async {
    final project = await store.createProject(name: 's4-stale', publicUrl: config.publicUrl);
    final pid = project['id'] as String;
    final currentId = await problems.upsert(
      projectId: pid,
      detector: 'retry_loop',
      fingerprint: 'current',
      title: 'Current retry',
    );
    await problems.label(pid, currentId, 'real');
    await (await db.connect()).execute(
      Sql.named(
          'UPDATE detected_problems SET pattern_id = @pat, pattern_ver = 2, last_detected_at = now() WHERE id = @id'),
      parameters: {'id': currentId, 'pat': 'retry_loop'},
    );
    await (await db.connect()).execute(
      Sql.named('UPDATE problem_feedback SET pattern_ver = 2 WHERE problem_id = @id'),
      parameters: {'id': currentId},
    );
    final staleId = await problems.upsert(
      projectId: pid,
      detector: 'retry_loop',
      fingerprint: 'old',
      title: 'Old retry',
    );
    await (await db.connect()).execute(
      Sql.named(
          'UPDATE detected_problems SET pattern_id = @pat, pattern_ver = 1, last_detected_at = now() WHERE id = @id'),
      parameters: {'id': staleId, 'pat': 'retry_loop'},
    );
    await problems.label(pid, staleId, 'false_alarm');
    final listed = jsonDecode(await (await api('GET', '/api/projects/$pid/problems')).readAsString()) as Map;
    final ids = [for (final p in listed['problems'] as List) (p as Map)['id']];
    expect(ids, contains(currentId));
    expect(ids, isNot(contains(staleId)));
    final staleListed = jsonDecode(await (await api('GET',
            '/api/projects/$pid/problems?includeStale=1'))
        .readAsString()) as Map;
    final staleItem = [
      for (final p in staleListed['problems'] as List)
        if (p is Map && p['id'] == staleId) p,
    ];
    expect(staleItem, isNotEmpty);
    expect(staleItem.single['stale'], isTrue);
    expect(staleItem.single['patternVer'], 1);
    final patterns = jsonDecode(await (await api('GET', '/api/projects/$pid/patterns')).readAsString()) as Map;
    final retry = [
      for (final p in (patterns['patterns'] as List))
        if (p is Map && p['id'] == 'retry_loop') p,
    ];
    expect(retry.single['labeled'], 1);
    expect(retry.single['useful'], 1);
    expect(retry.single['notUseful'], 0);
  });
}
