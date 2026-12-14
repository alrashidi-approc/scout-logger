import 'package:scout_server/util/scrubber.dart';
import 'package:test/test.dart';

void main() {
  test('masks email phone national ids cards jwt bearer and secret keys', () {
    expect(scrubSecrets('contact me at ali@example.com please'), isNot(contains('ali@example.com')));
    expect(scrubSecrets('call +20 100 123 4567 now'), isNot(contains('100 123 4567')));
    expect(scrubSecrets('الرقم القومي 29801011234567 جاهز'), isNot(contains('29801011234567')));
    expect(scrubSecrets('civil id 123456789012 done'), isNot(contains('123456789012')));
    expect(scrubSecrets('card 4111111111111111 ok'), isNot(contains('4111111111111111')));
    expect(
      scrubSecrets('Authorization: Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.aaa.bbb'),
      isNot(contains('eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9')),
    );
    expect(scrubSecrets('{"password":"hunter2","token":"abc","secret":"xyz","ok":1}'), isNot(contains('hunter2')));
    expect(scrubSecrets('{"password":"hunter2","ok":1}'), contains('"ok"'));
  });

  test('failed bodies are truncated and masked; success bodies drop by default', () {
    final failed = applyNetworkBodyPolicy({
      'network': {
        'statusCode': 500,
        'hasResponse': true,
        'response': {'body': '{"email":"a@b.co","note":"${'x' * 3000}"}'},
      },
    });
    final body = ((failed['network'] as Map)['response'] as Map)['body'] as String;
    expect(body.length, lessThanOrEqualTo(2048));
    expect(body, isNot(contains('a@b.co')));
    expect((failed['network'] as Map)['bodyMasked'], isTrue);

    final success = applyNetworkBodyPolicy({
      'network': {
        'statusCode': 200,
        'hasResponse': true,
        'response': {'body': '{"ok":true}'},
      },
    });
    expect(((success['network'] as Map)['response'] as Map)['body'], isNull);
  });
}
