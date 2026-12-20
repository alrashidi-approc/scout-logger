import 'dart:convert';
import 'dart:io';

import 'package:scout_server/patterns/pattern_catalog.dart';
import 'package:test/test.dart';

import 'replay_fixture.dart';

void main() {
  final patterns = {for (final p in loadStarterPatterns(dir: Directory('patterns'))) p.id: p};
  for (final id in patterns.keys) {
    final dir = Directory('test/patterns/fixtures/$id');
    test('$id has ≥2 hit and ≥2 miss fixtures', () {
      expect(dir.existsSync(), isTrue);
      final files = dir.listSync().whereType<File>().map((f) => f.uri.pathSegments.last).toList();
      expect(files.where((n) => n.startsWith('hit-')).length, greaterThanOrEqualTo(2));
      expect(files.where((n) => n.startsWith('miss-')).length, greaterThanOrEqualTo(2));
    });
    if (!dir.existsSync()) continue;
    for (final file in dir.listSync().whereType<File>()) {
      if (!file.path.endsWith('.json')) continue;
      test('$id ${file.uri.pathSegments.last}', () {
        final fx = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
        final hit = replayFixture(patterns[id]!, fx);
        expect(hit, fx['wantHit'] == true);
      });
    }
  }
}
