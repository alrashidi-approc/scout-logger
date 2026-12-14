-- Event search now reads events.search_text (events_search_text_trgm).
-- Rollback DDL is in docs/db-ops.md (recreate 026 CONCURRENTLY).
DROP INDEX CONCURRENTLY IF EXISTS events_search_trgm;
