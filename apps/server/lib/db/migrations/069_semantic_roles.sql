-- T3: semantic roles + shared library. Shapes only; no origin project data.
-- Rollback: DROP TABLE IF EXISTS shared_pattern_trials, shared_patterns, project_roles;

CREATE TABLE IF NOT EXISTS project_roles (
  project_id  TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  kind        TEXT NOT NULL CHECK (kind IN ('screen', 'endpoint')),
  key         TEXT NOT NULL,
  role        TEXT NOT NULL,
  source      TEXT NOT NULL CHECK (source IN ('heuristic', 'owner')),
  confidence  DOUBLE PRECISION NOT NULL DEFAULT 0,
  confirmed   BOOLEAN NOT NULL DEFAULT FALSE,
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (project_id, kind, key)
);

CREATE TABLE IF NOT EXISTS shared_patterns (
  id                    TEXT PRIMARY KEY,
  version               INT NOT NULL,
  shape                 JSONB NOT NULL,
  origin_project_count  INT NOT NULL DEFAULT 1,
  status                TEXT NOT NULL CHECK (status IN ('candidate', 'trial', 'promoted', 'demoted')),
  created_at            TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS shared_pattern_trials (
  shared_id    TEXT NOT NULL REFERENCES shared_patterns(id) ON DELETE CASCADE,
  project_id   TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  status       TEXT NOT NULL,
  precision    DOUBLE PRECISION,
  labeled      INT NOT NULL DEFAULT 0,
  eligible_at  TIMESTAMPTZ,
  stats        JSONB NOT NULL DEFAULT '{}'::jsonb,
  PRIMARY KEY (shared_id, project_id)
);
