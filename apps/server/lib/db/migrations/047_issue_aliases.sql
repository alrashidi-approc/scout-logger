CREATE TABLE IF NOT EXISTS issue_aliases (
  project_id       TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  old_fingerprint  TEXT NOT NULL,
  issue_id         TEXT NOT NULL REFERENCES issues(id) ON DELETE CASCADE,
  PRIMARY KEY (project_id, old_fingerprint)
);

CREATE INDEX IF NOT EXISTS issue_aliases_issue ON issue_aliases (issue_id);
