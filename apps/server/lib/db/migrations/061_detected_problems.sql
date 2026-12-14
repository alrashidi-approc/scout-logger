-- S4-1: shadow detections. Nothing in this table is sent until later alerting.
-- Rollback: DROP TABLE IF EXISTS detected_problems;

CREATE TABLE IF NOT EXISTS detected_problems (
  id           TEXT PRIMARY KEY,
  project_id   TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  detector     TEXT NOT NULL,
  fingerprint  TEXT NOT NULL,
  title        TEXT NOT NULL,
  severity     TEXT NOT NULL DEFAULT 'medium',
  status       TEXT NOT NULL DEFAULT 'open',
  label        TEXT,
  shadow       BOOLEAN NOT NULL DEFAULT TRUE,
  window_start TIMESTAMPTZ,
  window_end   TIMESTAMPTZ,
  payload      JSONB NOT NULL DEFAULT '{}'::jsonb,
  detected_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (project_id, detector, fingerprint)
);

CREATE INDEX IF NOT EXISTS detected_problems_project_detected
  ON detected_problems (project_id, detected_at DESC);
