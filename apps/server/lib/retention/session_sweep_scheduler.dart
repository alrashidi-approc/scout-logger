import 'dart:async';
import 'dart:io';

import '../store/scout_store.dart';

/// Closes idle app sessions off the ingest path.
class SessionSweepScheduler {
  SessionSweepScheduler({required this.store, this.interval = const Duration(seconds: 60)});

  final ScoutStore store;
  final Duration interval;
  Timer? _timer;

  void start() {
    _timer ??= Timer.periodic(interval, (_) => run());
    unawaited(run());
  }

  void stop() => _timer?.cancel();

  Future<void> run() async {
    try {
      await store.withJobLock('session-sweep', () => store.closeStaleSessions());
    } catch (e, st) {
      stderr.writeln('session sweep: $e\n$st');
    }
  }
}
