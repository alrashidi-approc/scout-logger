@Tags(['db'])
library;

import 'dart:convert';

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:scout_server/util/event_filters.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();
  final store = ScoutStore(db);
  final rollback = ScoutStore(db, payloadSplit: false);
  var n = 0;

  Future<String> newProject() async {
    final id = 'd${n++}';
    await (await db.connect()).execute(
      Sql.named('INSERT INTO projects (id, name, slug) VALUES (@id, @id, @id)'),
      parameters: {'id': id},
    );
    return id;
  }

  Future<ResultRow> one(String sql, Map<String, Object?> params) async =>
      (await (await db.connect()).execute(Sql.named(sql), parameters: params)).first;

  Map<String, dynamic> fatNetwork() => {
        'level': 'error',
        'category': 'network',
        'environment': 'production',
        'action': 'request',
        'user': {'id': 'u1', 'email': 'hidden@example.com', 'name': 'Hidden User'},
        'device': {
          'platform': 'android',
          'appVersion': '1.2.3',
          'buildNumber': '45',
          'deviceName': 'Pixel 8',
          'model': 'Pixel',
          'isSimulator': false,
          'ram': '12GB',
          'disk': '256GB',
        },
        'screen': {'currentRoute': '/orders'},
        'screenTrail': [
          for (var i = 0; i < 20; i++) {'route': '/step-$i', 'at': '2026-12-14T00:00:0$i'},
        ],
        'breadcrumbs': [
          for (var i = 0; i < 40; i++) {'message': 'crumb $i with extra padding ${'x' * 40}'},
        ],
        'custom': {'note': 'body context that must leave the hot table'},
        'network': {
          'method': 'POST',
          'url': 'https://api.test/orders',
          'statusCode': 500,
          'error': 'timeout',
          'request': {'headers': {'authorization': 'secret'}, 'body': 'request-body-${'y' * 400}'},
          'response': {
            'headers': {'content-type': 'application/json'},
            'body': 'response-body-${'z' * 800}',
          },
          'curl': 'curl https://api.test/orders',
          'readable': {
            'faultKind': 'server_error',
            'faultClass': 'server',
            'operationalError': true,
            'failureKind': 'receive_timeout',
          },
        },
      };

  test('migration creates event_details and promoted filter columns', () async {
    final cols = {
      for (final r in await (await db.connect()).execute('''
        SELECT column_name FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'event_details'
      '''))
        r[0] as String,
    };
    expect(cols, containsAll({'event_id', 'received_at', 'payload', 'enrichment'}));
    final promoted = {
      for (final r in await (await db.connect()).execute('''
        SELECT column_name FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'events'
          AND column_name IN ('level', 'category', 'failure_kind', 'route', 'app_version', 'environment')
      '''))
        r[0] as String,
    };
    expect(promoted, containsAll({'level', 'category', 'failure_kind', 'route', 'app_version', 'environment'}));
  });

  test('outcome columns are plain booleans written from Dart', () async {
    final generated = {
      for (final r in await (await db.connect()).execute('''
        SELECT a.attname, a.attgenerated::text
        FROM pg_attribute a
        JOIN pg_class c ON c.oid = a.attrelid
        WHERE c.relname = 'events' AND a.attname IN ('is_error', 'is_success', 'is_heartbeat')
      '''))
        r[0].toString(): r[1].toString(),
    };
    expect(generated.keys, containsAll({'is_error', 'is_success', 'is_heartbeat'}));
    expect(generated.values, everyElement(''));

    final pid = await newProject();
    final payload = fatNetwork();
    await store.ingestBatch(
      projectId: pid,
      keyId: 'k',
      enrichment: const {},
      events: [
        IngestEvent(type: 'network', timestamp: DateTime.now().toUtc().toIso8601String(), payload: payload),
        IngestEvent(
          type: 'session',
          timestamp: DateTime.now().toUtc().toIso8601String(),
          payload: {'action': 'start', 'level': 'info'},
        ),
      ],
    );
    final net = await one(
      'SELECT is_error, is_success, is_heartbeat FROM events WHERE project_id = @pid AND type = \'network\'',
      {'pid': pid},
    );
    expect(net[0], isErrorEvent('network', payload));
    expect(net[1], isSuccessEvent('network', payload));
    expect(net[2], isFalse);
    final start = await one(
      'SELECT is_heartbeat FROM events WHERE project_id = @pid AND type = \'session\'',
      {'pid': pid},
    );
    expect(start[0], isFalse);
    await (await db.connect()).execute(
      Sql.named('''
        INSERT INTO events (id, project_id, type, occurred_at, payload)
        VALUES ('hb-$pid', @pid, 'session', now(), '{"action":"heartbeat"}'::jsonb)
      '''),
      parameters: {'pid': pid},
    );
    final hb = await one('SELECT is_heartbeat FROM events WHERE id = @id', {'id': 'hb-$pid'});
    expect(hb[0], isTrue);
  });

  test('ingest stores a small summary on events and the full payload on event_details', () async {
    final pid = await newProject();
    final payload = fatNetwork();
    await store.ingestBatch(
      projectId: pid,
      keyId: 'k',
      enrichment: {
        'receivedAt': DateTime.now().toUtc().toIso8601String(),
        'geo': {'country': 'KW'},
      },
      events: [IngestEvent(type: 'network', timestamp: DateTime.now().toUtc().toIso8601String(), payload: payload)],
    );
    final row = await one(
      '''
        SELECT e.id, e.payload, e.level, e.category, e.failure_kind, e.route, e.app_version, e.environment,
               octet_length(e.payload::text), d.payload, d.enrichment
        FROM events e
        JOIN event_details d ON d.event_id = e.id
        WHERE e.project_id = @pid
      ''',
      {'pid': pid},
    );
    final summary = row[1] is Map ? Map<String, dynamic>.from(row[1] as Map) : jsonDecode(row[1] as String) as Map;
    final details = row[9] is Map ? Map<String, dynamic>.from(row[9] as Map) : jsonDecode(row[9] as String) as Map;
    expect(row[8] as int, lessThan(512));
    expect(summary.containsKey('breadcrumbs'), isFalse);
    expect(summary.containsKey('screenTrail'), isFalse);
    expect((summary['network'] as Map?)?['response'], isNull);
    expect(details['breadcrumbs'], isA<List>());
    expect(((details['network'] as Map)['response'] as Map)['body'], contains('response-body-'));
    expect(row[2], 'error');
    expect(row[3], 'network');
    expect(row[4], 'receive_timeout');
    expect(row[5], isNotEmpty);
    expect(row[6], '1.2.3+45');
    expect(row[7], 'production');
  });

  test('getEvent returns the full payload so the detail screen is unchanged', () async {
    final pid = await newProject();
    final payload = fatNetwork();
    await store.ingestBatch(
      projectId: pid,
      keyId: 'k',
      enrichment: {
        'geo': {'country': 'KW'},
      },
      events: [IngestEvent(type: 'network', timestamp: DateTime.now().toUtc().toIso8601String(), payload: payload)],
    );
    final id = (await one('SELECT id FROM events WHERE project_id = @pid', {'pid': pid}))[0] as String;
    final event = (await store.getEvent(pid, id))!;
    final got = Map<String, dynamic>.from(event['payload'] as Map);
    expect(got['breadcrumbs'], isA<List>());
    expect(((got['network'] as Map)['response'] as Map)['body'], contains('response-body-'));
    expect((got['device'] as Map)['deviceName'], 'Pixel 8');
    expect((got['user'] as Map)['email'], 'hidden@example.com');
    expect(Map<String, dynamic>.from(event['enrichment'] as Map)['geo'], isA<Map>());
    final around = event['sessionEvents'] as List;
    expect(around, isNotEmpty);
    expect((around.first as Map)['level'], 'error');
    expect((around.first as Map)['category'], 'network');
  });

  test('listEvents still filters by level and category after the split', () async {
    final pid = await newProject();
    await store.ingestBatch(
      projectId: pid,
      keyId: 'k',
      enrichment: const {},
      events: [
        IngestEvent(type: 'network', timestamp: DateTime.now().toUtc().toIso8601String(), payload: fatNetwork()),
        IngestEvent(
          type: 'log',
          timestamp: DateTime.now().toUtc().toIso8601String(),
          payload: {'level': 'info', 'category': 'ui', 'message': 'opened'},
        ),
      ],
    );
    final errors = await store.listEvents(pid, level: 'error', view: 'all');
    expect((errors['events'] as List).map((e) => (e as Map)['type']), ['network']);
    expect(((errors['events'] as List).first as Map)['networkUrl'], 'https://api.test/orders');
    final ui = await store.listEvents(pid, category: 'ui', view: 'all');
    expect((ui['events'] as List).map((e) => (e as Map)['type']), ['log']);
  });

  test('PAYLOAD_SPLIT=false keeps the full payload on events and getEvent still works', () async {
    final pid = await newProject();
    final payload = fatNetwork();
    await rollback.ingestBatch(
      projectId: pid,
      keyId: 'k',
      enrichment: const {},
      events: [IngestEvent(type: 'network', timestamp: DateTime.now().toUtc().toIso8601String(), payload: payload)],
    );
    final row = await one('SELECT id, payload, octet_length(payload::text) FROM events WHERE project_id = @pid', {'pid': pid});
    expect(row[2] as int, greaterThan(512));
    final stored = row[1] is Map ? Map<String, dynamic>.from(row[1] as Map) : jsonDecode(row[1] as String) as Map;
    expect(stored['breadcrumbs'], isA<List>());
    final event = (await rollback.getEvent(pid, row[0] as String))!;
    expect(((event['payload'] as Map)['network'] as Map)['response'], isA<Map>());
  });
}
