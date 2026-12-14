-- S2-8: full payload/enrichment live in event_details; events keeps a small summary.
-- Dual-write plain outcome booleans, then swap off the generated columns.
-- Rollback: PAYLOAD_SPLIT=false (reads use events.payload while that flag is off).

CREATE TABLE IF NOT EXISTS event_details (
  event_id TEXT PRIMARY KEY REFERENCES events(id) ON DELETE CASCADE,
  received_at TIMESTAMPTZ NOT NULL,
  payload JSONB NOT NULL,
  enrichment JSONB
);

CREATE INDEX IF NOT EXISTS event_details_received_at ON event_details (received_at);

ALTER TABLE events ADD COLUMN IF NOT EXISTS level TEXT;
ALTER TABLE events ADD COLUMN IF NOT EXISTS category TEXT;
ALTER TABLE events ADD COLUMN IF NOT EXISTS failure_kind TEXT;

INSERT INTO event_details (event_id, received_at, payload, enrichment)
SELECT id, COALESCE(received_at, created_at, now()), COALESCE(payload, '{}'::jsonb), enrichment
FROM events
ON CONFLICT (event_id) DO NOTHING;

UPDATE events SET
  level = COALESCE(level, payload->>'level'),
  category = COALESCE(category, payload->>'category'),
  failure_kind = COALESCE(
    failure_kind,
    NULLIF(payload->'network'->'readable'->>'failureKind', ''),
    NULLIF(payload->'network'->'readable'->>'faultKind', '')
  )
WHERE payload IS NOT NULL;

UPDATE events SET payload = jsonb_strip_nulls(jsonb_build_object(
  'level', payload->>'level',
  'category', payload->>'category',
  'action', payload->>'action',
  'screen', NULLIF(jsonb_strip_nulls(jsonb_build_object('currentRoute', payload->'screen'->>'currentRoute')), '{}'::jsonb),
  'device', NULLIF(jsonb_strip_nulls(jsonb_build_object(
    'isSimulator', payload->'device'->'isSimulator'
  )), '{}'::jsonb),
  'network', NULLIF(jsonb_strip_nulls(jsonb_build_object(
    'method', payload->'network'->>'method',
    'statusCode', payload->'network'->'statusCode',
    'error', left(payload->'network'->>'error', 120),
    'readable', NULLIF(jsonb_strip_nulls(jsonb_build_object(
      'faultKind', payload->'network'->'readable'->>'faultKind',
      'operationalError', payload->'network'->'readable'->'operationalError'
    )), '{}'::jsonb)
  )), '{}'::jsonb)
))
WHERE payload IS NOT NULL;

UPDATE events SET enrichment = CASE
  WHEN enrichment->'geo' IS NULL THEN '{}'::jsonb
  ELSE jsonb_build_object('geo', enrichment->'geo')
END;

ALTER TABLE events ADD COLUMN IF NOT EXISTS is_error_plain boolean;
ALTER TABLE events ADD COLUMN IF NOT EXISTS is_success_plain boolean;
ALTER TABLE events ADD COLUMN IF NOT EXISTS is_heartbeat_plain boolean;

UPDATE events SET
  is_error_plain = is_error,
  is_success_plain = COALESCE(is_success, false),
  is_heartbeat_plain = COALESCE(is_heartbeat, false);

ALTER TABLE events DROP COLUMN IF EXISTS is_error;
ALTER TABLE events DROP COLUMN IF EXISTS is_success;
ALTER TABLE events DROP COLUMN IF EXISTS is_heartbeat;

ALTER TABLE events RENAME COLUMN is_error_plain TO is_error;
ALTER TABLE events RENAME COLUMN is_success_plain TO is_success;
ALTER TABLE events RENAME COLUMN is_heartbeat_plain TO is_heartbeat;

ALTER TABLE events ALTER COLUMN is_error SET DEFAULT false;
ALTER TABLE events ALTER COLUMN is_success SET DEFAULT false;
ALTER TABLE events ALTER COLUMN is_heartbeat SET DEFAULT false;
UPDATE events SET is_error = false WHERE is_error IS NULL;
UPDATE events SET is_success = false WHERE is_success IS NULL;
UPDATE events SET is_heartbeat = false WHERE is_heartbeat IS NULL;
ALTER TABLE events ALTER COLUMN is_error SET NOT NULL;
ALTER TABLE events ALTER COLUMN is_success SET NOT NULL;
ALTER TABLE events ALTER COLUMN is_heartbeat SET NOT NULL;

