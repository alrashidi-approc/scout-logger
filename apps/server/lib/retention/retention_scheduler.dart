import 'dart:async';
import 'dart:io';

import '../store/scout_store.dart';
import 'partition_manager.dart';

/// Nightly-style purge of expired raw events. Rollup counters are never deleted.
class RetentionScheduler {
  RetentionScheduler({required this.store, this.interval = const Duration(hours: 6)});

  final ScoutStore store;
  final Duration interval;
  Timer? _timer;

  void start() {
    _timer ??= Timer.periodic(interval, (_) => runRetention());
    unawaited(runRetention());
  }

  void stop() => _timer?.cancel();

  Future<void> runRetention() async {
    try {
      final results = await store.withJobLock('retention', () async {
        if (store.eventsPartitions) {
          final partitions = PartitionManager(store.db);
          await partitions.ensurePartitions();
          await partitions.dropLegacyIfExpired();
        }
        final events = await store.runEventRetentionForAllProjects();
        final tables = await store.purgeOperationalTables();
        return (events: events, tables: tables);
      });
      if (results == null) return;
      final deleted = results.events.values.fold<int>(0, (a, b) => a + b);
      if (deleted > 0) {
        stdout.writeln('retention: deleted $deleted raw events across ${results.events.length} projects');
      }
      if (results.tables > 0) {
        stdout.writeln('retention: deleted ${results.tables} operational rows');
      }
    } catch (e, st) {
      stderr.writeln('retention scheduler error: $e\n$st');
    }
  }
}
