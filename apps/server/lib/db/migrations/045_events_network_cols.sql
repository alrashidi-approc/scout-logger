-- Nullable promoted network filters. No defaults, so this is metadata-only.
ALTER TABLE events ADD COLUMN IF NOT EXISTS status_code SMALLINT;
ALTER TABLE events ADD COLUMN IF NOT EXISTS content_type TEXT;
ALTER TABLE events ADD COLUMN IF NOT EXISTS route TEXT;
