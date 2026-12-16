-- Funnel reads a stored route trail instead of scanning event payloads.
ALTER TABLE app_sessions
  ADD COLUMN IF NOT EXISTS route_trail text[];

COMMENT ON COLUMN app_sessions.route_trail IS
  'Last ≤50 consecutive routes (consecutive-deduped) for funnel; filled by session rollup job.';
