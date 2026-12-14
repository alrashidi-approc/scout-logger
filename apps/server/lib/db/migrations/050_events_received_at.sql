-- Receive time for later partitioning / rollups. Same clock as created_at.
-- Add nullable, copy created_at, then default now() so new rows match ingest time.
ALTER TABLE events ADD COLUMN IF NOT EXISTS received_at TIMESTAMPTZ;
UPDATE events SET received_at = created_at WHERE received_at IS NULL;
ALTER TABLE events ALTER COLUMN received_at SET DEFAULT now();
ALTER TABLE events ALTER COLUMN received_at SET NOT NULL;
