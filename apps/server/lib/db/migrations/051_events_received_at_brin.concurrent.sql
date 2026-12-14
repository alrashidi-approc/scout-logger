CREATE INDEX CONCURRENTLY IF NOT EXISTS events_received_at_brin
  ON events USING brin (received_at);
