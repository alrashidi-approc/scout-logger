-- S2-7: friction marks go to session_dirty; issue counters merge from rollups.
-- Rollback: DROP TABLE session_dirty; ALTER TABLE issues DROP COLUMN rollup_events_applied;

CREATE TABLE IF NOT EXISTS session_dirty (
  project_id TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  session_id TEXT NOT NULL,
  PRIMARY KEY (project_id, session_id)
);

ALTER TABLE issues ADD COLUMN IF NOT EXISTS rollup_events_applied INT NOT NULL DEFAULT 0;

UPDATE issues i SET rollup_events_applied = COALESCE((
  SELECT SUM(r.events)::int FROM rollup_issue_hour r WHERE r.issue_id = i.id
), 0);
