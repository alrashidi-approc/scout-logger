-- Release current when an issue was resolved; older-release events do not reopen it.
ALTER TABLE issues ADD COLUMN IF NOT EXISTS resolved_in_release TEXT;
