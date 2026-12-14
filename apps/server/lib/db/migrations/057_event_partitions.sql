-- S2-9: daily RANGE partitions for events + event_details.
-- Dual-write to events_p until bin/migrate_events_to_partitions.dart swaps names.
-- Rollback: swap names back (legacy heap stays dual-written until drop).

ALTER TABLE events DROP CONSTRAINT IF EXISTS events_issue_id_fkey;

CREATE TABLE IF NOT EXISTS events_p (
  id            TEXT NOT NULL,
  project_id    TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  issue_id      TEXT,
  type          TEXT NOT NULL,
  occurred_at   TIMESTAMPTZ NOT NULL,
  user_id       TEXT,
  session_id    TEXT,
  release       TEXT,
  environment   TEXT,
  platform      TEXT,
  app_version   TEXT,
  country       TEXT,
  region        TEXT,
  city          TEXT,
  message       TEXT,
  payload       JSONB NOT NULL DEFAULT '{}'::jsonb,
  enrichment    JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  install_id    TEXT,
  search_text   TEXT,
  status_code   SMALLINT,
  content_type  TEXT,
  route         TEXT,
  received_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  level         TEXT,
  category      TEXT,
  failure_kind  TEXT,
  is_error      BOOLEAN NOT NULL DEFAULT false,
  is_success    BOOLEAN NOT NULL DEFAULT false,
  is_heartbeat  BOOLEAN NOT NULL DEFAULT false,
  PRIMARY KEY (id, received_at)
) PARTITION BY RANGE (received_at);

CREATE TABLE IF NOT EXISTS events_default PARTITION OF events_p DEFAULT;

CREATE INDEX IF NOT EXISTS events_p_id ON events_p (id);
CREATE INDEX IF NOT EXISTS events_p_issue ON events_p (issue_id, occurred_at DESC);
CREATE INDEX IF NOT EXISTS events_p_project_country ON events_p (project_id, country, occurred_at DESC);
CREATE INDEX IF NOT EXISTS events_p_project_error ON events_p (project_id, occurred_at DESC) WHERE is_error;
CREATE INDEX IF NOT EXISTS events_p_project_install ON events_p (project_id, install_id) WHERE install_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS events_p_project_install_time ON events_p (project_id, install_id, occurred_at DESC)
  WHERE install_id IS NOT NULL AND NOT is_heartbeat;
CREATE INDEX IF NOT EXISTS events_p_project_network_err ON events_p (project_id, occurred_at DESC)
  WHERE type = 'network' AND status_code >= 400;
CREATE INDEX IF NOT EXISTS events_p_project_session ON events_p (project_id, session_id, occurred_at DESC);
CREATE INDEX IF NOT EXISTS events_p_project_success ON events_p (project_id, occurred_at DESC) WHERE is_success;
CREATE INDEX IF NOT EXISTS events_p_project_time ON events_p (project_id, occurred_at DESC);
CREATE INDEX IF NOT EXISTS events_p_project_time_nohb ON events_p (project_id, occurred_at DESC) WHERE NOT is_heartbeat;
CREATE INDEX IF NOT EXISTS events_p_project_type ON events_p (project_id, type, occurred_at DESC);
CREATE INDEX IF NOT EXISTS events_p_project_user_time_nohb ON events_p (project_id, user_id, occurred_at DESC)
  WHERE user_id IS NOT NULL AND NOT is_heartbeat;
CREATE INDEX IF NOT EXISTS events_p_received_at_brin ON events_p USING brin (received_at);
CREATE INDEX IF NOT EXISTS events_p_search_text_trgm ON events_p USING gin (search_text gin_trgm_ops);
CREATE INDEX IF NOT EXISTS events_p_user ON events_p (project_id, user_id, occurred_at DESC);

DROP TRIGGER IF EXISTS events_sync_outcome ON events_p;
CREATE TRIGGER events_sync_outcome
  BEFORE INSERT OR UPDATE OF payload, type ON events_p
  FOR EACH ROW EXECUTE FUNCTION events_sync_outcome();

CREATE TABLE IF NOT EXISTS event_details_p (
  event_id    TEXT NOT NULL,
  received_at TIMESTAMPTZ NOT NULL,
  payload     JSONB NOT NULL,
  enrichment  JSONB,
  PRIMARY KEY (event_id, received_at)
) PARTITION BY RANGE (received_at);

CREATE TABLE IF NOT EXISTS event_details_default PARTITION OF event_details_p DEFAULT;

CREATE INDEX IF NOT EXISTS event_details_p_received_at ON event_details_p (received_at);

DROP TRIGGER IF EXISTS event_details_sync_outcome ON event_details_p;
CREATE TRIGGER event_details_sync_outcome
  AFTER INSERT OR UPDATE OF payload ON event_details_p
  FOR EACH ROW EXECUTE FUNCTION event_details_sync_outcome();

CREATE TABLE IF NOT EXISTS events_partition_state (
  id          INT PRIMARY KEY DEFAULT 1 CHECK (id = 1),
  swapped_at  TIMESTAMPTZ
);
INSERT INTO events_partition_state (id) VALUES (1) ON CONFLICT DO NOTHING;
