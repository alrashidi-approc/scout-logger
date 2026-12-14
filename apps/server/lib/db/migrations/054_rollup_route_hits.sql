-- S2-6: method / success / expected on route rollups so API hits can leave raw events.
-- Rollback: ALTER TABLE rollup_route_hour DROP COLUMN IF EXISTS method, DROP COLUMN IF EXISTS success, DROP COLUMN IF EXISTS expected;

ALTER TABLE rollup_route_hour ADD COLUMN IF NOT EXISTS method TEXT NOT NULL DEFAULT '';
ALTER TABLE rollup_route_hour ADD COLUMN IF NOT EXISTS success INT NOT NULL DEFAULT 0;
ALTER TABLE rollup_route_hour ADD COLUMN IF NOT EXISTS expected INT NOT NULL DEFAULT 0;

ALTER TABLE rollup_route_hour DROP CONSTRAINT IF EXISTS rollup_route_hour_pkey;
ALTER TABLE rollup_route_hour ADD PRIMARY KEY (project_id, receive_hour, device_hour, method, route);

CREATE INDEX IF NOT EXISTS rollup_project_hour_device_idx
  ON rollup_project_hour (project_id, device_hour);
CREATE INDEX IF NOT EXISTS rollup_project_minute_receive_idx
  ON rollup_project_minute (project_id, receive_minute);
CREATE INDEX IF NOT EXISTS rollup_issue_hour_device_idx
  ON rollup_issue_hour (project_id, device_hour);
CREATE INDEX IF NOT EXISTS rollup_route_hour_device_idx
  ON rollup_route_hour (project_id, device_hour);
