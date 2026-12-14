import 'package:scout_models/scout_models.dart';
import 'package:test/test.dart';

void main() {
  test('aggregate is a known ingest type', () {
    expect(isKnownEventType('aggregate'), isTrue);
  });
}
