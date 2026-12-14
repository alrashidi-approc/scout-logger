import 'dart:convert';

import 'package:scout_models/scout_models.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'package:scout_server/middleware/rate_limit.dart';
import 'package:scout_server/routes/ingest_routes.dart';
import 'package:scout_server/services/geo_enricher.dart';
import 'package:scout_server/store/scout_store.dart';

class _FakeStore implements ScoutStore {
  List<IngestEvent>? ingested;
  Object? throwOnIngest;

  @override
  Future<Map<String, dynamic>?> findProjectByIngestKey(String rawKey) async => {'projectId': 'p', 'keyId': 'k'};

  @override
  Future<Map<String, dynamic>> ingestBatch({
    required String projectId,
    required String keyId,
    required List<IngestEvent> events,
    required Map<String, dynamic> enrichment,
  }) async {
    final err = throwOnIngest;
    if (err != null) throw err;
    ingested = events;
    return {'accepted': events.length, 'configVersion': 1};
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Pg implements Exception {
  _Pg(this.code);
  final String code;
  @override
  String toString() => 'postgres $code';
}

void main() {
  Request post(String body) => Request(
        'POST',
        Uri.parse('http://localhost/v1/events/batch'),
        headers: {'authorization': 'Bearer sk_live_test'},
        body: body,
      );

  test('truncates batches over the cap and still succeeds', () async {
    final store = _FakeStore();
    final events = List.generate(maxBatchEvents + 5, (i) => {'type': 'log', 'payload': {'i': i}});
    final res = await ingestRoutes(store, GeoEnricher(enabled: false))(post(jsonEncode({'events': events})));
    expect(res.statusCode, 202);
    expect(store.ingested, hasLength(maxBatchEvents));
    expect(store.ingested!.last.payload['i'], maxBatchEvents - 1);
  });

  test('returns 413 for oversized body', () async {
    final store = _FakeStore();
    final res = await ingestRoutes(store, GeoEnricher(enabled: false))(post('x' * (10 * 1024 * 1024 + 1)));
    expect(res.statusCode, 413);
    expect(store.ingested, isNull);
  });

  test('per-install soft limit returns 429 with Retry-After', () async {
    final store = _FakeStore();
    final handler = ingestRoutes(
      store,
      GeoEnricher(enabled: false),
      installLimiter: RateLimiter(1, const Duration(minutes: 1)),
    );
    String body(String install) => jsonEncode({
          'events': [
            {
              'type': 'log',
              'payload': {
                'device': {'installId': install},
              },
            }
          ],
        });
    expect((await handler(post(body('a')))).statusCode, 202);
    final blocked = await handler(post(body('a')));
    expect(blocked.statusCode, 429);
    expect(blocked.headers['retry-after'], isNotEmpty);
    expect((await handler(post(body('b')))).statusCode, 202);
  });

  test('lock and timeout ingest failures return 503 with Retry-After', () async {
    for (final code in ['40P01', '55P03', '57014']) {
      final store = _FakeStore()..throwOnIngest = _Pg(code);
      final res = await ingestRoutes(store, GeoEnricher(enabled: false))(
        post(jsonEncode({
          'events': [
            {'type': 'log', 'payload': {}},
          ],
        })),
      );
      expect(res.statusCode, 503, reason: code);
      expect(res.headers['retry-after'], '30', reason: code);
    }
  });

  test('ingest failure returns 503 with Retry-After', () async {
    final store = _FakeStore()..throwOnIngest = StateError('lock');
    final res = await ingestRoutes(store, GeoEnricher(enabled: false))(
      post(jsonEncode({
        'events': [
          {'type': 'log', 'payload': {}},
        ],
      })),
    );
    expect(res.statusCode, 503);
    expect(res.headers['retry-after'], '30');
  });
}
