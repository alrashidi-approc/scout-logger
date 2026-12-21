import 'package:scout_server/util/ingest_envelope.dart';
import 'package:test/test.dart';

void main() {
  test('envelope round trip recovers the batch json', () async {
    final key = await generateIngestKeyPair('ik_test');
    final envelope = await sealIngestEnvelope(
      plaintext: '{"events":[{"type":"log"}]}',
      kid: key.kid,
      serverPublicKey: key.publicKey,
      projectId: 'proj-a',
    );
    final clear = await openIngestEnvelope(envelope: envelope, key: key, projectId: 'proj-a');
    expect(clear, '{"events":[{"type":"log"}]}');
  });

  test('envelope rejects another project id', () async {
    final key = await generateIngestKeyPair('ik_test');
    final envelope = await sealIngestEnvelope(
      plaintext: '{"events":[]}',
      kid: key.kid,
      serverPublicKey: key.publicKey,
      projectId: 'proj-a',
    );
    expect(
      () => openIngestEnvelope(envelope: envelope, key: key, projectId: 'proj-b'),
      throwsA(isA<IngestEnvelopeException>()),
    );
  });

  test('envelope rejects a flipped ciphertext byte', () async {
    final key = await generateIngestKeyPair('ik_test');
    final envelope = await sealIngestEnvelope(
      plaintext: '{"events":[]}',
      kid: key.kid,
      serverPublicKey: key.publicKey,
      projectId: 'proj-a',
    );
    final raw = envelope['ciphertext'] as String;
    envelope['ciphertext'] = '${raw.substring(0, raw.length - 1)}${raw.endsWith('A') ? 'B' : 'A'}';
    expect(
      () => openIngestEnvelope(envelope: envelope, key: key, projectId: 'proj-a'),
      throwsA(isA<IngestEnvelopeException>()),
    );
  });

  test('envelope rejects a stale timestamp', () async {
    final key = await generateIngestKeyPair('ik_test');
    final envelope = await sealIngestEnvelope(
      plaintext: '{"events":[]}',
      kid: key.kid,
      serverPublicKey: key.publicKey,
      projectId: 'proj-a',
      now: DateTime.now().toUtc().subtract(const Duration(hours: 25)),
    );
    expect(
      () => openIngestEnvelope(envelope: envelope, key: key, projectId: 'proj-a'),
      throwsA(isA<IngestEnvelopeException>()),
    );
  });
}
