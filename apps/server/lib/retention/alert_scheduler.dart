import 'dart:async';
import 'dart:io';

import '../alerts/alert_runner.dart';
import '../config/server_config.dart';
import '../notifications/notification_dispatcher.dart';
import '../store/notification_store.dart';
import '../store/scout_store.dart';

/// Detector alerts. Runs after shadow detection; default project mode is preview.
class AlertScheduler {
  AlertScheduler({
    required this.store,
    required this.config,
    required this.notifications,
    required this.dispatcher,
    this.interval = const Duration(minutes: 5),
  });

  final ScoutStore store;
  final ServerConfig config;
  final NotificationStore notifications;
  final NotificationDispatcher dispatcher;
  final Duration interval;
  Timer? _timer;
  var _running = false;

  void start() {
    _timer ??= Timer.periodic(interval, (_) => run());
  }

  void stop() => _timer?.cancel();

  Future<void> run() async {
    if (_running) return;
    _running = true;
    try {
      await store.withJobLock(
        'alerts',
        () => AlertRunner(
          store.db,
          config: config,
          notifications: notifications,
          dispatcher: dispatcher,
        ).runAll(),
      );
    } catch (e, st) {
      stderr.writeln('alert scheduler error: $e\n$st');
    } finally {
      _running = false;
    }
  }
}
