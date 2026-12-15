# Database operations

Postgres 16 runs in the `db` compose service. Tuned settings live in `infra/postgres/postgresql.conf`. RAM-relative buffers are written by `scripts/pg-tune.sh` into `infra/postgres/runtime.conf` (`shared_buffers` ≈ 25% RAM, `effective_cache_size` ≈ 60% RAM).

## Settings

| Knob | Value |
|---|---|
| `shared_preload_libraries` | `pg_stat_statements` |
| `track_io_timing` | `on` |
| `log_min_duration_statement` | `500ms` |
| `work_mem` | `16MB` |
| `maintenance_work_mem` | `512MB` |
| `max_wal_size` | `4GB` |
| `wal_compression` | `on` |
| `autovacuum_naptime` | `15s` |
| `autovacuum_vacuum_cost_limit` | `2000` |

`CREATE EXTENSION pg_stat_statements` is migration `049`. The library must be preloaded **before** that migration; deploy already restarts `db` before `/app/migrate`.

Check with:

```bash
bash scripts/compose.sh exec -T db psql -U scout -d scout -f - < scripts/db-health-check.sql
```

Section `02` lists the settings. Section `05` counts connections. Section `06` lists indexes with `idx_scan`. Section `16` lists the heaviest statements. Section `17` reports read-query time share and mean ingest insert time.

S2-11 (async ingest queue, PgBouncer, read replica) stays off until one of these fires: ingest p95 > 300 ms at peak in `docs/perf/*100x.md`, connections > 60 in section `05`, or dashboard/read queries > 30% of DB time in section `17`.

After 14 days of `pg_stat_user_indexes`, indexes with `idx_scan = 0` are drop candidates. Confirm the query still has another index, then drop CONCURRENTLY. S2-4 already dropped the duplicate events GIN `events_search_trgm`; event search uses `events_search_text_trgm` on the 1 KB `search_text` document (message, ids, route). `received_at` copies `created_at` and has BRIN `events_received_at_brin`.

## Backups

`scripts/backup-db.sh` writes `pg_dump -Fc` under `BACKUP_DIR` (default `/var/lib/scout-logger/backups`), keeps 7 daily and 4 weekly dumps, and copies off-box when `BACKUP_DEST` is set (rsync path, or an rclone remote such as `r2:scout-backups`).

`scripts/restore-db-test.sh` restores the newest dump into `scout_restore_test`, checks `schema_migrations`, then drops that database. The live `scout` database is left alone.

systemd timers: `scout-backup.timer` (02:15 daily) and `scout-restore-test.timer` (03:30 on the 1st). Installed by `scripts/server-bootstrap.sh`.

WAL archiving (pgBackRest / WAL-G) is phase 2.

Manual Mac pull remains `./scripts/pull-db.sh`.

## Watchdog

`scripts/watchdog-scout.sh` probes `/health`. After repeated failure it restarts **only** `server` when `pg_isready` succeeds. Full `compose down && up -d` runs only when Postgres itself is down.

## Rollback

Remove the `db` `command:` / config volume mounts in `docker-compose.yaml` and restart the stack. Tuned GUCs revert to image defaults. Drop the extension with `DROP EXTENSION pg_stat_statements;` if needed. Disable `scout-backup.timer` / `scout-restore-test.timer` to stop dumps.

S2-4 index rollback (run CONCURRENTLY, outside a transaction):

```sql
CREATE INDEX CONCURRENTLY IF NOT EXISTS events_search_trgm ON events USING gin ((
  COALESCE(message, '') || E'\x1f' ||
  COALESCE(user_id, '') || E'\x1f' ||
  COALESCE(session_id, '') || E'\x1f' ||
  COALESCE(install_id, '') || E'\x1f' ||
  COALESCE(payload->'network'->>'url', '') || E'\x1f' ||
  COALESCE(payload->'network'->>'traceId', '') || E'\x1f' ||
  COALESCE(COALESCE(NULLIF(payload->'device'->>'deviceName', ''), NULLIF(payload->'device'->>'deviceModel', ''), NULLIF(payload->'device'->>'model', '')), '') || E'\x1f' ||
  COALESCE(payload->'user'->>'email', '') || E'\x1f' ||
  COALESCE(payload->'user'->>'name', '') || E'\x1f' ||
  COALESCE(left(payload->>'stack', 2000), '') || E'\x1f' ||
  COALESCE(left(payload->>'stackTrace', 2000), '')
) gin_trgm_ops);
DROP INDEX CONCURRENTLY IF EXISTS events_received_at_brin;
ALTER TABLE events DROP COLUMN IF EXISTS received_at;
```

S2-10 vacuum settings roll back with:

```sql
ALTER TABLE issues RESET (autovacuum_vacuum_scale_factor, autovacuum_analyze_scale_factor, fillfactor);
ALTER TABLE app_sessions RESET (autovacuum_vacuum_scale_factor, autovacuum_analyze_scale_factor, fillfactor);
ALTER TABLE daily_stats RESET (autovacuum_vacuum_scale_factor, autovacuum_analyze_scale_factor, fillfactor);
ALTER TABLE releases RESET (autovacuum_vacuum_scale_factor, autovacuum_analyze_scale_factor, fillfactor);
ALTER TABLE user_stats RESET (autovacuum_vacuum_scale_factor, autovacuum_analyze_scale_factor, fillfactor);
```

S2-9 partitions roll back with `dart run bin/migrate_events_to_partitions.dart --rollback` (heap `events_legacy` is swapped back). Drop leftover partition tables after that:

```sql
DROP TABLE IF EXISTS event_details_p;
DROP TABLE IF EXISTS events_p;
DROP TABLE IF EXISTS events_partition_state;
```

S2-8 payload split: since migration 056, `events.payload` holds only a **summary** and
`event_details` is the **only** copy of full payloads (stacks, bodies, etc.).
Do **not** drop `event_details`. Rollback options:

1. Keep `PAYLOAD_SPLIT=true` (reads join `event_details`) — preferred.
2. Restore the database from a **pre-056** backup.

Setting `PAYLOAD_SPLIT=false` after 056 makes reads show summaries only; it does not
restore full payloads onto `events.payload`.

S2-7 ingest rolls back with `INGEST_V2=false`. Drop the dirty table after that:

```sql
DROP TABLE IF EXISTS session_dirty;
ALTER TABLE issues DROP COLUMN IF EXISTS rollup_events_applied;
```

S2-6 reads roll back with `ROLLUP_READS=false` (raw-event scans). Route-hit columns:

```sql
ALTER TABLE rollup_route_hour DROP CONSTRAINT IF EXISTS rollup_route_hour_pkey;
ALTER TABLE rollup_route_hour ADD PRIMARY KEY (project_id, receive_hour, device_hour, route);
ALTER TABLE rollup_route_hour DROP COLUMN IF EXISTS method;
ALTER TABLE rollup_route_hour DROP COLUMN IF EXISTS success;
ALTER TABLE rollup_route_hour DROP COLUMN IF EXISTS expected;
```

S2-5 rollup rollback (turn `ROLLUP_READS` off first):

```sql
DROP TABLE IF EXISTS issue_actors;
DROP TABLE IF EXISTS facet_values_day;
DROP TABLE IF EXISTS rollup_route_hour;
DROP TABLE IF EXISTS rollup_issue_hour;
DROP TABLE IF EXISTS rollup_project_hour;
DROP TABLE IF EXISTS rollup_project_minute;
```

Rebuild from retained events: `dart run bin/backfill_rollups.dart --dry-run` then without `--dry-run`.
```
