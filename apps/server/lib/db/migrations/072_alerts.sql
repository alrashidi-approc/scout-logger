-- Smart Detector alerting. Additive only. Default project mode is preview (no send).
-- Rollback:
--   DROP TABLE IF EXISTS alert_deliveries, alert_events, alert_incidents;

CREATE TABLE IF NOT EXISTS alert_incidents (
  id                   TEXT PRIMARY KEY,
  project_id           TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  fingerprint          TEXT NOT NULL,
  status               TEXT NOT NULL DEFAULT 'open',
  severity             TEXT NOT NULL DEFAULT 'medium',
  title                TEXT NOT NULL,
  opened_at            TIMESTAMPTZ NOT NULL DEFAULT now(),
  last_seen_at         TIMESTAMPTZ NOT NULL DEFAULT now(),
  resolved_at          TIMESTAMPTZ,
  last_alert_severity  TEXT,
  last_alert_at        TIMESTAMPTZ,
  alert_count          INT NOT NULL DEFAULT 0,
  payload              JSONB NOT NULL DEFAULT '{}'::jsonb
);

CREATE UNIQUE INDEX IF NOT EXISTS alert_incidents_open_fingerprint
  ON alert_incidents (project_id, fingerprint)
  WHERE status = 'open';

CREATE INDEX IF NOT EXISTS alert_incidents_project_seen
  ON alert_incidents (project_id, last_seen_at DESC);

CREATE TABLE IF NOT EXISTS alert_events (
  id              TEXT PRIMARY KEY,
  project_id      TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  incident_id     TEXT REFERENCES alert_incidents(id) ON DELETE SET NULL,
  problem_id      TEXT,
  pattern_id      TEXT,
  pattern_ver     INT,
  kind            TEXT NOT NULL,
  decision        TEXT NOT NULL,
  suppress_reason TEXT,
  severity        TEXT,
  payload         JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS alert_events_project_created
  ON alert_events (project_id, created_at DESC);

CREATE INDEX IF NOT EXISTS alert_events_incident
  ON alert_events (incident_id, created_at DESC);

CREATE TABLE IF NOT EXISTS alert_deliveries (
  alert_event_id TEXT NOT NULL REFERENCES alert_events(id) ON DELETE CASCADE,
  channel        TEXT NOT NULL,
  status         TEXT NOT NULL,
  error_message  TEXT,
  created_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS alert_deliveries_event
  ON alert_deliveries (alert_event_id, created_at DESC);
