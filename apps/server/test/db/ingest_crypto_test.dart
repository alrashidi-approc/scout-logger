@Tags(['db'])
library;

import 'dart:convert';

import 'package:scout_server/app.dart';
import 'package:scout_server/config/server_config.dart';
import 'package:scout_server/services/ingest_crypto.dart';
import 'package:scout_server/services/key_cipher.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:scout_server/util/ingest_envelope.dart';
import 'package:postgres/postgres.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();

  final store = ScoutStore(db, cipher: KeyCipher('b' * 64));
  final crypto = IngestCrypto(db, KeyCipher('b' * 64));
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

  late String projectId;
  late String ingestKey;

  setUp(() async {
    final created = await store.createProject(
      name: 'ingest-crypto-${DateTime.now().microsecondsSinceEpoch}',
      publicUrl: 'https://scout.test',
    );
    projectId = created['id'] as String;
    ingestKey = created['ingestKey'] as String;
  });

  Future<Response> post(Object body) async {
    return await createApp(config: config, store: store)(Request(
      'POST',
      Uri.parse('http://localhost/v1/events/batch'),
      headers: {
        'authorization': 'Bearer $ingestKey',
        'content-type': 'application/json',
      },
      body: jsonEncode(body),
    ));
  }

  Future<List<String?>> messages(String id) async {
    final rows = await (await db.connect()).execute(
      Sql.named('SELECT message FROM events WHERE project_id = @id'),
      parameters: {'id': id},
    );
    return [for (final row in rows) row[0] as String?];
  }

  test('plaintext batch still succeeds while the cutoff is off', () async {
    final res = await post({
      'events': [
        {'type': 'log', 'timestamp': DateTime.now().toUtc().toIso8601String(), 'payload': {'message': 'plain'}},
      ],
    });
    expect(res.statusCode, 202);
    final settings = await store.getProjectSettings(projectId);
    final seen = (settings['ingest'] as Map)['lastPlaintextIngestAt'];
    expect(seen, isNotNull);
    expect(await messages(projectId), contains('plain'));
    await store.updateProjectSettings(projectId, {'identityMode': 'hashed'});
    final again = await store.getProjectSettings(projectId);
    expect((again['ingest'] as Map)['lastPlaintextIngestAt'], seen);
  });

  test('envelope decrypts and stores the same event shape', () async {
    final advertised = await crypto.clientConfig(projectId);
    final envelope = await sealIngestEnvelope(
      plaintext: jsonEncode({
        'events': [
          {'type': 'log', 'timestamp': DateTime.now().toUtc().toIso8601String(), 'payload': {'message': 'sealed'}},
        ],
      }),
      kid: advertised['kid'] as String,
      serverPublicKey: _unb64(advertised['publicKey'] as String),
      projectId: projectId,
    );
    final res = await post(envelope);
    expect(res.statusCode, 202);
    final settings = await store.getProjectSettings(projectId);
    expect((settings['ingest'] as Map)['lastEncryptedIngestAt'], isNotNull);
    expect(await messages(projectId), contains('sealed'));
  });

  test('bad envelope returns 400 and stores nothing', () async {
    final advertised = await crypto.clientConfig(projectId);
    final envelope = await sealIngestEnvelope(
      plaintext: jsonEncode({
        'events': [
          {'type': 'log', 'payload': {'message': 'nope'}},
        ],
      }),
      kid: advertised['kid'] as String,
      serverPublicKey: _unb64(advertised['publicKey'] as String),
      projectId: 'other-project',
    );
    final res = await post(envelope);
    expect(res.statusCode, 400);
    expect(jsonDecode(await res.readAsString())['error'], 'ingest_decrypt_failed');
    expect(await messages(projectId), isEmpty);
  });

  test('client config includes ingestCrypto and keeps sdk', () async {
    final res = await Future.value(createApp(config: config, store: store)(Request(
      'GET',
      Uri.parse('http://localhost/v1/client/config'),
      headers: {'authorization': 'Bearer $ingestKey'},
    )));
    expect(res.statusCode, 200);
    final body = jsonDecode(await res.readAsString()) as Map;
    expect(body['sdk'], isA<Map>());
    expect(body['ingestCrypto']['alg'], ingestEnvelopeAlg);
    expect(body['ingestCrypto']['required'], false);
  });

  test('cutoff rejects plaintext and still accepts an envelope', () async {
    final conn = await db.connect();
    await conn.execute(
      Sql.named(
        "UPDATE projects SET settings = COALESCE(settings, '{}'::jsonb) || '{\"ingest\":{\"requireEncrypted\":true}}'::jsonb WHERE id = @id",
      ),
      parameters: {'id': projectId},
    );
    final plain = await post({
      'events': [
        {'type': 'log', 'payload': {'message': 'plain'}},
      ],
    });
    expect(plain.statusCode, 426);

    final advertised = await crypto.clientConfig(projectId);
    final envelope = await sealIngestEnvelope(
      plaintext: jsonEncode({
        'events': [
          {'type': 'log', 'timestamp': DateTime.now().toUtc().toIso8601String(), 'payload': {'message': 'sealed'}},
        ],
      }),
      kid: advertised['kid'] as String,
      serverPublicKey: _unb64(advertised['publicKey'] as String),
      projectId: projectId,
    );
    expect((await post(envelope)).statusCode, 202);
  });

  test('cutoff can be enabled after encrypted ingest and quiet plaintext', () async {
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        UPDATE projects
        SET settings = COALESCE(settings, '{}'::jsonb) || @patch::jsonb
        WHERE id = @id
      '''),
      parameters: {
        'id': projectId,
        'patch': jsonEncode({
          'ingest': {
            'lastEncryptedIngestAt': DateTime.now().toUtc().toIso8601String(),
            'lastPlaintextIngestAt': DateTime.now().toUtc().subtract(const Duration(days: 8)).toIso8601String(),
          },
        }),
      },
    );
    final saved = await store.updateProjectSettings(projectId, {
      'ingest': {'requireEncrypted': true},
    });
    expect((saved['ingest'] as Map)['requireEncrypted'], true);
    final off = await store.updateProjectSettings(projectId, {
      'ingest': {'requireEncrypted': false},
    });
    expect((off['ingest'] as Map)['requireEncrypted'], false);
  });

  test('cutoff cannot be enabled while plaintext is recent', () async {
    await post({
      'events': [
        {'type': 'log', 'payload': {'message': 'plain'}},
      ],
    });
    expect(
      () => store.updateProjectSettings(projectId, {
        'ingest': {'requireEncrypted': true},
      }),
      throwsA(isA<FormatException>()),
    );
  });

  test('retired kid decrypts during the grace window and fails after the key is cleared', () async {
    final before = await crypto.clientConfig(projectId);
    final envelope = await sealIngestEnvelope(
      plaintext: jsonEncode({
        'events': [
          {'type': 'log', 'timestamp': DateTime.now().toUtc().toIso8601String(), 'payload': {'message': 'old-key'}},
        ],
      }),
      kid: before['kid'] as String,
      serverPublicKey: _unb64(before['publicKey'] as String),
      projectId: projectId,
    );
    await crypto.rotate();
    expect((await post(envelope)).statusCode, 202);

    final conn = await db.connect();
    await conn.execute(
      Sql.named(
        "UPDATE ingest_crypto_keys SET retired_at = now() - interval '15 days', private_key_enc = '' WHERE kid = @kid",
      ),
      parameters: {'kid': before['kid']},
    );
    expect((await post(envelope)).statusCode, 400);
  });
}

List<int> _unb64(String text) {
  final padded = text.padRight(text.length + (4 - text.length % 4) % 4, '=');
  return base64Url.decode(padded);
}