CREATE INDEX IF NOT EXISTS events_project_error ON events (project_id, occurred_at DESC) WHERE is_error;
CREATE INDEX IF NOT EXISTS events_project_time_nohb ON events (project_id, occurred_at DESC) WHERE NOT is_heartbeat;
CREATE INDEX IF NOT EXISTS events_project_install_time ON events (project_id, install_id, occurred_at DESC)
  WHERE install_id IS NOT NULL AND NOT is_heartbeat;
CREATE INDEX IF NOT EXISTS events_project_user_time_nohb ON events (project_id, user_id, occurred_at DESC)
  WHERE user_id IS NOT NULL AND NOT is_heartbeat;
CREATE INDEX IF NOT EXISTS events_project_success ON events (project_id, occurred_at DESC) WHERE is_success;

CREATE OR REPLACE FUNCTION events_sync_outcome() RETURNS trigger AS $$
DECLARE p jsonb := COALESCE(NEW.payload, '{}'::jsonb);
BEGIN
  NEW.is_heartbeat := NEW.type = 'session' AND COALESCE(p->>'action', '') = 'heartbeat';
  NEW.is_error := NEW.type IN ('error', 'crash')
    OR (
      NEW.type = 'network'
      AND LOWER(COALESCE(NULLIF(p->>'level', ''), 'error')) NOT IN ('info', 'success')
      AND COALESCE(NULLIF(p->'network'->'readable'->>'operationalError', ''), 'true') <> 'false'
      AND COALESCE(NULLIF(p->'network'->'readable'->>'faultKind', ''), '') <> 'expected'
      AND (
        NULLIF(p->'network'->>'error', '') IS NOT NULL
        OR NULLIF(p->'network'->>'statusCode', '') IS NULL
        OR NOT ((p->'network'->>'statusCode') ~ '^[0-9]{1,9}$' AND (p->'network'->>'statusCode')::int < 400)
      )
    );
  NEW.is_success := COALESCE(
    LOWER(COALESCE(NULLIF(p->>'level', ''), '')) = 'success'
    OR (NEW.type = 'network' AND LOWER(COALESCE(NULLIF(p->>'level', ''), '')) IN ('info', 'success'))
    OR (
      NEW.type = 'network'
      AND NULLIF(p->'network'->>'error', '') IS NULL
      AND (p->'network'->>'statusCode') ~ '^[0-9]{1,9}$'
      AND (p->'network'->>'statusCode')::int < 400
    ),
    false
  );
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS events_sync_outcome ON events;
CREATE TRIGGER events_sync_outcome
  BEFORE INSERT OR UPDATE OF payload, type ON events
  FOR EACH ROW EXECUTE FUNCTION events_sync_outcome();

CREATE OR REPLACE FUNCTION event_details_sync_outcome() RETURNS trigger AS $$
DECLARE p jsonb := COALESCE(NEW.payload, '{}'::jsonb);
DECLARE t text;
BEGIN
  SELECT type INTO t FROM events WHERE id = NEW.event_id;
  UPDATE events SET
    is_heartbeat = t = 'session' AND COALESCE(p->>'action', '') = 'heartbeat',
    is_error = t IN ('error', 'crash')
      OR (
        t = 'network'
        AND LOWER(COALESCE(NULLIF(p->>'level', ''), 'error')) NOT IN ('info', 'success')
        AND COALESCE(NULLIF(p->'network'->'readable'->>'operationalError', ''), 'true') <> 'false'
        AND COALESCE(NULLIF(p->'network'->'readable'->>'faultKind', ''), '') <> 'expected'
        AND (
          NULLIF(p->'network'->>'error', '') IS NOT NULL
          OR NULLIF(p->'network'->>'statusCode', '') IS NULL
          OR NOT ((p->'network'->>'statusCode') ~ '^[0-9]{1,9}$' AND (p->'network'->>'statusCode')::int < 400)
        )
      ),
    is_success = COALESCE(
      LOWER(COALESCE(NULLIF(p->>'level', ''), '')) = 'success'
      OR (t = 'network' AND LOWER(COALESCE(NULLIF(p->>'level', ''), '')) IN ('info', 'success'))
      OR (
        t = 'network'
        AND NULLIF(p->'network'->>'error', '') IS NULL
        AND (p->'network'->>'statusCode') ~ '^[0-9]{1,9}$'
        AND (p->'network'->>'statusCode')::int < 400
      ),
      false
    )
  WHERE id = NEW.event_id;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS event_details_sync_outcome ON event_details;
CREATE TRIGGER event_details_sync_outcome
  AFTER INSERT OR UPDATE OF payload ON event_details
  FOR EACH ROW EXECUTE FUNCTION event_details_sync_outcome();
