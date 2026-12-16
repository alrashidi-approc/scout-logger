import 'package:scout_server/util/redact_stored.dart';
import 'package:scout_server/util/redaction.dart';
import 'package:test/test.dart';

void main() {
  test('redactStoredValue redacts jsonb payload and is idempotent on v>=1', () {
    final first = redactStoredValue(
      {
        'network': {'url': 'https://x.test?securityPassword=SECRET_VALUE_1'},
        'message': 'x',
      },
      kind: 'jsonb',
    );
    expect(first, isNotNull);
    expect(first!.value.toString(), isNot(contains('SECRET_VALUE_1')));
    expect((first.value as Map)['redaction'], isA<Map>());

    final second = redactStoredValue(first.value, kind: 'jsonb');
    expect(second, isNull);
  });

  test('redactStoredValue redacts text URLs', () {
    final out = redactStoredValue(
      'https://x.test?token=SECRET_VALUE_1&passenger=1',
      kind: 'text',
    );
    expect(out, isNotNull);
    expect(out!.value, isNot(contains('SECRET_VALUE_1')));
    expect(out.value, contains('passenger=1'));
    expect(out.value, contains(kRedacted));
  });

  test('parseRedactStoredArgs requires project; apply flag', () {
    final d = parseRedactStoredArgs(['--project', 'p1']);
    expect(d.projectId, 'p1');
    expect(d.apply, isFalse);

    final a = parseRedactStoredArgs([
      '--project=p2',
      '--apply',
      '--confirm-backup=/tmp/x.dump',
      '--sleep-ms=10',
    ]);
    expect(a.projectId, 'p2');
    expect(a.apply, isTrue);
    expect(a.confirmBackup, '/tmp/x.dump');
    expect(a.sleepMs, 10);
  });
}
