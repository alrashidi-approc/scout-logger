-- S4-5: last release seen on an issue, so detectors can ignore older-release late events.
-- Rollback: ALTER TABLE issues DROP COLUMN IF EXISTS last_release;

ALTER TABLE issues ADD COLUMN IF NOT EXISTS last_release TEXT;
