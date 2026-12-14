import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:postgres/postgres.dart';
import 'package:scout_server/config/env_file.dart';

/// Synthetic SDK-shaped load against a local Scout stack.
///
///   dart run bin/loadgen.dart --dry-run --events 1000
///   dart run bin/loadgen.dart --rate 1 --duration 180 --out ../../docs/perf/baseline-1x.md
const kBaseEventsPerSec = 0.5;
const kBatchSize = 20;

Future<void> main(List<String> args) async {
  if (args.contains('--help') || args.contains('-h')) {
    stdout.writeln(_usage);
    return;
  }
  final percentiles = _flag(args, '--percentiles');
  if (percentiles != null) {
    final samples = percentiles.split(',').map(int.parse).toList()..sort();
    stdout.writeln(jsonEncode({
      'p50': percentile(samples, 50),
      'p95': percentile(samples, 95),
      'p99': percentile(samples, 99),
    }));
    return;
  }

  final rate = int.parse(_flag(args, '--rate') ?? '1');
  if (rate != 1 && rate != 10 && rate != 100) {
    stderr.writeln('--rate must be 1, 10, or 100');
    exitCode = 1;
    return;
  }
  final eventsPerSec = kBaseEventsPerSec * rate;
  final seed = int.parse(_flag(args, '--seed') ?? '1');
  final eventCount = int.parse(_flag(args, '--events') ?? '0');
  final durationSec = int.parse(_flag(args, '--duration') ?? '60');
  final dry = args.contains('--dry-run');
  final rng = Random(seed);

  if (dry) {
    final n = eventCount > 0 ? eventCount : 1000;
    final built = [for (var i = 0; i < n; i++) buildEvent(i, rng)];
    stdout.writeln(jsonEncode(dryReport(built, rate: rate, eventsPerSec: eventsPerSec)));
    return;
  }

  final env = EnvFile.load();
  final base = (_flag(args, '--base') ?? env['PUBLIC_URL'] ?? 'http://127.0.0.1:8080').replaceAll(RegExp(r'/+$'), '');
  final apiKey = _flag(args, '--api-key') ?? env['DASHBOARD_API_KEY'] ?? '';
  if (apiKey.isEmpty) {
    stderr.writeln('Set DASHBOARD_API_KEY or --api-key');
    exitCode = 1;
    return;
  }

  final client = HttpClient();
  try {
    final health = await _get(client, Uri.parse('$base/health'));
    if (health.status != 200) {
      stderr.writeln('Server not healthy at $base');
      exitCode = 1;
      return;
    }

    final projects = await _ensureProjects(
      client,
      base,
      apiKey,
      _flag(args, '--keys'),
      projectCount: int.parse(_flag(args, '--projects') ?? '2'),
    );
    final dbSizeBefore = await _dbSize(env);
    final started = DateTime.now().toUtc();
    final ingestMs = <int>[];
    var sent = 0;
    var accepted = 0;
    var status4xx = 0;
    var status5xx = 0;
    final deadline = started.add(Duration(seconds: durationSec));
    var i = 0;
    while (DateTime.now().toUtc().isBefore(deadline)) {
      final batchStart = DateTime.now();
      final project = projects[i % projects.length];
      final country = i.isEven ? 'KW' : 'EG';
      final events = [for (var b = 0; b < kBatchSize; b++) buildEvent(i * kBatchSize + b, rng)];
      final sw = Stopwatch()..start();
      final res = await _post(
        client,
        Uri.parse('$base/v1/events/batch'),
        jsonEncode({'events': events.map((e) => e.json).toList()}),
        headers: {
          'Authorization': 'Bearer ${project.key}',
          'Content-Type': 'application/json',
          'CF-IPCountry': country,
        },
      );
      sw.stop();
      ingestMs.add(sw.elapsedMilliseconds);
      sent += events.length;
      if (res.status >= 200 && res.status < 300) {
        accepted += events.length;
      } else if (res.status >= 400 && res.status < 500) {
        status4xx++;
      } else if (res.status >= 500) {
        status5xx++;
      }
      i++;
      final target = Duration(microseconds: ((kBatchSize / eventsPerSec) * 1e6).round());
      final wait = target - (DateTime.now().difference(batchStart));
      if (wait > Duration.zero) await Future<void>.delayed(wait);
    }
    final elapsed = DateTime.now().toUtc().difference(started);
    ingestMs.sort();

    final dash = <String, List<int>>{};
    for (final project in projects) {
      for (final ep in dashboardEndpoints(project.id)) {
        final samples = dash.putIfAbsent(ep.name, () => <int>[]);
        for (var n = 0; n < 8; n++) {
          final sw = Stopwatch()..start();
          await _get(
            client,
            Uri.parse('$base${ep.path}'),
            headers: {'X-API-Key': apiKey},
          );
          sw.stop();
          samples.add(sw.elapsedMilliseconds);
        }
      }
    }

    final dbSizeAfter = await _dbSize(env);
    final hours = elapsed.inMilliseconds / 3600000;
    final growthPerHour = (dbSizeBefore != null && dbSizeAfter != null && hours > 0)
        ? ((dbSizeAfter - dbSizeBefore) / hours).round()
        : null;
    final rowsPerSec = elapsed.inMilliseconds == 0 ? 0.0 : accepted / (elapsed.inMilliseconds / 1000);

    final md = renderReport(
      rate: rate,
      eventsPerSec: eventsPerSec,
      duration: elapsed,
      sent: sent,
      accepted: accepted,
      status4xx: status4xx,
      status5xx: status5xx,
      ingestMs: ingestMs,
      rowsPerSec: rowsPerSec,
      dbSizeBefore: dbSizeBefore,
      dbSizeAfter: dbSizeAfter,
      growthPerHour: growthPerHour,
      dashboard: dash,
      projects: projects,
    );
    stdout.write(md);
    final out = _flag(args, '--out');
    if (out != null) {
      final file = File(out);
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(md);
    }
  } finally {
    client.close(force: true);
  }
}

