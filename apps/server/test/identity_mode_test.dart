import 'package:scout_server/util/event_search_text.dart';
import 'package:scout_server/util/identity_mode.dart';
import 'package:test/test.dart';

void main() {
  test('identityMode defaults to hashed', () {
    expect(identityModeFromSettings(const {}), 'hashed');
    expect(identityModeFromSettings({'identityMode': 'full'}), 'full');
    expect(identityModeFromSettings({'identityMode': 'off'}), 'off');
  });

  test('search text keeps PII only in full mode', () {
    final payload = {
      'message': 'login',
      'user': {'id': 'u1', 'email': 'alice@example.com', 'name': 'Alice', 'phone': '555'},
    };
    expect(eventSearchText(payload, identityMode: 'hashed'), isNot(contains('alice@example.com')));
    expect(eventSearchText(payload, identityMode: 'full'), contains('alice@example.com'));
    expect(eventSearchText(payload, identityMode: 'off'), isNot(contains('u1')));
  });
}
