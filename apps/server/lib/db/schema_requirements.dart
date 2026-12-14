import 'dart:io';

import 'package:postgres/postgres.dart';

import 'scout_db.dart';

const frictionMigration = '044';

const _frictionColumns = [
  'friction_kinds',
  'friction_signals',
  'friction_threshold_ms',
  'friction_rev',
  'friction_stale',
];

class PendingMigrationException implements Exception {
  PendingMigrationException(this.migration);

  final String migration;

  @override
  String toString() => 'pending_migration';
}

class SchemaRequirements {
  SchemaRequirements({
    required this.schemaVersion,
    required this.pendingMigrations,
    required this.frictionReady,
    required this.networkColsReady,
  });

  final int schemaVersion;
  final List<String> pendingMigrations;
  final bool frictionReady;
  final bool networkColsReady;

  Map<String, dynamic> toJson() => {
        'schemaVersion': schemaVersion,
        'pendingMigrations': pendingMigrations,
      };

  static Future<SchemaRequirements> load(ScoutDb db, {Directory? dir}) async {
    final conn = await db.connect();
    final version = (await conn.execute('SELECT COALESCE(MAX(version), 0)::int FROM schema_migrations')).first[0] as int;
    final applied = {
      for (final r in await conn.execute('SELECT version FROM schema_migrations')) r[0] as int,
    };
    final pending = <String>[];
    dir ??= _migrationsDirectory();
    if (dir != null) {
      final files = dir.listSync().whereType<File>().where((f) => f.path.endsWith('.sql')).toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      for (final file in files) {
        final name = file.uri.pathSegments.last;
        final match = RegExp(r'^(\d+)').firstMatch(name);
        if (match == null) continue;
        if (!applied.contains(int.parse(match.group(1)!))) pending.add(name);
      }
    }
    final cols = await conn.execute(
      Sql.named('''
        SELECT column_name FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'app_sessions' AND column_name = ANY(@cols)
      '''),
      parameters: {'cols': _frictionColumns},
    );
    final have = {for (final r in cols) r[0] as String};
    final net = await conn.execute('''
      SELECT column_name FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'events'
        AND column_name IN ('status_code', 'content_type', 'route')
    ''');
    final netHave = {for (final r in net) r[0] as String};
    return SchemaRequirements(
      schemaVersion: version,
      pendingMigrations: pending,
      frictionReady: _frictionColumns.every(have.contains),
      networkColsReady: netHave.containsAll({'status_code', 'content_type', 'route'}),
    );
  }
}

Directory? _migrationsDirectory() {
  for (final path in ['lib/db/migrations', '/app/lib/db/migrations']) {
    final dir = Directory(path);
    if (dir.existsSync()) return dir;
  }
  return null;
}
