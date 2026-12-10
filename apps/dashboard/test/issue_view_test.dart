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
}
