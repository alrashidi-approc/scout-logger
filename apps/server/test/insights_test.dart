import 'package:scout_server/util/insights.dart';
import 'package:test/test.dart';

void main() {
  final now = DateTime.utc(2026, 10, 6, 12);
  ({int priority, List<String> reasons, bool spike, String? noise}) signals({
    String type = 'error',
    String status = 'open',
    int users = 0,
    int events = 10,
    Duration age = const Duration(days: 30),
    Duration sinceLast = Duration.zero,
    List<int> hourly = const [],
    int actors = 2,
    int? actors24h,
    int? actors7d,
    bool sim = false,
    bool auth = false,
    bool deviceLoop = false,
    bool expected = false,
    String? faultClass,
    String? issueRelease,
    ({String name, DateTime since})? release,
  }) =>
      issueSignals(
        type: type,
        status: status,
        affectedUsers: users,
        eventCount: events,
        firstSeenAt: now.subtract(age),
        lastSeenAt: now.subtract(sinceLast),
        hourly: hourly,
        actors: actors,
        actors24h: actors24h,
        actors7d: actors7d,
        simulatorOnly: sim,
        authOnly: auth,
        deviceLoop: deviceLoop,
        expected: expected,
        faultClass: faultClass,
        issueRelease: issueRelease,
        release: release,
        now: now,
      );

  test('spike: last hour >= max(10, 5 x median hourly of the last 7 days)', () {
    expect(signals(hourly: [10]).spike, isTrue);
    expect(signals(hourly: [9]).spike, isFalse);
    final busy = [30, ...List.filled(168, 6)];
    expect(signals(hourly: busy).spike, isTrue);
    expect(signals(hourly: [29, ...List.filled(168, 6)]).spike, isFalse);
    expect(signals(hourly: [50], status: 'ignored').spike, isFalse);
  });

  test('noise reasons, most explanatory first', () {
    expect(signals(sinceLast: const Duration(days: 15)).noise, 'stale');
    expect(signals(sinceLast: const Duration(days: 15), status: 'resolved').noise, isNull);
    expect(signals(sim: true, auth: true).noise, 'simulator_only');
    expect(signals(auth: true).noise, 'auth_class');
    expect(signals(events: 1, age: const Duration(days: 2)).noise, 'single_occurrence');
    expect(signals(events: 1, age: const Duration(hours: 2)).noise, isNull);
    expect(signals(events: 5, users: 1, actors: 1).noise, 'single_user');
    expect(signals(events: 5, users: 2, actors: 1).noise, isNull);
  });

  test('priority adds users, velocity, crash, new release, spike; noise and status lower it', () {
    final rising = [for (var h = 0; h < 24; h++) 2];
    final p = signals(
      type: 'crash',
      users: 25,
      hourly: [12, ...rising],
      age: const Duration(hours: 3),
      issueRelease: '2.1.0',
      release: (name: '2.1.0', since: now.subtract(const Duration(days: 1))),
    );
    expect(p.reasons, ['25 users affected', contains('rising'), 'crash', 'new in 2.1.0', contains('spike')]);
    expect(p.priority, 2 + 2 + 2 + 2 + 3);
    expect(signals(hourly: [1]).priority, 1);
    expect(signals(hourly: [1], sim: true).priority, 0);
    expect(signals(type: 'crash', status: 'resolved', hourly: [1]).priority, 1);
    expect(signals(type: 'crash', status: 'ignored').priority, 0);
  });

  test('impact-weighted priority ranks 600 events / 300 users above 25101 / 20', () {
    final loop = signals(events: 25101, users: 20, actors: 20, actors7d: 20, actors24h: 20, hourly: [40]);
    final wide = signals(events: 600, users: 300, actors: 300, actors7d: 300, actors24h: 300, hourly: [40]);
    expect(wide.priority, greaterThan(loop.priority));
  });

  test('new-in-release uses the issue first_release, not the current project release', () {
    final latest = (name: '1.1.1+136', since: now.subtract(const Duration(days: 1)));
    expect(
      signals(age: const Duration(hours: 3), issueRelease: '1.0.4+134', release: latest).reasons,
      isNot(contains('new in 1.1.1+136')),
    );
    expect(
      signals(age: const Duration(hours: 3), issueRelease: '1.1.1+136', release: latest).reasons,
      contains('new in 1.1.1+136'),
    );
  });

  test('device_loop noise when most events come from a tiny actor share', () {
    expect(signals(events: 1000, users: 100, actors: 100, deviceLoop: true).noise, 'device_loop');
  });

  test('user/auth never above P3; expected is not prioritised', () {
    expect(signals(type: 'crash', users: 200, actors7d: 200, hourly: [50], faultClass: 'user').priority, lessThanOrEqualTo(3));
    expect(signals(type: 'crash', users: 200, actors7d: 200, hourly: [50], faultClass: 'auth').priority, lessThanOrEqualTo(3));
    expect(signals(type: 'crash', users: 200, actors7d: 200, hourly: [50], expected: true).priority, 0);
  });

  group('computeIssueSeverity', () {
    test('high-volume transport stays medium/low, not high', () {
      final s = computeIssueSeverity(
        eventCount: 30000,
        affectedUsers: 800,
        hoursSinceLastSeen: 0,
        isCrash: false,
        issueType: 'network',
        faultKind: 'transport',
      );
      expect(s.severity, isNot('high'));
      expect(s.reasons.join(' '), contains('network transport'));
    });

    test('crash with users stays elevated', () {
      final s = computeIssueSeverity(
        eventCount: 40,
        affectedUsers: 20,
        hoursSinceLastSeen: 0,
        isCrash: true,
        issueType: 'crash',
      );
      expect(s.severity, anyOf('high', 'medium'));
      expect(s.reasons, contains('crash'));
    });

    test('server_error network can still reach high', () {
      final s = computeIssueSeverity(
        eventCount: 30000,
        affectedUsers: 800,
        hoursSinceLastSeen: 0,
        isCrash: false,
        issueType: 'network',
        faultKind: 'server_error',
      );
      expect(s.severity, 'high');
    });
  });
}
