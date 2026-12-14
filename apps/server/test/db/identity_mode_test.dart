@Tags(['db'])
library;

import 'package:postgres/postgres.dart';
import 'package:scout_models/scout_models.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:scout_server/util/identity_mode.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();
  final store = ScoutStore(db);

  Future<void> project(String id, String mode) async {
    await (await db.connect()).execute(
      Sql.named("INSERT INTO projects (id, name, slug, settings) VALUES (@id, @id, @id, @s::jsonb)"),
      parameters: {'id': id, 's': '{"identityMode":"$mode"}'},
    );
  }

  IngestEvent userEvent() => IngestEvent(
        type: 'error',
        timestamp: DateTime.now().toUtc().toIso8601String(),
        payload: {
          'message': 'boom',
          'level': 'error',
          'user': {'id': 'u-pii', 'email': 'alice@example.com', 'name': 'Alice', 'phone': '5551234'},
        },
      );

  test('hashed mode does not store email/phone/name on user_stats', () async {
    await project('id-hash', 'hashed');
    await store.ingestBatch(projectId: 'id-hash', keyId: 'k', enrichment: const {}, events: [userEvent()]);
    final row = (await (await db.connect()).execute("SELECT email, display_name, phone FROM user_stats WHERE project_id = 'id-hash'")).first;
    expect(row[0], isNull);
    expect(row[1], isNull);
    expect(row[2], isNull);
  });

  test('full mode stores identity fields', () async {
    await project('id-full', 'full');
    await store.ingestBatch(projectId: 'id-full', keyId: 'k', enrichment: const {}, events: [userEvent()]);
    final row = (await (await db.connect()).execute("SELECT email FROM user_stats WHERE project_id = 'id-full'")).first;
    expect(row[0], 'alice@example.com');
  });

  test('dry-run lists hashed projects whose user_stats still hold PII', () async {
    await project('id-dry', 'hashed');
    await (await db.connect()).execute(
      "INSERT INTO user_stats (project_id, user_id, first_seen_at, last_seen_at, email) VALUES ('id-dry', 'u1', now(), now(), 'old@example.com')",
    );
    final report = await identityPiiDryRun(db);
    expect(report, contains('id-dry'));
    final still = (await (await db.connect()).execute("SELECT email FROM user_stats WHERE project_id = 'id-dry'")).first[0];
    expect(still, 'old@example.com');
  });

  test('identity PII older than 90 days is nulled', () async {
    await project('id-ret', 'full');
    await (await db.connect()).execute(
      "INSERT INTO user_stats (project_id, user_id, first_seen_at, last_seen_at, email) VALUES ('id-ret', 'u1', now() - interval '100 days', now() - interval '100 days', 'old@example.com')",
    );
    await store.expireIdentityPii();
    final email = (await (await db.connect()).execute("SELECT email FROM user_stats WHERE project_id = 'id-ret'")).first[0];
    expect(email, isNull);
  });
}
