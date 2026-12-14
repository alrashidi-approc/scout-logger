-- Query stats for db-health-check 16. Needs shared_preload_libraries=pg_stat_statements
-- (docker-compose.yaml / infra/postgres/postgresql.conf) and a Postgres restart.
CREATE EXTENSION IF NOT EXISTS pg_stat_statements;
