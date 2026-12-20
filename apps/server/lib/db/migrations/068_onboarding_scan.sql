-- T2: onboarding scan. Aggregates only; never mutates events/issues/rollups.
-- Rollback: DROP TABLE IF EXISTS noise_suggestions, error_clusters, pattern_baselines,
--   onboarding_reports, onboarding_scans, project_flows;
-- ALTER TABLE incident_labels DROP COLUMN IF EXISTS source, confirmed, metric;

CREATE TABLE IF NOT EXISTS project_flows (
  project_id          TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  flow_id             TEXT NOT NULL,
  path                TEXT[] NOT NULL,
  support             DOUBLE PRECISION NOT NULL,
  sessions            INT NOT NULL,
  completion_screens  TEXT[] NOT NULL DEFAULT '{}',
  computed_at         TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (project_id, flow_id)
);

CREATE TABLE IF NOT EXISTS onboarding_scans (
  id          TEXT PRIMARY KEY,
  project_id  TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  status      TEXT NOT NULL,
  window_from TIMESTAMPTZ NOT NULL,
  window_to   TIMESTAMPTZ NOT NULL,
  cursor      JSONB NOT NULL DEFAULT '{}'::jsonb,
  progress    DOUBLE PRECISION NOT NULL DEFAULT 0,
  stats       JSONB NOT NULL DEFAULT '{}'::jsonb,
  error       TEXT,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS onboarding_scans_project_created
  ON onboarding_scans (project_id, created_at DESC);

CREATE TABLE IF NOT EXISTS onboarding_reports (
  scan_id     TEXT PRIMARY KEY REFERENCES onboarding_scans(id) ON DELETE CASCADE,
  project_id  TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  report      JSONB NOT NULL,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS pattern_baselines (
  project_id  TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  metric      TEXT NOT NULL,
  group_key   TEXT NOT NULL,
  how_slot    SMALLINT NOT NULL,
  median      DOUBLE PRECISION NOT NULL,
  mad         DOUBLE PRECISION NOT NULL,
  n           INT NOT NULL,
  computed_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (project_id, metric, group_key, how_slot)
);

CREATE TABLE IF NOT EXISTS error_clusters (
  project_id  TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  scan_key    TEXT NOT NULL,
  issue_ids   TEXT[] NOT NULL,
  sessions    INT NOT NULL DEFAULT 0,
  events      INT NOT NULL DEFAULT 0,
  first_seen  TIMESTAMPTZ,
  last_seen   TIMESTAMPTZ,
  PRIMARY KEY (project_id, scan_key)
);

CREATE TABLE IF NOT EXISTS noise_suggestions (
  project_id  TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  token       TEXT NOT NULL,
  stats       JSONB NOT NULL DEFAULT '{}'::jsonb,
  status      TEXT NOT NULL DEFAULT 'suggested',
  PRIMARY KEY (project_id, token)
);

ALTER TABLE incident_labels
  ADD COLUMN IF NOT EXISTS source TEXT NOT NULL DEFAULT 'manual',
  ADD COLUMN IF NOT EXISTS confirmed BOOLEAN NOT NULL DEFAULT TRUE,
  ADD COLUMN IF NOT EXISTS metric TEXT;
