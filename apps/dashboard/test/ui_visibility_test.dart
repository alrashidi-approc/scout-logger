import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/utils/ui_visibility.dart';

void main() {
  test('defaults hide all catalog keys', () {
    final flags = defaultUiVisibility();
    for (final k in UiVisibilityKeys.all) {
      expect(flags[k], isFalse, reason: k);
    }
  });

  test('uiVisibilityFromSettings merges known keys only', () {
    final flags = uiVisibilityFromSettings({
      'uiVisibility': {
        'show.devicesPage': true,
        'show.unknown': true,
      },
    });
    expect(flags[UiVisibilityKeys.devicesPage], isTrue);
    expect(flags[UiVisibilityKeys.usersPage], isFalse);
    expect(flags.containsKey('show.unknown'), isFalse);
  });
}
