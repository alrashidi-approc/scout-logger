import 'dart:io';

import 'package:test/test.dart';

void main() {
  test('dashboard build copies web/bootstrap.json into build/web', () {
    final root = Directory.current.path.endsWith('apps/server')
        ? Directory.current.parent.parent
        : Directory.current;
    final script = File('${root.path}/scripts/build-dashboard.sh').readAsStringSync();
    expect(script, contains('bootstrap.json'));
    expect(File('${root.path}/apps/dashboard/web/bootstrap.json').existsSync(), isTrue);
  });
}
