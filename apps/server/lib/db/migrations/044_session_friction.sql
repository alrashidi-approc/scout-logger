-- Persist session friction so dashboard reads do not rescan event payloads.
ALTER TABLE app_sessions ADD COLUMN IF NOT EXISTS friction_kinds TEXT[] NOT NULL DEFAULT '{}';
ALTER TABLE app_sessions ADD COLUMN IF NOT EXISTS friction_signals JSONB NOT NULL DEFAULT '[]'::jsonb;
ALTER TABLE app_sessions ADD COLUMN IF NOT EXISTS friction_threshold_ms INT;
ALTER TABLE app_sessions ADD COLUMN IF NOT EXISTS friction_rev INT NOT NULL DEFAULT 0;
ALTER TABLE app_sessions ADD COLUMN IF NOT EXISTS friction_stale BOOLEAN NOT NULL DEFAULT true;

CREATE INDEX IF NOT EXISTS app_sessions_friction_stale
  ON app_sessions (started_at DESC)
  WHERE friction_stale;
