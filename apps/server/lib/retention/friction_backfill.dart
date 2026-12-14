import 'dart:async';
import 'dart:io';

import '../store/analytics_store.dart';
import '../store/scout_store.dart';

/// Recomputes stored session friction for rows marked stale.
/// Runs on the live server in small batches so deploy does not wait on it.
class FrictionBackfill {
  FrictionBackfill({required this.analytics, this.store, this.interval = const Duration(seconds: 2)});

  final AnalyticsStore analytics;
  final ScoutStore? store;
  final Duration interval;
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
      final n = store == null
          ? await analytics.backfillSessionFriction()
          : await store!.withJobLock('friction', analytics.backfillSessionFriction) ?? 0;
      if (n == 0) return;
      stdout.writeln('friction: recomputed $n sessions');
    } catch (e, st) {
      stderr.writeln('friction backfill: $e\n$st');
    } finally {
      _running = false;
    }
  }
}
