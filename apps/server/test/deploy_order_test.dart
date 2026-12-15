import 'dart:io';

import 'package:test/test.dart';

void main() {
  test('deploy dry run prints migrate before the server restart', () async {
    final root = Directory.current.path.endsWith('apps/server')
        ? Directory.current.parent.parent
        : Directory.current;
    final result = await Process.run(
      'bash',
      ['scripts/deploy.sh'],
      workingDirectory: root.path,
      environment: {...Platform.environment, 'DRY_RUN': '1'},
    );
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    final out = '${result.stdout}';
    final backup = out.indexOf('backup-db.sh pre-deploy');
    final migrate = out.indexOf('/app/migrate');
    final restart = out.indexOf('compose.sh up -d');
    expect(backup, greaterThanOrEqualTo(0), reason: out);
    expect(migrate, greaterThan(backup), reason: out);
    expect(restart, greaterThan(migrate), reason: out);
    expect(out.toLowerCase(), contains('abort'));
    expect(out, contains('SKIP_PREDEPLOY_BACKUP'));
  });
}
