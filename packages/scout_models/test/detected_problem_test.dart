import 'package:scout_models/scout_models.dart';
import 'package:test/test.dart';

void main() {
  test('DetectedProblem round-trips label and shadow flag', () {
    final problem = DetectedProblem.fromJson({
      'id': 'p1',
      'projectId': 'proj',
      'detector': 'error_rate',
      'fingerprint': 'err-1h',
      'title': 'Error rate spike',
      'severity': 'high',
      'status': 'open',
      'shadow': true,
      'label': 'real',
      'detectedAt': '2026-12-14T10:00:00Z',
    });
    expect(problem.shadow, isTrue);
    expect(problem.label, 'real');
    expect(problem.toJson()['title'], 'Error rate spike');
  });
}
