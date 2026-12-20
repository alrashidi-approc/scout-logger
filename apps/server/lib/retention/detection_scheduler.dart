import 'dart:async';
import 'dart:io';

import '../detectors/runner.dart';
import '../store/scout_store.dart';

/// Shadow detectors. Writes `detected_problems` and never sends alerts.
class DetectionScheduler {
  DetectionScheduler({required this.store, this.interval = const Duration(minutes: 5), this.patternsEnabled = false});

  final ScoutStore store;
  final Duration interval;
  final bool patternsEnabled;
  Timer? _timer;
  var _running = false;

  void start() {
    _timer ??= Timer.periodic(interval, (_) => run());
    unawaited(run());
  }

  void stop() => _timer?.cancel();

  Future<void> run() async {
    if (_running) return;
    _running = true;
    try {
      await store.withJobLock('detection-shadow', () => DetectionRunner(store.db, patternsEnabled: patternsEnabled).runAll());
    } catch (e, st) {
      stderr.writeln('detection shadow error: $e\n$st');
    } finally {
      _running = false;
    }
  }
}
