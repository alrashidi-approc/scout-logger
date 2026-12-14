-- S2-5: minute/hour rollups keyed by receive time, plus device-time hour for display.
-- Rollback: DROP TABLE IF EXISTS issue_actors, facet_values_day, rollup_route_hour,
--   rollup_issue_hour, rollup_project_hour, rollup_project_minute;

CREATE TABLE IF NOT EXISTS rollup_project_minute (
  project_id       TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  receive_minute   TIMESTAMPTZ NOT NULL,
  device_hour      TIMESTAMPTZ NOT NULL,
  country          TEXT NOT NULL DEFAULT '',
  events           INT NOT NULL DEFAULT 0,
  errors           INT NOT NULL DEFAULT 0,
  crashes          INT NOT NULL DEFAULT 0,
  network_total    INT NOT NULL DEFAULT 0,
  network_success  INT NOT NULL DEFAULT 0,
  network_error    INT NOT NULL DEFAULT 0,
  net_critical     INT NOT NULL DEFAULT 0,
  net_user         INT NOT NULL DEFAULT 0,
  net_auth         INT NOT NULL DEFAULT 0,
  net_success      INT NOT NULL DEFAULT 0,
  net_unknown      INT NOT NULL DEFAULT 0,
  sessions         INT NOT NULL DEFAULT 0,
  PRIMARY KEY (project_id, receive_minute, device_hour, country)
);

CREATE TABLE IF NOT EXISTS rollup_project_hour (
  project_id       TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  receive_hour     TIMESTAMPTZ NOT NULL,
  device_hour      TIMESTAMPTZ NOT NULL,
  country          TEXT NOT NULL DEFAULT '',
  events           INT NOT NULL DEFAULT 0,
  errors           INT NOT NULL DEFAULT 0,
  crashes          INT NOT NULL DEFAULT 0,
  network_total    INT NOT NULL DEFAULT 0,
  network_success  INT NOT NULL DEFAULT 0,
  network_error    INT NOT NULL DEFAULT 0,
  net_critical     INT NOT NULL DEFAULT 0,
  net_user         INT NOT NULL DEFAULT 0,
  net_auth         INT NOT NULL DEFAULT 0,
  net_success      INT NOT NULL DEFAULT 0,
  net_unknown      INT NOT NULL DEFAULT 0,
  sessions         INT NOT NULL DEFAULT 0,
  PRIMARY KEY (project_id, receive_hour, device_hour, country)
);

CREATE TABLE IF NOT EXISTS rollup_issue_hour (
  project_id    TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  issue_id      TEXT NOT NULL REFERENCES issues(id) ON DELETE CASCADE,
  receive_hour  TIMESTAMPTZ NOT NULL,
  device_hour   TIMESTAMPTZ NOT NULL,
  events        INT NOT NULL DEFAULT 0,
  errors        INT NOT NULL DEFAULT 0,
  crashes       INT NOT NULL DEFAULT 0,
  PRIMARY KEY (issue_id, receive_hour, device_hour)
);

CREATE TABLE IF NOT EXISTS rollup_route_hour (
  project_id        TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  receive_hour      TIMESTAMPTZ NOT NULL,
  device_hour       TIMESTAMPTZ NOT NULL,
  route             TEXT NOT NULL,
  calls             INT NOT NULL DEFAULT 0,
  errors            INT NOT NULL DEFAULT 0,
  lat_lt100         INT NOT NULL DEFAULT 0,
  lat_lt300         INT NOT NULL DEFAULT 0,
  lat_lt1000        INT NOT NULL DEFAULT 0,
  lat_lt3000        INT NOT NULL DEFAULT 0,
  lat_gte3000       INT NOT NULL DEFAULT 0,
  duration_sum_ms   INT NOT NULL DEFAULT 0,
  duration_count    INT NOT NULL DEFAULT 0,
  PRIMARY KEY (project_id, receive_hour, device_hour, route)
);

CREATE TABLE IF NOT EXISTS facet_values_day (
  project_id  TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  date        DATE NOT NULL,
  facet       TEXT NOT NULL,
  value       TEXT NOT NULL,
  PRIMARY KEY (project_id, date, facet, value)
);

CREATE TABLE IF NOT EXISTS issue_actors (
  issue_id       TEXT NOT NULL REFERENCES issues(id) ON DELETE CASCADE,
  actor_hash     TEXT NOT NULL,
  first_seen_at  TIMESTAMPTZ NOT NULL,
  PRIMARY KEY (issue_id, actor_hash)
);
