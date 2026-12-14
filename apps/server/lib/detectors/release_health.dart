import 'detector.dart';
import 'stats.dart';

class ReleaseHealth {
  const ReleaseHealth({
    required this.release,
    required this.firstSeen,
    required this.sessions,
    required this.crashedSessions,
    required this.installs,
    required this.crashedInstalls,
  });

  final String release;
  final DateTime firstSeen;
  final int sessions;
  final int crashedSessions;
  final int installs;
  final int crashedInstalls;

  double get crashFreeSessions => sessions == 0 ? 1 : 1 - crashedSessions / sessions;
  double get crashFreeInstalls => installs == 0 ? 1 : 1 - crashedInstalls / installs;
}

List<Detection> detectReleaseHealth(List<ReleaseHealth> releases, {required DateTime now, int minSessions = 300}) {
  if (releases.length < 2) return const [];
  final ordered = [...releases]..sort((a, b) => b.firstSeen.compareTo(a.firstSeen));
  final current = ordered.first;
  if (current.sessions < minSessions) return const [];
  final age = now.difference(current.firstSeen);
  ReleaseHealth? previous;
  for (final r in ordered.skip(1)) {
    if (r.sessions >= minSessions && now.difference(r.firstSeen) >= age) {
      previous = r;
      break;
    }
  }
  previous ??= ordered.skip(1).where((r) => r.sessions >= minSessions).firstOrNull;
  if (previous == null) return const [];

  final sessionWorse = current.crashFreeSessions + 0.02 < previous.crashFreeSessions &&
      twoProportionP(
            successA: current.sessions - current.crashedSessions,
            nA: current.sessions,
            successB: previous.sessions - previous.crashedSessions,
            nB: previous.sessions,
          ) <
          0.05;
  final installWorse = current.installs >= 50 &&
      current.crashFreeInstalls + 0.02 < previous.crashFreeInstalls &&
      twoProportionP(
            successA: current.installs - current.crashedInstalls,
            nA: current.installs,
            successB: previous.installs - previous.crashedInstalls,
            nB: previous.installs,
          ) <
          0.05;
  if (!sessionWorse && !installWorse) return const [];
  return [
    Detection(
      detector: 'release_health',
      fingerprint: 'release:${current.release}',
      title: 'Release ${current.release} crash-free dropped',
      severity: current.crashFreeSessions < 0.9 ? 'high' : 'medium',
      windowStart: current.firstSeen,
      windowEnd: now,
      payload: {
        'release': current.release,
        'previous': previous.release,
        'crashFreeSessions': current.crashFreeSessions,
        'crashFreeInstalls': current.crashFreeInstalls,
        'previousCrashFreeSessions': previous.crashFreeSessions,
        'sessions': current.sessions,
      },
    ),
  ];
}
