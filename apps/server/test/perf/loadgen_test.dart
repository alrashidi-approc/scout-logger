import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

Directory repoRoot() {
  final cwd = Directory.current;
  return cwd.path.endsWith('apps/server') ? cwd.parent.parent : cwd;
}

Future<ProcessResult> loadgen(List<String> args) {
  return Process.run(
    'dart',
    ['run', 'bin/loadgen.dart', ...args],
    workingDirectory: repoRoot().path.endsWith('scout-logger')
        ? '${repoRoot().path}/apps/server'
        : Directory.current.path,
  );
}

void main() {
  test('dry-run mix is 70/20/10 across two projects and KW/EG', () async {
    final result = await loadgen(['--dry-run', '--events', '1000', '--seed', '1']);
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    final report = jsonDecode(result.stdout as String) as Map<String, dynamic>;
    expect(report['events'], 1000);
    expect(report['projects'], 2);
    final mix = Map<String, dynamic>.from(report['mix'] as Map);
    expect(mix['network'], 700);
    expect(mix['session'], 200);
    expect(mix['error'], 100);
    final countries = Map<String, dynamic>.from(report['countries'] as Map);
    expect(countries.keys, containsAll(['KW', 'EG']));
    expect(report['hotIssues'], greaterThanOrEqualTo(3));
    final bytes = report['payloadBytes'] as Map;
    expect(bytes['p50'], greaterThan(400));
  });

  test('rate flags map 1x/10x/100x to events per second', () async {
    for (final entry in {'1': 0.5, '10': 5.0, '100': 50.0}.entries) {
      final result = await loadgen(['--dry-run', '--events', '20', '--rate', entry.key]);
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      final report = jsonDecode(result.stdout as String) as Map<String, dynamic>;
      expect(report['eventsPerSec'], entry.value);
      expect(report['rate'], int.parse(entry.key));
    }
  });

  test('percentile helper is exposed on dry-run stats', () async {
    final result = await loadgen(['--percentiles', '1,2,3,4,5,6,7,8,9,10']);
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    final report = jsonDecode(result.stdout as String) as Map<String, dynamic>;
    expect(report['p50'], 5);
    expect(report['p95'], 10);
    expect(report['p99'], 10);
  });

  test('perf README and dev-local loadgen hook exist', () {
    final root = repoRoot();
    final readme = File('${root.path}/apps/server/test/perf/README.md').readAsStringSync();
    expect(readme, contains('1×'));
    expect(readme, contains('10×'));
    expect(readme, contains('docs/perf'));
    final dev = File('${root.path}/scripts/dev-local.sh').readAsStringSync();
    expect(dev, contains('loadgen'));
    expect(File('${root.path}/apps/server/bin/loadgen.dart').existsSync(), isTrue);
  });
}
