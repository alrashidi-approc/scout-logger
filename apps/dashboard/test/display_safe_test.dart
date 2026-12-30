import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/utils/display_safe.dart';
import 'package:scout_dashboard/utils/id_mask.dart';

void main() {
  test('safeText hides securityPassword and keeps passenger', () {
    final out = safeText(
      'GET https://x.test/login?securityPassword=SECRET_VALUE_1&passenger=1 failed',
    );
    expect(out, isNot(contains('SECRET_VALUE_1')));
    expect(out, contains('passenger=1'));
    expect(out, contains('[hidden]'));
  });

  test('maskIdentifiers catches hex 16/20/32', () {
    expect(maskIdentifiers('path/${'a' * 16}/x'), contains('{token}'));
    expect(maskIdentifiers('path/${'ab' * 10}/x'), contains('{token}'));
    expect(maskIdentifiers('path/${'a' * 32}/x'), contains('{token}'));
  });

  test('dedupes repeated URLs and caps length', () {
    const u = 'https://x.test/a?token=SECRET_VALUE_1';
    final out = safeText('$u boom $u', maxLen: 80);
    expect(out.split('https://').length - 1, lessThanOrEqualTo(1));
    expect(out.length, lessThanOrEqualTo(81));
    expect(out, isNot(contains('SECRET_VALUE_1')));
  });

  test('hides civilId and userId query values', () {
    final out = safeText(
        'https://x.test/outbox?civilId=SYNTH_CIVIL_1&userId=SYNTH_USER_1&ok=1');
    expect(out, isNot(contains('SYNTH_CIVIL_1')));
    expect(out, isNot(contains('SYNTH_USER_1')));
    expect(out, contains('ok=1'));
  });

  test('hides abbreviated personal-identifier query values', () {
    final out = safeText(
      'https://x.test/outbox?securityUsrId=TEST_USER&emp_no=E1&page=2&requestId=r1',
    );
    expect(out, isNot(contains('TEST_USER')));
    expect(out, isNot(contains('E1')));
    expect(out, contains('page=2'));
    expect(out, contains('requestId=r1'));
  });
}
