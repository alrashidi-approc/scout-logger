import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/utils/issue_view.dart';

void main() {
  test('crash issues display as fatal, not ERROR', () {
    expect(issueLevel({'type': 'crash', 'level': 'error'}), 'fatal');
    expect(issueLevel({'type': 'crash'}), 'fatal');
  });

  test('error-typed PlatformException stays error', () {
    expect(
      issueLevel({
        'type': 'error',
        'level': 'error',
        'title': 'PlatformException(Error 2003)',
      }),
      'error',
    );
  });

  test('Issues default is Signal (hide noise) unless noise=all', () {
    expect(issuesHideNoiseFromQuery({}), isTrue);
    expect(issuesHideNoiseFromQuery({'noise': 'hide'}), isTrue);
    expect(issuesHideNoiseFromQuery({'noise': 'all'}), isFalse);
  });

  test('EPA-like transport is not INFO while severity is elevated', () {
    expect(
      issueLevel({
        'type': 'network',
        'level': 'info',
        'severity': 'high',
        'title': 'GET /empCardImageM · Transport failure',
      }),
      'error',
    );
    expect(
      issueLevel({
        'type': 'network',
        'level': 'info',
        'faultKind': 'transport',
        'title': 'GET /inbox',
      }),
      'error',
    );
  });
}