const _usage = '''
Usage: dart run bin/loadgen.dart [options]
  --dry-run              print mix JSON, do not send
  --events N             dry-run event count (default 1000)
  --rate 1|10|100        1× = 0.5 events/s (today's ~45k/day)
  --duration SEC         live run length (default 60)
  --base URL             default PUBLIC_URL or http://127.0.0.1:8080
  --api-key KEY          dashboard admin key
  --keys k1,k2           ingest keys; otherwise create Loadgen A/B
  --projects 1|2         project count (default 2; S2-7 uses 1)
  --out PATH             write markdown report
  --seed N
  --percentiles 1,2,3    print p50/p95/p99 JSON
''';

String? _flag(List<String> args, String name) {
  final i = args.indexOf(name);
  if (i < 0 || i + 1 >= args.length) return null;
  return args[i + 1];
}

int percentile(List<int> sorted, int p) {
  if (sorted.isEmpty) return 0;
  final rank = ((p / 100) * sorted.length).ceil().clamp(1, sorted.length);
  return sorted[rank - 1];
}

class BuiltEvent {
  BuiltEvent({
    required this.project,
    required this.country,
    required this.type,
    required this.hot,
    required this.json,
  });

  final int project;
  final String country;
  final String type;
  final bool hot;
  final Map<String, dynamic> json;

  int get payloadBytes => utf8.encode(jsonEncode(json['payload'])).length;
}

