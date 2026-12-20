import 'dart:async';
import 'dart:io';

import '../patterns/shared_library.dart';
import '../store/scout_store.dart';

class SharedLibraryScheduler {
  SharedLibraryScheduler({required this.store, this.interval = const Duration(minutes: 5)});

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
      if (!(await store.db.ensureSchema()).rolesReady) return;
      await store.withJobLock('shared-library', () => SharedLibraryJob(store.db).runAll());
    } catch (e, st) {
      stderr.writeln('shared library: $e\n$st');
    } finally {
      _running = false;
    }
  }
}
