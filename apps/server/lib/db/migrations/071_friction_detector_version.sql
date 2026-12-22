-- Recompute stored friction when detector rules change.
-- Rollback: ALTER TABLE app_sessions DROP COLUMN IF EXISTS friction_detector_version;

ALTER TABLE app_sessions
  ADD COLUMN IF NOT EXISTS friction_detector_version INT NOT NULL DEFAULT 1;