BuiltEvent buildEvent(int i, Random rng) {
  final slot = i % 10;
  final type = slot < 7 ? 'network' : (slot < 9 ? 'session' : 'error');
  final project = i % 2;
  final country = i.isEven ? 'KW' : 'EG';
  final user = 'user-${project + 1}-${(i % 40) + 1}';
  final install = 'install-${project + 1}-${(i % 25) + 1}';
  final session = 'sess-${project + 1}-${(i % 30) + 1}';
  final hot = type == 'error' && (i % 3 == 0);
  final message = switch (type) {
    'network' => i % 17 == 0 ? 'POST /api/pay returned 503' : 'GET /api/v1/orders',
    'session' => 'session heartbeat',
    _ => hot ? 'Null check operator used on a null value' : 'Payment failed: card declined',
  };
  final payload = <String, dynamic>{
    'message': message,
    'environment': 'production',
    'release': project == 0 ? 'com.kuwait.app@2.1.0+42' : 'com.egypt.app@1.4.2+18',
    'user': {'id': user, 'sessionId': session, 'anonymousId': install},
    'device': {
      'platform': i.isEven ? 'ios' : 'android',
      'model': i.isEven ? 'iPhone 14' : 'Pixel 7',
      'osVersion': i.isEven ? '17.4' : '14',
      'appVersion': project == 0 ? '2.1.0' : '1.4.2',
      'installId': install,
    },
    'screenTrail': [
      for (var s = 0; s < 8; s++) {'name': 'Screen$s', 'at': DateTime.now().toUtc().toIso8601String()},
    ],
    'breadcrumbs': [
      for (var b = 0; b < 12; b++) {'category': 'nav', 'message': 'tap $b ${'x' * 24}'},
    ],
    if (type == 'network')
      'network': {
        'method': i % 17 == 0 ? 'POST' : 'GET',
        'url': i % 17 == 0 ? 'https://api.example.com/api/pay' : 'https://api.example.com/api/v1/orders?x=${'q' * 40}',
        'statusCode': i % 17 == 0 ? 503 : 200,
        'durationMs': 40 + rng.nextInt(400),
        'request': {
          'headers': {'content-type': 'application/json', 'accept': 'application/json'},
          'body': '{"sku":"${'a' * 80}"}',
        },
        'response': {
          'headers': {'content-type': 'application/json'},
          'body': '{"ok":true,"items":["${'b' * 120}"]}',
        },
      },
    if (type == 'error')
      'stack': 'TypeError at ProfileScreen.build\n  at ProfileScreen.build (profile.dart:56)\n  at StatelessElement.build (framework.dart:5781)',
    if (type == 'session') 'action': i.isEven ? 'heartbeat' : 'start',
  };
  return BuiltEvent(
    project: project,
    country: country,
    type: type,
    hot: hot,
    json: {
      'type': type,
      'timestamp': DateTime.now().toUtc().toIso8601String(),
      'payload': payload,
    },
  );
}

Map<String, dynamic> dryReport(List<BuiltEvent> events, {required int rate, required double eventsPerSec}) {
  final mix = {'network': 0, 'session': 0, 'error': 0};
  final countries = <String, int>{};
  final projects = <int>{};
  var hot = 0;
  final sizes = <int>[];
  for (final e in events) {
    mix[e.type] = (mix[e.type] ?? 0) + 1;
    countries[e.country] = (countries[e.country] ?? 0) + 1;
    projects.add(e.project);
    if (e.hot) hot++;
    sizes.add(e.payloadBytes);
  }
  sizes.sort();
  return {
    'events': events.length,
    'projects': projects.length,
    'mix': mix,
    'countries': countries,
    'hotIssues': hot,
    'payloadBytes': {'p50': percentile(sizes, 50), 'p95': percentile(sizes, 95)},
    'rate': rate,
    'eventsPerSec': eventsPerSec,
  };
}

class LoadProject {
  LoadProject(this.id, this.key);
  final String id;
  final String key;
}

class LoadEndpoint {
  LoadEndpoint(this.name, this.path);
  final String name;
  final String path;
}

List<LoadEndpoint> dashboardEndpoints(String projectId) => [
      LoadEndpoint('projects', '/api/projects'),
      LoadEndpoint('overview', '/api/projects/$projectId/overview?days=7'),
      LoadEndpoint('events', '/api/projects/$projectId/events?days=7'),
      LoadEndpoint('search', '/api/projects/$projectId/search?q=timeout&days=7'),
      LoadEndpoint('issues', '/api/projects/$projectId/issues?days=7'),
      LoadEndpoint('facets', '/api/projects/$projectId/facets?days=30'),
      LoadEndpoint('sdk-health', '/api/projects/$projectId/sdk-health?days=7'),
      LoadEndpoint('stats', '/api/projects/$projectId/stats?days=30'),
      LoadEndpoint('api-hits', '/api/projects/$projectId/api-hits?days=7'),
      LoadEndpoint('waf', '/api/projects/$projectId/events?type=waf&days=7'),
    ];

