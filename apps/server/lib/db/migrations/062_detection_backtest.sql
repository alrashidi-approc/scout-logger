-- S4-2: labelled incidents and backtest runs.
-- Rollback: DROP TABLE IF EXISTS detection_runs, incident_labels;

CREATE TABLE IF NOT EXISTS incident_labels (
  id         TEXT PRIMARY KEY,
  project_id TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  kind       TEXT NOT NULL,
  started_at TIMESTAMPTZ NOT NULL,
  ended_at   TIMESTAMPTZ NOT NULL,
  note       TEXT,
  UNIQUE (project_id, kind, started_at)
);

CREATE TABLE IF NOT EXISTS detection_runs (
  id                 TEXT PRIMARY KEY,
  project_id         TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  started_at         TIMESTAMPTZ NOT NULL DEFAULT now(),
  precision          DOUBLE PRECISION NOT NULL,
  recall             DOUBLE PRECISION NOT NULL,
  time_to_detect_ms  INT NOT NULL DEFAULT 0,
  report             JSONB NOT NULL DEFAULT '{}'::jsonb
);

CREATE INDEX IF NOT EXISTS detection_runs_project_started
  ON detection_runs (project_id, started_at DESC);
