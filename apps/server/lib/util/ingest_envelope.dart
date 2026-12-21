import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

const ingestEnvelopeAlg = 'X25519-AES256GCM';
const _wrapInfo = 'scout-ingest-v1-wrap';

final _x25519 = X25519();
final _aes = AesGcm.with256bits();
final _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);

class IngestEnvelopeException implements Exception {
  IngestEnvelopeException(this.message);
  final String message;
  @override
  String toString() => message;
}

class IngestKeyPair {
  IngestKeyPair({required this.kid, required this.publicKey, required this.privateKey});

  final String kid;
  final Uint8List publicKey;
  final Uint8List privateKey;
}

Future<IngestKeyPair> generateIngestKeyPair(String kid) async {
  final pair = await _x25519.newKeyPair();
  final pub = await pair.extractPublicKey();
  final priv = await pair.extractPrivateKeyBytes();
  return IngestKeyPair(
    kid: kid,
    publicKey: Uint8List.fromList(pub.bytes),
    privateKey: Uint8List.fromList(priv),
  );
}

List<int> ingestAad({required String kid, required String projectId, required String ts}) =>
    utf8.encode('scout-ingest-v1|$kid|$projectId|$ts');

/// Builds an envelope. Used by tests; the phone SDK uses the same steps.
Future<Map<String, dynamic>> sealIngestEnvelope({
  required String plaintext,
  required String kid,
  required List<int> serverPublicKey,
  required String projectId,
  DateTime? now,
}) async {
  final ts = (now ?? DateTime.now().toUtc()).toIso8601String();
  final aad = ingestAad(kid: kid, projectId: projectId, ts: ts);
  final contentKey = await _aes.newSecretKey();
  final nonce = _aes.newNonce();
  final box = await _aes.encrypt(
    utf8.encode(plaintext),
    secretKey: contentKey,
    nonce: nonce,
    aad: aad,
  );

  final ephemeral = await _x25519.newKeyPair();
  final epk = await ephemeral.extractPublicKey();
  final shared = await _x25519.sharedSecretKey(
    keyPair: ephemeral,
    remotePublicKey: SimplePublicKey(serverPublicKey, type: KeyPairType.x25519),
  );
  final wrapKey = await _hkdf.deriveKey(
    secretKey: shared,
    nonce: const [],
    info: utf8.encode(_wrapInfo),
  );
  final wrapNonce = _aes.newNonce();
  final sealed = await _aes.encrypt(
    await contentKey.extractBytes(),
    secretKey: wrapKey,
    nonce: wrapNonce,
    aad: aad,
  );

  return {
    'v': 1,
    'kid': kid,
    'alg': ingestEnvelopeAlg,
    'ts': ts,
    'epk': _b64(epk.bytes),
    'nonce': _b64(nonce),
    'sealedKey': _b64([...wrapNonce, ...sealed.cipherText, ...sealed.mac.bytes]),
    'ciphertext': _b64([...box.cipherText, ...box.mac.bytes]),
  };
}

Future<String> openIngestEnvelope({
  required Map<String, dynamic> envelope,
  required IngestKeyPair key,
  required String projectId,
  DateTime? now,
}) async {
  if (envelope['v'] != 1 || envelope['alg'] != ingestEnvelopeAlg) {
    throw IngestEnvelopeException('ingest_decrypt_failed');
  }
  final kid = envelope['kid']?.toString() ?? '';
  final ts = envelope['ts']?.toString() ?? '';
  if (kid != key.kid || ts.isEmpty) throw IngestEnvelopeException('ingest_decrypt_failed');

  final at = DateTime.tryParse(ts)?.toUtc();
  final clock = (now ?? DateTime.now().toUtc());
  if (at == null ||
      clock.difference(at) > const Duration(hours: 24) ||
      at.difference(clock) > const Duration(minutes: 5)) {
    throw IngestEnvelopeException('ingest_decrypt_failed');
  }

  try {
    final aad = ingestAad(kid: kid, projectId: projectId, ts: ts);
    final epk = _unb64(envelope['epk']);
    final nonce = _unb64(envelope['nonce']);
    final sealed = _unb64(envelope['sealedKey']);
    final ciphertext = _unb64(envelope['ciphertext']);
    if (epk.length != 32 || nonce.length != 12 || sealed.length < 12 + 16 || ciphertext.length < 16) {
      throw IngestEnvelopeException('ingest_decrypt_failed');
    }

    final serverPair = await _x25519.newKeyPairFromSeed(key.privateKey);
    final shared = await _x25519.sharedSecretKey(
      keyPair: serverPair,
      remotePublicKey: SimplePublicKey(epk, type: KeyPairType.x25519),
    );
    final wrapKey = await _hkdf.deriveKey(
      secretKey: shared,
      nonce: const [],
      info: utf8.encode(_wrapInfo),
    );
    final wrapNonce = sealed.sublist(0, 12);
    final wrapped = sealed.sublist(12);
    final contentKeyBytes = await _aes.decrypt(
      SecretBox(
        wrapped.sublist(0, wrapped.length - 16),
        nonce: wrapNonce,
        mac: Mac(wrapped.sublist(wrapped.length - 16)),
      ),
      secretKey: wrapKey,
      aad: aad,
    );
    final clear = await _aes.decrypt(
      SecretBox(
        ciphertext.sublist(0, ciphertext.length - 16),
        nonce: nonce,
        mac: Mac(ciphertext.sublist(ciphertext.length - 16)),
      ),
      secretKey: SecretKey(contentKeyBytes),
      aad: aad,
    );
    return utf8.decode(clear);
  } on IngestEnvelopeException {
    rethrow;
  } catch (_) {
    throw IngestEnvelopeException('ingest_decrypt_failed');
  }
}

bool looksLikeIngestEnvelope(Object? decoded) {
  if (decoded is! Map) return false;
  return decoded.containsKey('v') && decoded.containsKey('kid') && decoded.containsKey('ciphertext');
}

String _b64(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

Uint8List _unb64(Object? raw) {
  final text = raw?.toString() ?? '';
  if (text.isEmpty) throw IngestEnvelopeException('ingest_decrypt_failed');
  final padded = text.padRight(text.length + (4 - text.length % 4) % 4, '=');
  return Uint8List.fromList(base64Url.decode(padded));
}