Future<List<LoadProject>> _ensureProjects(
  HttpClient client,
  String base,
  String apiKey,
  String? keysFlag, {
  int projectCount = 2,
}) async {
  if (keysFlag != null && keysFlag.contains(',')) {
    final keys = keysFlag.split(',');
    final listed = await _get(client, Uri.parse('$base/api/projects'), headers: {'X-API-Key': apiKey});
    final body = jsonDecode(listed.body);
    final rows = body is Map && body['projects'] is List ? body['projects'] as List : (body is List ? body : const []);
    final ids = [
      for (final row in rows)
        if (row is Map) row['id']?.toString() ?? '',
    ];
    return [
      LoadProject(ids.isNotEmpty ? ids[0] : 'p1', keys[0]),
      LoadProject(ids.length > 1 ? ids[1] : (ids.isNotEmpty ? ids[0] : 'p2'), keys[1]),
    ];
  }
  final listed = await _get(client, Uri.parse('$base/api/projects'), headers: {'X-API-Key': apiKey});
  final listedBody = jsonDecode(listed.body);
  final rows = listedBody is Map && listedBody['projects'] is List ? listedBody['projects'] as List : const [];
  final byName = <String, String>{
    for (final row in rows)
      if (row is Map && row['name'] != null && row['id'] != null) row['name'].toString(): row['id'].toString(),
  };

  final out = <LoadProject>[];
  for (final name in ['Loadgen A', 'Loadgen B'].take(projectCount.clamp(1, 2))) {
    var id = byName[name];
    String? key;
    if (id == null) {
      final created = await _post(
        client,
        Uri.parse('$base/api/projects'),
        jsonEncode({'name': name}),
        headers: {'X-API-Key': apiKey, 'Content-Type': 'application/json'},
      );
      if (created.status >= 400) {
        stderr.writeln('Could not create $name: ${created.status} ${created.body}');
        exit(1);
      }
      final map = jsonDecode(created.body);
      final project = map is Map && map['project'] is Map ? Map<String, dynamic>.from(map['project'] as Map) : <String, dynamic>{};
      id = project['id']?.toString();
      key = project['ingestKey']?.toString();
    }
    if (id != null && (key == null || key.isEmpty)) {
      final credsRes = await _get(client, Uri.parse('$base/api/projects/$id/credentials'), headers: {'X-API-Key': apiKey});
      final credsBody = jsonDecode(credsRes.body);
      final creds = credsBody is Map && credsBody['credentials'] is Map
          ? Map<String, dynamic>.from(credsBody['credentials'] as Map)
          : <String, dynamic>{};
      key = (creds['ingestKey'] ?? creds['key'] ?? creds['dsn'])?.toString();
      if (key != null && key.contains('@')) {
        key = key.split('@').first.replaceFirst(RegExp(r'^https?://'), '');
      }
    }
    if (id == null || key == null || key.isEmpty) {
      stderr.writeln('Could not resolve ingest key for $name');
      exit(1);
    }
    out.add(LoadProject(id, key));
  }
  return out;
}

class _HttpResult {
  _HttpResult(this.status, this.body);
  final int status;
  final String body;
}

Future<_HttpResult> _get(HttpClient client, Uri uri, {Map<String, String>? headers}) async {
  final req = await client.getUrl(uri);
  headers?.forEach(req.headers.set);
  final res = await req.close();
  final body = await utf8.decodeStream(res);
  return _HttpResult(res.statusCode, body);
}

