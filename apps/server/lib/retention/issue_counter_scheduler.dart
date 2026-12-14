import 'dart:async';
import 'dart:io';

import '../store/scout_store.dart';

/// Merges ingest rollup deltas into `issues` counters.
class IssueCounterScheduler {
  IssueCounterScheduler({required this.store, this.interval = const Duration(seconds: 30)});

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
      await store.withJobLock('issue-counters', store.mergeIssueCounters);
    } catch (e, st) {
      stderr.writeln('issue counters: $e\n$st');
    }
  }
}
