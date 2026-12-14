import 'package:postgres/postgres.dart';
import 'package:scout_server/db/scout_db.dart';

const kIdentityModes = {'off', 'hashed', 'full'};

String identityModeFromSettings(Map<String, dynamic> settings) {
  final raw = settings['identityMode']?.toString().trim();
  return kIdentityModes.contains(raw) ? raw! : 'hashed';
}

bool identityStoresPii(String mode) => mode == 'full';

Future<String> identityPiiDryRun(ScoutDb db) async {
  final rows = await db.pool.execute('''
    SELECT p.id, COUNT(*)::int
    FROM projects p
    JOIN user_stats u ON u.project_id = p.id
    WHERE COALESCE(p.settings->>'identityMode', 'hashed') <> 'full'
      AND (u.email IS NOT NULL OR u.display_name IS NOT NULL OR u.phone IS NOT NULL)
    GROUP BY p.id
    ORDER BY p.id
  ''');
  if (rows.isEmpty) return 'identity PII dry-run: nothing to null';
  return [
    'identity PII dry-run:',
    for (final r in rows) '${r[0]}: ${r[1]} rows',
  ].join('\n');
}

Future<int> applyIdentityPiiNull(Session conn, String projectId) async {
  final rows = await conn.execute(
    Sql.named('''
      UPDATE user_stats
      SET email = NULL, display_name = NULL, phone = NULL, username = NULL
      WHERE project_id = @pid
        AND (email IS NOT NULL OR display_name IS NOT NULL OR phone IS NOT NULL OR username IS NOT NULL)
    '''),
    parameters: {'pid': projectId},
  );
  return rows.affectedRows;
}
