import 'dart:io';

import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'package:scout_server/app.dart';
import 'package:scout_server/config/server_config.dart';
import 'package:scout_server/db/scout_db.dart';
import 'package:scout_server/routes/web_routes.dart';
import 'package:scout_server/store/scout_store.dart';

ServerConfig _config(String dir) => ServerConfig(
      host: '0.0.0.0',
      port: 8080,
      dbConfig: DbConfig(host: 'localhost', port: 5432, database: 'scout', username: 'scout', password: 'scout'),
      dashboardApiKey: 'k',
      publicUrl: 'http://localhost:8080',
      geoEnabled: false,
      dashboardWebDir: dir,
      dashboardWebPath: 'scout/dashboard',
      jwtSecret: 'secret',
      jwtSessionTtlDays: 1,
      jwtRememberTtlDays: 30,
      smtpHost: '',
      smtpPort: 587,
      smtpUser: '',
      smtpPassword: '',
      smtpFrom: '',
      smtpAllowInsecure: false,
      encryptionKey: 'secret',
      platformOwnerEmail: 'owner@test.com',
      slackSigningSecret: '',
    );

void main() {
  late Directory dir;
  late Handler handler;
  late Handler app;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('scout-web-');
    File('${dir.path}/index.html').writeAsStringSync('<html>scout</html>');
    File('${dir.path}/main.dart.js').writeAsStringSync('// js');
    Directory('${dir.path}/assets').createSync();
    File('${dir.path}/assets/FontManifest.json').writeAsStringSync('[]');
    File('${dir.path}/assets/sample.json').writeAsStringSync('{"ok":true}');
    final config = _config(dir.path);
    handler = dashboardWebHandler(config)!;
    app = createApp(
      config: config,
      store: ScoutStore(ScoutDb(config.dbConfig)),
    );
  });

  tearDown(() => dir.deleteSync(recursive: true));

  test('dashboardWebHandler falls back to index.html for client routes', () async {
    final spa = await handler(Request('GET', Uri.parse('http://localhost/p/proj/issues')));
    expect(spa.statusCode, 200);
    expect(spa.headers['cache-control'], contains('no-cache'));
    expect(await spa.readAsString(), '<html>scout</html>');

    final asset = await handler(Request('GET', Uri.parse('http://localhost/main.dart.js')));
    expect(asset.statusCode, 200);
    expect(asset.headers['cache-control'], contains('no-cache'));
    expect(await asset.readAsString(), '// js');

    final missing = await handler(Request('GET', Uri.parse('http://localhost/missing.asset.js')));
    expect(missing.statusCode, 404);
  });

  test('serves nested assets, rejects encoded separators, and keeps SPA fallback', () async {
    final nested = await handler(Request('GET', Uri.parse('http://localhost/assets/FontManifest.json')));
    expect(nested.statusCode, 200);
    expect(await nested.readAsString(), '[]');

    final encodedAsset = await handler(Request('GET', Uri.parse('http://localhost/assets%2Fsample.json')));
    expect(encodedAsset.statusCode, 404);

    final client = await handler(Request('GET', Uri.parse('http://localhost/p/proj/devices/login')));
    expect(client.statusCode, 200);
    expect(await client.readAsString(), '<html>scout</html>');

    final encodedClient = await handler(Request('GET', Uri.parse('http://localhost/p/proj/devices/a%2Fb')));
    expect(encodedClient.statusCode, 200);
    expect(await encodedClient.readAsString(), '<html>scout</html>');
  });

  test('serves the dashboard from the /scout/dashboard/ subpath', () async {
    Future<Response> get(String path) async =>
        app(Request('GET', Uri.parse('http://localhost$path')));

    final nested = await get('/scout/dashboard/assets/FontManifest.json');
    expect(nested.statusCode, 200);
    expect(await nested.readAsString(), '[]');

    final encodedAsset = await get('/scout/dashboard/assets%2Fsample.json');
    expect(encodedAsset.statusCode, 404);

    final client = await get('/scout/dashboard/p/proj/devices/login');
    expect(client.statusCode, 200);
    expect(await client.readAsString(), '<html>scout</html>');

    final encodedClient = await get('/scout/dashboard/p/proj/devices/a%2Fb');
    expect(encodedClient.statusCode, 200);
    expect(await encodedClient.readAsString(), '<html>scout</html>');
  });
}