Future<_HttpResult> _post(HttpClient client, Uri uri, String body, {Map<String, String>? headers}) async {
  final req = await client.postUrl(uri);
  headers?.forEach(req.headers.set);
  req.add(utf8.encode(body));
  final res = await req.close();
  return _HttpResult(res.statusCode, await utf8.decodeStream(res));
}

Future<int?> _dbSize(EnvFile env) async {
  try {
    final conn = await Connection.open(
      Endpoint(
        host: env['DB_HOST'] ?? '127.0.0.1',
        port: int.parse(env['DB_PORT'] ?? '5433'),
        database: env['POSTGRES_DB'] ?? 'scout',
        username: env['POSTGRES_USER'] ?? 'scout',
        password: env['POSTGRES_PASSWORD'] ?? '',
      ),
      settings: const ConnectionSettings(sslMode: SslMode.disable, connectTimeout: Duration(seconds: 2)),
    );
    try {
      final rows = await conn.execute('SELECT pg_database_size(current_database())');
      return rows.first[0] as int;
    } finally {
      await conn.close();
    }
  } catch (_) {
    return null;
  }
}

String renderReport({
  required int rate,
  required double eventsPerSec,
  required Duration duration,
  required int sent,
  required int accepted,
  required int status4xx,
  required int status5xx,
  required List<int> ingestMs,
  required double rowsPerSec,
  required int? dbSizeBefore,
  required int? dbSizeAfter,
  required int? growthPerHour,
  required Map<String, List<int>> dashboard,
  required List<LoadProject> projects,
}) {
  String fmtBytes(int? n) {
    if (n == null) return 'n/a';
    if (n >= 1024 * 1024) return '${(n / (1024 * 1024)).toStringAsFixed(2)} MiB';
    return '${(n / 1024).toStringAsFixed(1)} KiB';
  }

  final buf = StringBuffer()
    ..writeln('# Scout perf baseline — $rate×')
    ..writeln()
    ..writeln('- generated: ${DateTime.now().toUtc().toIso8601String()}')
    ..writeln('- rate: $rate× (${eventsPerSec.toStringAsFixed(1)} events/s; 1× = 0.5/s ≈ 45k/day)')
    ..writeln('- duration: ${duration.inSeconds}s')
    ..writeln('- batch size: $kBatchSize')
    ..writeln('- projects: ${projects.map((p) => p.id).join(', ')}')
    ..writeln('- mix: 70% network / 20% session / 10% error; countries KW/EG')
    ..writeln()
    ..writeln('## Ingest')
    ..writeln()
    ..writeln('| metric | value |')
    ..writeln('|---|---|')
    ..writeln('| batches | ${ingestMs.length} |')
    ..writeln('| events sent | $sent |')
    ..writeln('| events accepted | $accepted |')
    ..writeln('| rows/s | ${rowsPerSec.toStringAsFixed(2)} |')
    ..writeln('| p50 | ${percentile(ingestMs, 50)} ms |')
    ..writeln('| p95 | ${percentile(ingestMs, 95)} ms |')
    ..writeln('| p99 | ${percentile(ingestMs, 99)} ms |')
    ..writeln('| 4xx batches | $status4xx |')
    ..writeln('| 5xx batches | $status5xx |')
    ..writeln('| DB size before | ${fmtBytes(dbSizeBefore)} |')
    ..writeln('| DB size after | ${fmtBytes(dbSizeAfter)} |')
    ..writeln('| DB growth/hour | ${fmtBytes(growthPerHour)} |')
    ..writeln()
    ..writeln('## Dashboard p95')
    ..writeln()
    ..writeln('| endpoint | p95 ms | samples |')
    ..writeln('|---|---|---|');
  for (final name in dashboard.keys) {
    final samples = [...dashboard[name]!]..sort();
    buf.writeln('| $name | ${percentile(samples, 95)} | ${samples.length} |');
  }
  buf
    ..writeln()
    ..writeln('Gate for later S2 tasks: no regression vs this baseline; target improvement on ingest p95 and the dashboard p95s above.');
  return buf.toString();
}
