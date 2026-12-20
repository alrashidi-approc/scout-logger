-- T1: smart detector engine. Shadow patterns only; no alerts.
-- Rollback: DROP TABLE IF EXISTS project_screens, project_capabilities, project_patterns,
--   problem_feedback, pattern_session_hits;
-- ALTER TABLE detected_problems DROP COLUMN IF EXISTS pattern_id, ... (episode columns)

CREATE TABLE IF NOT EXISTS pattern_session_hits (
  project_id   TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  pattern_id   TEXT NOT NULL,
  session_id   TEXT NOT NULL,
  hit_key      TEXT NOT NULL,
  occurred_at  TIMESTAMPTZ NOT NULL,
  received_at  TIMESTAMPTZ NOT NULL,
  payload      JSONB NOT NULL DEFAULT '{}'::jsonb,
  PRIMARY KEY (project_id, pattern_id, session_id, hit_key)
);

CREATE INDEX IF NOT EXISTS pattern_session_hits_project_received
  ON pattern_session_hits (project_id, received_at);

ALTER TABLE detected_problems
  ADD COLUMN IF NOT EXISTS pattern_id TEXT,
  ADD COLUMN IF NOT EXISTS pattern_ver INT,
  ADD COLUMN IF NOT EXISTS def_hash TEXT,
  ADD COLUMN IF NOT EXISTS origin TEXT,
  ADD COLUMN IF NOT EXISTS dedupe_key TEXT,
  ADD COLUMN IF NOT EXISTS first_detected_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS last_detected_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS resolved_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS runs INT NOT NULL DEFAULT 1,
  ADD COLUMN IF NOT EXISTS clear_runs INT NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS learning BOOLEAN NOT NULL DEFAULT FALSE,
  ADD COLUMN IF NOT EXISTS suppressed_by TEXT;

CREATE UNIQUE INDEX IF NOT EXISTS detected_problems_open_episode
  ON detected_problems (project_id, pattern_id, dedupe_key)
  WHERE status = 'open' AND pattern_id IS NOT NULL AND resolved_at IS NULL;

CREATE TABLE IF NOT EXISTS problem_feedback (
  id          TEXT PRIMARY KEY,
  project_id  TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  problem_id  TEXT NOT NULL REFERENCES detected_problems(id) ON DELETE CASCADE,
  pattern_id  TEXT NOT NULL,
  pattern_ver INT NOT NULL,
  label       TEXT NOT NULL,
  reason      TEXT,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS project_patterns (
  project_id  TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  pattern_id  TEXT NOT NULL,
  version     INT NOT NULL,
  status      TEXT NOT NULL,
  origin      TEXT NOT NULL,
  definition  JSONB NOT NULL,
  stats       JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (project_id, pattern_id)
);

CREATE TABLE IF NOT EXISTS project_capabilities (
  project_id   TEXT PRIMARY KEY REFERENCES projects(id) ON DELETE CASCADE,
  caps         JSONB NOT NULL DEFAULT '{}'::jsonb,
  computed_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS project_screens (
  project_id      TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  canonical_key   TEXT NOT NULL,
  display_name    TEXT NOT NULL,
  sources         TEXT[] NOT NULL DEFAULT '{}',
  first_seen      TIMESTAMPTZ NOT NULL DEFAULT now(),
  last_seen       TIMESTAMPTZ NOT NULL DEFAULT now(),
  events          INT NOT NULL DEFAULT 0,
  sessions        INT NOT NULL DEFAULT 0,
  alias_of        TEXT,
  alias_confirmed BOOLEAN NOT NULL DEFAULT FALSE,
  PRIMARY KEY (project_id, canonical_key)
);
