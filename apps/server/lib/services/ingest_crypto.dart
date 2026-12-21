import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:postgres/postgres.dart';

import '../db/scout_db.dart';
import '../util/ingest_envelope.dart';
import 'key_cipher.dart';

class IngestCrypto {
  IngestCrypto(this.db, this.cipher);

  final ScoutDb db;
  final KeyCipher cipher;

  Future<void> ensureReady() async {
    final conn = await db.connect();
    await conn.execute('''
      UPDATE ingest_crypto_keys
      SET private_key_enc = ''
      WHERE retired_at IS NOT NULL
        AND retired_at < now() - interval '14 days'
        AND private_key_enc <> ''
    ''');
    final active = await conn.execute(
      'SELECT 1 FROM ingest_crypto_keys WHERE retired_at IS NULL LIMIT 1',
    );
    if (active.isNotEmpty) return;
    try {
      await _insertActive(conn);
    } catch (_) {
      final again = await conn.execute(
        'SELECT 1 FROM ingest_crypto_keys WHERE retired_at IS NULL LIMIT 1',
      );
      if (again.isEmpty) rethrow;
    }
  }

  Future<Map<String, dynamic>> clientConfig(String projectId) async {
    await ensureReady();
    final conn = await db.connect();
    final key = await _active(conn);
    final settings = await _settings(conn, projectId);
    return {
      'v': 1,
      'kid': key.kid,
      'alg': ingestEnvelopeAlg,
      'publicKey': _b64(key.publicKey),
      'required': _requireEncrypted(settings),
    };
  }

  Future<bool> requireEncrypted(String projectId) async {
    final conn = await db.connect();
    return _requireEncrypted(await _settings(conn, projectId));
  }

  Future<String> decrypt(String projectId, Map<String, dynamic> envelope) async {
    await ensureReady();
    final kid = envelope['kid']?.toString() ?? '';
    final conn = await db.connect();
    final key = await _keyById(conn, kid);
    if (key == null) throw IngestEnvelopeException('ingest_decrypt_failed');
    return openIngestEnvelope(envelope: envelope, key: key, projectId: projectId);
  }

  Future<void> recordAccepted(String projectId, {required bool encrypted}) async {
    final conn = await db.connect();
    final field = encrypted ? 'lastEncryptedIngestAt' : 'lastPlaintextIngestAt';
    final now = DateTime.now().toUtc().toIso8601String();
    await conn.execute(
      Sql.named('''
        UPDATE projects
        SET settings = jsonb_set(
          COALESCE(settings, '{}'::jsonb),
          '{ingest}',
          COALESCE(settings->'ingest', '{}'::jsonb) || @patch::jsonb,
          true
        )
        WHERE id = @id
      '''),
      parameters: {
        'id': projectId,
        'patch': jsonEncode({field: now}),
      },
    );
  }

  /// Returns an error message when [requireEncrypted] cannot be turned on.
  Future<String?> cutoffBlockReason(String projectId) async {
    final conn = await db.connect();
    final ingest = _ingest(await _settings(conn, projectId));
    final encrypted = DateTime.tryParse('${ingest['lastEncryptedIngestAt'] ?? ''}');
    final plain = DateTime.tryParse('${ingest['lastPlaintextIngestAt'] ?? ''}');
    final now = DateTime.now().toUtc();
    if (encrypted == null || now.difference(encrypted.toUtc()) > const Duration(days: 7)) {
      return 'encrypted ingest required from this project in the last 7 days';
    }
    if (plain != null && now.difference(plain.toUtc()) <= const Duration(days: 7)) {
      return 'plaintext ingest is still arriving';
    }
    return null;
  }

  Future<void> rotate() async {
    await ensureReady();
    final conn = await db.connect();
    await conn.execute(
      'UPDATE ingest_crypto_keys SET retired_at = now() WHERE retired_at IS NULL',
    );
    await _insertActive(conn);
  }

  Future<void> _insertActive(Session conn) async {
    final kid = 'ik_${_randomHex(16)}';
    final pair = await generateIngestKeyPair(kid);
    final enc = cipher.encrypt(base64Url.encode(pair.privateKey));
    await conn.execute(
      Sql.named('''
        INSERT INTO ingest_crypto_keys (kid, public_key, private_key_enc)
        VALUES (@kid, @pub, @priv)
      '''),
      parameters: {
        'kid': kid,
        'pub': _b64(pair.publicKey),
        'priv': enc,
      },
    );
  }

  Future<IngestKeyPair> _active(Session conn) async {
    final rows = await conn.execute('''
      SELECT kid, public_key, private_key_enc
      FROM ingest_crypto_keys
      WHERE retired_at IS NULL
      LIMIT 1
    ''');
    if (rows.isEmpty) throw StateError('ingest crypto key missing');
    return _rowKey(rows.first);
  }

  Future<IngestKeyPair?> _keyById(Session conn, String kid) async {
    if (kid.isEmpty) return null;
    final rows = await conn.execute(
      Sql.named('''
        SELECT kid, public_key, private_key_enc
        FROM ingest_crypto_keys
        WHERE kid = @kid
          AND private_key_enc <> ''
          AND (retired_at IS NULL OR retired_at >= now() - interval '14 days')
      '''),
      parameters: {'kid': kid},
    );
    if (rows.isEmpty) return null;
    return _rowKey(rows.first);
  }

  IngestKeyPair _rowKey(ResultRow row) {
    final priv = cipher.decrypt(row[2] as String?);
    if (priv == null || priv.isEmpty) throw IngestEnvelopeException('ingest_decrypt_failed');
    return IngestKeyPair(
      kid: row[0] as String,
      publicKey: _unb64(row[1] as String),
      privateKey: _unb64(priv),
    );
  }

  Future<Map<String, dynamic>> _settings(Session conn, String projectId) async {
    final rows = await conn.execute(
      Sql.named('SELECT settings FROM projects WHERE id = @id'),
      parameters: {'id': projectId},
    );
    if (rows.isEmpty) return {};
    final raw = rows.first[0];
    return raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
  }
}

Map<String, dynamic> ingestSettingsFrom(Map<String, dynamic> settings) => _ingest(settings);

bool requireEncryptedFromSettings(Map<String, dynamic> settings) => _requireEncrypted(settings);

Map<String, dynamic> _ingest(Map<String, dynamic> settings) {
  final raw = settings['ingest'];
  return raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};
}

bool _requireEncrypted(Map<String, dynamic> settings) => _ingest(settings)['requireEncrypted'] == true;

String _randomHex(int bytes) {
  final r = Random.secure();
  return List.generate(bytes, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
}

String _b64(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

Uint8List _unb64(String text) {
  final padded = text.padRight(text.length + (4 - text.length % 4) % 4, '=');
  return Uint8List.fromList(base64Url.decode(padded));
}
