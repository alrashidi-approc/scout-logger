import 'package:scout_server/detectors/release_health.dart';
import 'package:test/test.dart';

void main() {
  test('skips releases under 300 sessions', () {
    final hits = detectReleaseHealth([
      ReleaseHealth(
        release: '1.1.1+136',
        firstSeen: DateTime.utc(2026, 11, 1),
        sessions: 120,
        crashedSessions: 20,
        installs: 80,
        crashedInstalls: 12,
      ),
      ReleaseHealth(
        release: '1.0.4+134',
        firstSeen: DateTime.utc(2026, 10, 1),
        sessions: 400,
        crashedSessions: 20,
        installs: 300,
        crashedInstalls: 10,
      ),
    ], now: DateTime.utc(2026, 11, 8));
    expect(hits, isEmpty);
  });

  test('Egypt 86.8% crash-free flags vs healthier previous release at same age', () {
    final hits = detectReleaseHealth([
      ReleaseHealth(
        release: '1.1.1+136',
        firstSeen: DateTime.utc(2026, 11, 20),
        sessions: 1000,
        crashedSessions: 132,
        installs: 800,
        crashedInstalls: 90,
      ),
      ReleaseHealth(
        release: '1.0.4+134',
        firstSeen: DateTime.utc(2026, 10, 1),
        sessions: 1000,
        crashedSessions: 20,
        installs: 800,
        crashedInstalls: 12,
      ),
    ], now: DateTime.utc(2026, 11, 27));
    expect(hits, isNotEmpty);
    expect(hits.single.detector, 'release_health');
    expect(hits.single.title, contains('1.1.1+136'));
    expect(hits.single.payload['crashFreeSessions'], closeTo(0.868, 0.001));
  });

  test('same crash-free rate does not fire', () {
    final hits = detectReleaseHealth([
      ReleaseHealth(
        release: '2.0.0',
        firstSeen: DateTime.utc(2026, 12, 1),
        sessions: 500,
        crashedSessions: 10,
        installs: 400,
        crashedInstalls: 8,
      ),
      ReleaseHealth(
        release: '1.9.0',
        firstSeen: DateTime.utc(2026, 11, 1),
        sessions: 500,
        crashedSessions: 10,
        installs: 400,
        crashedInstalls: 8,
      ),
    ], now: DateTime.utc(2026, 12, 8));
    expect(hits, isEmpty);
  });
}
