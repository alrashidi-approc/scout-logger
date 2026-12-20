import 'dart:async';
import 'dart:io';

import '../scan/onboarding_scan.dart';
import '../store/scout_store.dart';

class OnboardingScanScheduler {
  OnboardingScanScheduler({
    required this.store,
    this.interval = const Duration(minutes: 1),
    this.scanHourStart = 1,
    this.scanHourEnd = 6,
  });

  final ScoutStore store;
  final Duration interval;
  final int scanHourStart;
  final int scanHourEnd;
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
      await store.withJobLock(
        'onboarding-scan',
        () => OnboardingScanJob(
          store.db,
          patternsEnabled: true,
          scanHourStart: scanHourStart,
          scanHourEnd: scanHourEnd,
        ).runDue(),
      );
    } catch (e, st) {
      stderr.writeln('onboarding scan: $e\n$st');
    } finally {
      _running = false;
    }
  }
}
