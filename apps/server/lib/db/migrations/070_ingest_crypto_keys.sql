-- Server X25519 keys for SDK ingest envelopes. Private keys are KeyCipher ciphertext.
-- Rollback: DROP TABLE IF EXISTS ingest_crypto_keys;

CREATE TABLE IF NOT EXISTS ingest_crypto_keys (
  kid              TEXT PRIMARY KEY,
  public_key       TEXT NOT NULL,
  private_key_enc  TEXT NOT NULL,
  created_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  retired_at       TIMESTAMPTZ
);

CREATE UNIQUE INDEX IF NOT EXISTS ingest_crypto_keys_one_active
  ON ingest_crypto_keys ((retired_at IS NULL))
  WHERE retired_at IS NULL;
