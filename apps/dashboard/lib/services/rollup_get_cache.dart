import 'package:http/http.dart' as http;

class RollupGetCache {
  final _entries = <String, ({String etag, String body, DateTime at})>{};

  Map<String, String> headersFor(String key) {
    final hit = _entries[key];
    if (hit == null || DateTime.now().difference(hit.at) > const Duration(seconds: 30)) return const {};
    return {'if-none-match': hit.etag};
  }

  http.Response remember(String key, http.Response res) {
    final etag = res.headers['etag'];
    if (res.statusCode == 200 && etag != null && etag.isNotEmpty) {
      _entries[key] = (etag: etag, body: res.body, at: DateTime.now());
    }
    return res;
  }

  http.Response? reuse(String key, http.Response res) {
    if (res.statusCode != 304) return null;
    final hit = _entries[key];
    if (hit == null) return null;
    return http.Response(hit.body, 200, headers: res.headers);
  }
}
