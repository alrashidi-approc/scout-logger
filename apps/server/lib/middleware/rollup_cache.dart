import 'package:crypto/crypto.dart';
import 'package:shelf/shelf.dart';

const _rollupPaths = {'/stats', '/overview', '/dashboard', '/facets', '/geo'};

bool isRollupPath(String path) {
  final p = path.startsWith('/') ? path : '/$path';
  return _rollupPaths.any((suffix) => p.endsWith(suffix));
}

Middleware rollupCacheMiddleware() => (Handler inner) {
      return (Request request) async {
        final response = await inner(request);
        if (request.method != 'GET' || response.statusCode != 200 || !isRollupPath(request.requestedUri.path)) {
          return response;
        }
        final body = await response.readAsString();
        final etag = '"${sha1.convert(body.codeUnits)}"';
        final headers = {
          ...response.headers,
          'etag': etag,
          'cache-control': 'private, max-age=30',
        };
        if (request.headers['if-none-match'] == etag) {
          return Response(304, headers: headers);
        }
        return Response.ok(body, headers: headers);
      };
    };
