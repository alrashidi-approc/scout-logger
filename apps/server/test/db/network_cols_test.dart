@Tags(['db'])
library;

import 'dart:convert';

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';
import 'package:scout_server/app.dart';
import 'package:scout_server/config/server_config.dart';
import 'package:scout_server/db/scout_db.dart';
import 'package:scout_server/store/analytics_store.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:scout_server/util/dates.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();
  final store = ScoutStore(db);
  final analytics = AnalyticsStore(db);
  const pid = 'nc';
  final now = DateTime.now().toUtc();

  IngestEvent net(String url, int status, {String? contentType, String? body, int minutesAgo = 1}) => IngestEvent(
        type: 'network',
        timestamp: now.subtract(Duration(minutes: minutesAgo)).toIso8601String(),
        payload: {
          'environment': 'production',
          'network': {
            'method': 'GET',
            'url': url,
            'statusCode': status,
            'hasResponse': true,
            if (contentType != null) 'response': {'headers': {'content-type': contentType}, if (body != null) 'body': body},
          },
        },
      );

  setUpAll(() async {
    await (await db.connect()).execute(
      Sql.named('INSERT INTO projects (id, name, slug) VALUES (@id, @id, @id)'),
      parameters: {'id': pid},
    );
  });

  test('ingest fills status_code, content_type and route', () async {
    await store.ingestBatch(projectId: pid, keyId: 'k', enrichment: const {}, events: [
      net('https://api.x/users/123/pay', 403, contentType: 'text/html; charset=utf-8', body: '<html>blocked'),
    ]);
    final row = (await (await db.connect()).execute(
      Sql.named("SELECT status_code, content_type, route FROM events WHERE project_id = @pid ORDER BY occurred_at DESC LIMIT 1"),
      parameters: {'pid': pid},
    )).first;
    expect(row[0], 403);
    expect(row[1], 'text/html');
    expect(row[2], apiEndpointPath('https://api.x/users/123/pay'));
  });

  test('WAF list still matches old rows whose promoted columns are null', () async {
    await (await db.connect()).execute(
      Sql.named('''
        INSERT INTO events (id, project_id, type, occurred_at, payload, status_code, content_type, route)
        VALUES (
          'legacy-waf', @pid, 'network', @at,
          @payload::jsonb, NULL, NULL, NULL
        )
      '''),
      parameters: {
        'pid': pid,
        'at': now.subtract(const Duration(hours: 2)),
        'payload': jsonEncode({
          'network': {
            'url': 'https://edge.x/legacy',
            'statusCode': 403,
            'response': {'headers': {'content-type': 'text/html'}, 'body': '<html>Request Rejected'},
          },
        }),
      },
    );
    final page = await store.listEvents(pid, type: 'waf', window: TimeWindow.lastDays(7), limit: 50);
    final ids = [for (final e in page['events'] as List) (e as Map)['id']];
    expect(ids, contains('legacy-waf'));
  });

  test('WAF EXPLAIN uses the partial network error index', () async {
    final conn = await db.connect();
    await conn.execute('''
      INSERT INTO events (id, project_id, type, occurred_at, payload, status_code, content_type, route)
      SELECT 'bulk-' || g, '$pid', 'network', now() - (g || ' seconds')::interval,
             jsonb_build_object('network', jsonb_build_object('statusCode', CASE WHEN g % 20 = 0 THEN 403 ELSE 200 END, 'url', 'https://x/a')),
             CASE WHEN g % 20 = 0 THEN 403 ELSE 200 END,
             CASE WHEN g % 20 = 0 THEN 'text/html' ELSE 'application/json' END,
             'x/a'
      FROM generate_series(1, 20000) g
    ''');
    await conn.execute('ANALYZE events');
    final plan = await conn.execute('''
      EXPLAIN
      SELECT id FROM events
      WHERE project_id = '$pid'
        AND type = 'network'
        AND status_code >= 400
        AND occurred_at >= now() - interval '7 days'
      ORDER BY occurred_at DESC
      LIMIT 50
    ''');
    final text = plan.map((r) => r[0]).join('\n');
    expect(text, contains('events_project_network_err'));
  });

  test('apiHits still counts a promoted-column network call', () async {
    final day = DateTime.utc(now.year, now.month, now.day);
    final r = await analytics.apiHits(pid, from: day, to: day, tz: 'UTC');
    expect((r['totals'] as Map)['hits'], greaterThan(0));
  });

  test('WAF events default window is 7 days when the query omits a period', () async {
    final project = await store.createProject(name: 'wafwin', publicUrl: 'http://localhost:8080');
    final id = project['id'] as String;
    await store.ingestBatch(projectId: id, keyId: 'k', enrichment: const {}, events: [
      net('https://edge.x/old', 403, contentType: 'text/html', minutesAgo: 10 * 24 * 60),
      net('https://edge.x/new', 403, contentType: 'text/html', minutesAgo: 30),
    ]);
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
    final handler = createApp(config: config, store: store);
    final res = await handler(Request(
      'GET',
      Uri.parse('http://localhost/api/projects/$id/events?type=waf'),
      headers: {'X-API-Key': config.dashboardApiKey},
    ));
    expect(res.statusCode, 200);
    final body = jsonDecode(await res.readAsString()) as Map;
    final urls = [for (final e in body['events'] as List) (e as Map)['networkUrl'] ?? (e as Map)['url']];
    expect(urls.join(' '), contains('/new'));
    expect(urls.join(' '), isNot(contains('/old')));
  });
}
