-- S3-6: distinct actors per issue for impact-weighted priority.
CREATE TABLE IF NOT EXISTS issue_actors (
  issue_id      TEXT NOT NULL REFERENCES issues(id) ON DELETE CASCADE,
  actor_hash    TEXT NOT NULL,
  first_seen_at TIMESTAMPTZ NOT NULL,
  PRIMARY KEY (issue_id, actor_hash)
);

CREATE INDEX IF NOT EXISTS issue_actors_first_seen
  ON issue_actors (issue_id, first_seen_at);
