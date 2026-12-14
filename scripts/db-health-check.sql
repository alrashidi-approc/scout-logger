-- Read-only Scout DB health. Usage:
--   bash scripts/compose.sh exec -T db psql -U scout -d scout -f - < scripts/db-health-check.sql

-- 02 settings
SELECT name, setting, unit
FROM pg_settings
WHERE name IN (
  'shared_buffers',
  'effective_cache_size',
  'work_mem',
  'maintenance_work_mem',
  'max_wal_size',
  'wal_compression',
  'shared_preload_libraries',
  'track_io_timing',
  'log_min_duration_statement',
  'autovacuum_naptime',
  'autovacuum_vacuum_cost_limit'
)
ORDER BY name;

-- 05 connections (S2-11 trigger: > 60)
SELECT count(*)::int AS connections,
       count(*) FILTER (WHERE state = 'active')::int AS active,
       count(*) FILTER (WHERE state = 'idle')::int AS idle,
       count(*) FILTER (WHERE state LIKE 'idle in transaction%')::int AS idle_in_tx
FROM pg_stat_activity
WHERE datname = current_database();

-- 06 indexes (idx_scan=0 after 14 d of stats is a drop candidate)
SELECT s.relname AS table,
       s.indexrelname AS index,
       s.idx_scan,
       pg_size_pretty(pg_relation_size(s.indexrelid)) AS size,
       pg_get_indexdef(s.indexrelid) AS def
FROM pg_stat_user_indexes s
WHERE s.schemaname = 'public'
ORDER BY s.idx_scan ASC, pg_relation_size(s.indexrelid) DESC;

-- 07 dead tuples (S2-10: dead_pct < 10% after a week)
SELECT relname AS table,
       n_live_tup,
       n_dead_tup,
       CASE
         WHEN (n_live_tup + n_dead_tup) = 0 THEN 0
         ELSE round(100.0 * n_dead_tup / (n_live_tup + n_dead_tup), 1)
       END AS dead_pct
FROM pg_stat_user_tables
WHERE schemaname = 'public'
ORDER BY dead_pct DESC, n_dead_tup DESC;

-- 08 events heap row (S2-8: avg < 600 B after payload split)
SELECT round(avg(pg_column_size(e.*))::numeric, 1) AS avg_heap_bytes,
       percentile_cont(0.95) WITHIN GROUP (ORDER BY pg_column_size(e.*)) AS p95_heap_bytes,
       count(*)::int AS rows
FROM events e;

-- 16 top queries
SELECT calls,
       round(total_exec_time::numeric, 1) AS total_ms,
       round(mean_exec_time::numeric, 1) AS mean_ms,
       left(query, 120) AS query
FROM pg_stat_statements
ORDER BY total_exec_time DESC
LIMIT 20;

-- 17 scale triggers (S2-11: ingest p95 > 300 ms is in docs/perf; reads > 30% of DB time)
SELECT
  round((
    COALESCE(sum(total_exec_time) FILTER (
      WHERE query ILIKE 'select%' OR query ILIKE 'with %select%'
    ), 0) / NULLIF(sum(total_exec_time), 0) * 100
  )::numeric, 1) AS read_pct,
  round((
    COALESCE(sum(total_exec_time) FILTER (
      WHERE query ILIKE '%insert into events%'
         OR query ILIKE '%insert into event_details%'
    ), 0) / NULLIF(sum(calls) FILTER (
      WHERE query ILIKE '%insert into events%'
         OR query ILIKE '%insert into event_details%'
    ), 0)
  )::numeric, 1) AS ingest_mean_ms
FROM pg_stat_statements;
