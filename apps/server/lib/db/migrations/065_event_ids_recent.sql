-- Dedupe guard for partitioned ingest: retries reuse the same client/server event id.
-- Checked with INSERT … ON CONFLICT DO NOTHING RETURNING before writing events.
CREATE TABLE IF NOT EXISTS event_ids_recent (
  id TEXT PRIMARY KEY,
  received_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS event_ids_recent_received_at_idx ON event_ids_recent (received_at);
