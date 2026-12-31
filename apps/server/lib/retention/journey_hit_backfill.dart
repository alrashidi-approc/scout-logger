import 'dart:async';
import 'dart:io';

import '../store/analytics_store.dart';
import '../store/scout_store.dart';

/// Evaluates journey patterns off the dashboard request path.
class JourneyHitBackfill {
  JourneyHitBackfill({required this.analytics, this.store, this.interval = const Duration(seconds: 5)});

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
          ? await analytics.backfillJourneyHits()
          : await store!.withJobLock('journey-hits', analytics.backfillJourneyHits) ?? 0;
      if (n == 0) return;
      stdout.writeln('journey: evaluated $n sessions');
    } catch (e, st) {
      stderr.writeln('journey hit backfill: $e\n$st');
    } finally {
      _running = false;
    }
  }
}
