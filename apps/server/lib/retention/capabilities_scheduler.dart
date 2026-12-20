import 'dart:async';
import 'dart:io';

import '../patterns/capabilities.dart';
import '../store/scout_store.dart';

/// Daily project capability sample for the shadow pattern engine.
class CapabilitiesScheduler {
  CapabilitiesScheduler({required this.store, this.interval = const Duration(hours: 24)});

  final ScoutStore store;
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
      await store.withJobLock('pattern-capabilities', () => CapabilitiesJob(store.db).runAll());
    } catch (e, st) {
      stderr.writeln('pattern capabilities: $e\n$st');
    } finally {
      _running = false;
    }
  }
}
