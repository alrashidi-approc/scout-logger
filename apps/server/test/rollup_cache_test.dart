import 'package:crypto/crypto.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'package:scout_server/middleware/rollup_cache.dart';

void main() {
  test('rollup GET responses carry ETag and 30s cache, then 304', () async {
    final handler = rollupCacheMiddleware()((_) => Response.ok(
          '{"ok":true,"stats":{"events":3}}',
          headers: {'content-type': 'application/json'},
        ));
    final first = await handler(Request('GET', Uri.parse('http://localhost/api/projects/p/stats')));
    expect(first.statusCode, 200);
    expect(first.headers['cache-control'], 'private, max-age=30');
    final etag = first.headers['etag'];
    expect(etag, isNotNull);
    expect(etag, '"${sha1.convert('{"ok":true,"stats":{"events":3}}'.codeUnits)}"');

    final second = await handler(Request(
      'GET',
      Uri.parse('http://localhost/api/projects/p/stats'),
      headers: {'if-none-match': etag!},
    ));
    expect(second.statusCode, 304);
    expect(await second.readAsString(), isEmpty);
  });

  test('non-rollup routes are not cached', () async {
    final handler = rollupCacheMiddleware()((_) => Response.ok('{"ok":true}'));
    final res = await handler(Request('GET', Uri.parse('http://localhost/api/projects/p/issues')));
    expect(res.headers['etag'], isNull);
    expect(res.headers['cache-control'], isNull);
  });
}
