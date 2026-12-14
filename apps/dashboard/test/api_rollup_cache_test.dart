import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:scout_dashboard/services/rollup_get_cache.dart';

void main() {
  test('stats reuse the cached body on 304', () async {
    final cache = RollupGetCache();
    final first = http.Response('{"ok":true,"stats":{"events":9}}', 200, headers: {'etag': '"abc"'});
    expect(cache.remember('/stats', first).body, contains('events'));
    final second = cache.reuse('/stats', http.Response('', 304, headers: {'etag': '"abc"'}));
    expect(second?.body, contains('"events":9'));
    expect(cache.headersFor('/stats')['if-none-match'], '"abc"');
  });
}
