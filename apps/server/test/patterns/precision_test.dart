import 'package:scout_server/patterns/precision.dart';
import 'package:test/test.dart';

void main() {
  test('not_actionable counts as a miss', () {
    expect(patternPrecision(useful: 8, notUseful: 1, notActionable: 1, duplicate: 5), closeTo(0.8, 0.001));
  });

  test('duplicates are excluded from precision', () {
    expect(patternPrecision(useful: 8, notUseful: 2, notActionable: 0, duplicate: 20), closeTo(0.8, 0.001));
  });

  test('eligible requires precision, labels, and 14 days on the same version', () {
    expect(
      patternEligible(precision: 0.8, labeled: 10, daysOnVersion: 14),
      isTrue,
    );
    expect(
      patternEligible(precision: 0.79, labeled: 10, daysOnVersion: 14),
      isFalse,
    );
    expect(
      patternEligible(precision: 0.9, labeled: 9, daysOnVersion: 30),
      isFalse,
    );
    expect(
      patternEligible(precision: 0.9, labeled: 12, daysOnVersion: 13),
      isFalse,
    );
  });

  test('promotion requires 3 eligible projects, not 2', () {
    expect(sharedPromote(eligibleProjects: 2), isFalse);
    expect(sharedPromote(eligibleProjects: 3), isTrue);
  });

  test('demotion when precision drops below 0.6 on 2 projects', () {
    expect(sharedDemote(projectPrecisions: [0.9, 0.5]), isFalse);
    expect(sharedDemote(projectPrecisions: [0.5, 0.4, 0.9]), isTrue);
  });
}
