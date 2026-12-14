CREATE INDEX CONCURRENTLY IF NOT EXISTS events_project_network_err
  ON events (project_id, occurred_at DESC)
  WHERE type = 'network' AND status_code >= 400;
