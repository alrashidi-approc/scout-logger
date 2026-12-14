import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Signal chips use a signal icon, not mute', () {
    for (final path in [
      'lib/screens/issues_screen.dart',
      'lib/screens/overview_screen.dart',
    ]) {
      final src = File(path).readAsStringSync();
      expect(src, contains("label: const Text('Signal')"), reason: path);
      expect(src, isNot(contains('Icons.volume_off_outlined')), reason: path);
      expect(src, contains('Icons.graphic_eq'), reason: path);
    }
  });
}
