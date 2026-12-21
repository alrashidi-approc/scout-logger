# SDK changes: encrypted ingest

Handoff for `scout_logger_plus`. Platform contract: [ingest envelope encryption](superpowers/specs/2026-12-21-ingest-envelope-encryption-design.md).

Ship this only after the Scout server already accepts envelopes and returns `ingestCrypto`. Old apps keep sending plaintext JSON until each project turns that path off. SDK 1.2.0 itself never sends production plaintext, so a stripped config cannot downgrade an updated app.

Target SDK version: **1.2.0**.

## What stays the same

- App integration stays `Scout.init(dsn)` plus the existing Dio interceptor.
- Event JSON, redaction, and batch size stay as they are.
- Auth stays `Authorization: Bearer <ingest key>`.
- The phone never receives the server private key.
- The success response stays plaintext: `{ok, accepted, total, rejected, configVersion}`.
- Old SDK builds keep the current plaintext queue file. SDK 1.2.0 encrypts that queue.

## How the SDK talks to Scout

```text
App start
  parse DSN  →  ingest key, https base URL, project id
  GET /v1/client/config
      Authorization: Bearer sk_live_…
      ← { sdk, configVersion, ingestCrypto? }

Events queue on the phone (same as today)

Flush
  build {"events":[…]}
  if ingestCrypto is known:
      encrypt that JSON
      POST /v1/events/batch
      Content-Type: application/scout-ingest-v1+json
      body: envelope (no events field)
  else:
      keep the queue and retry config
      SDK 1.2.0 never sends plaintext to production

Scout server
  envelope → decrypt → same ingest path as today
  plaintext → accepted only while that project still allows it
  ← 202 {ok, accepted, total, rejected, configVersion}
```

Two HTTPS calls, both on the private ingest Dio:

| Call | Today | SDK 1.2.0 |
|---|---|---|
| `GET /v1/client/config` | Reads `sdk` and `configVersion` | Also reads and caches `ingestCrypto` |
| `POST /v1/events/batch` | Sends `{"events":[…]}` | Sends an envelope when `ingestCrypto` is known |

## Encryption on the phone

The SDK encrypts. It does not decrypt Scout traffic.

For each flush:

1. Serialize the current batch to UTF-8 JSON: `{"events":[…]}`.
2. Generate a random 32-byte content key and a random 12-byte payload nonce.
3. Encrypt the JSON with **AES-256-GCM** using that content key and nonce.
4. Generate an ephemeral **X25519** keypair.
5. Compute the X25519 shared secret with Scout’s public key from `ingestCrypto.publicKey`.
6. Derive a 32-byte wrap key with **HKDF-SHA256**: empty salt, info `scout-ingest-v1-wrap`.
7. Encrypt the content key with **AES-256-GCM** and the wrap key. Use a fresh 12-byte wrap nonce.
8. Bind both AES-GCM operations to this associated data:

```text
scout-ingest-v1|<kid>|<projectId>|<ts>
```

9. POST the envelope. `ciphertext` is payload ciphertext plus the 16-byte GCM tag. `sealedKey` is wrap nonce, wrapped key ciphertext, and wrap tag.

Use `package:cryptography`. Do not add a hand-written cipher.

The ingest key authenticates the project. It is not the encryption key. Anyone who extracts the DSN from the app can upload events, and still cannot decrypt a captured envelope, because decryption needs the server private key.

## Decryption on the Scout server

The SDK does not do this. It is listed so the SDK envelope matches what the server opens.

1. Read `kid` and load that keypair. Unknown or deleted `kid` → `400 ingest_decrypt_failed`.
2. Reject `ts` older than 24 hours or more than 5 minutes in the future.
3. Rebuild the same associated data with the project id that belongs to the ingest key.
4. X25519 the server private key with `epk`, HKDF the wrap key, AES-GCM-open `sealedKey`.
5. AES-GCM-open `ciphertext` with the content key and `nonce`.
6. Parse the recovered bytes as the current `{"events":[…]}` body and continue the existing ingest path.

A copied envelope posted with another project’s ingest key fails the associated-data check.

## Files to change in `scout_logger_plus`

| File | Change |
|---|---|
| `pubspec.yaml` | Bump to `1.2.0`. Add `cryptography` and `flutter_secure_storage`. |
| `lib/src/dsn.dart` | Parse the DSN as today. Mark a production non-`https` DSN as blocked for upload. Do not throw, so an app that updates the SDK before the DSN still launches. |
| `lib/src/remote_config_client.dart` | Parse `ingestCrypto` (`v`, `kid`, `alg`, `publicKey`, `required`). Keep the last good value. |
| `lib/src/ingest_crypto.dart` | New file. Build and cache the public key. Encrypt one batch into the envelope. |
| `lib/src/ingest_client.dart` | Choose plaintext or envelope. Set the matching `Content-Type`. Surface `400` and `426` instead of treating every failure as a generic retry. |
| `lib/src/event_store.dart` | Encrypt `scout_event_queue` with AES-256-GCM. Keep the queue key in `flutter_secure_storage`, this-device-only. Migrate an existing plaintext `scout_event_queue.json`, then delete it. Never write a new plaintext queue. |
| `lib/src/event_queue.dart` | Hold the batch when encryption is required and no key is available. On `400 ingest_decrypt_failed`, refresh config once, then drop that batch. On `426`, refresh config and resend as an envelope. Do not retry a permanently bad envelope forever. Persist through the encrypted store. |
| `lib/src/scout.dart` | Fetch config for `ingestCrypto` even when `useRemoteConfig` is false. Pass project id and the cached crypto config into the ingest client. Persist the last `ingestCrypto` next to the queue so a restart can encrypt before the network returns. |
| `test/…` | Cover the cases in the test list below. |

`scout_models` does not need a new event type. The envelope wraps the existing batch JSON.

## Decision rules

| Situation | SDK 1.2.0 behavior |
|---|---|
| Config returns `ingestCrypto` | Every upload is an envelope. |
| Config succeeds and has no `ingestCrypto` | Hold the queue. Do not send plaintext. |
| Config fails, cached `ingestCrypto` exists | Encrypt with the cached public key. |
| Config fails, no cache | Do not upload. Retry config. |
| Production DSN is `http` | `Scout.init` succeeds. Do not upload. Report that the DSN must be `https`. |
| `ingestCrypto.required` is true | Never send plaintext. |
| Encryption throws | Keep the queue. Do not fall back to plaintext. |
| `202` | Drop the batch, same as today. |
| `426 encrypted_ingest_required` | Refresh config, then resend as an envelope. |
| `400 ingest_decrypt_failed` | Refresh `ingestCrypto` once. If the retry still fails, drop the batch and call the ingest error callback. |
| Other non-2xx | Requeue and back off, same as today. |

Encrypt at flush time. An offline retry gets a new `ts`, nonce, content key, and ephemeral key. Event ids stay the same, so the server still deduplicates.

## What app owners change

- Apps that do not update stay on the current SDK and keep sending JSON. Do not turn that project’s cutoff on.
- Existing stored events need no migration.
- Before shipping SDK 1.2.0, replace any production `http` DSN with the dashboard `https` DSN. If the SDK ships first, the app still launches and that install stops sending until the DSN is fixed.
- An old SDK with an `https` DSN keeps working.
- Leave the project cutoff off until that app’s plaintext uploads have stopped.

## SDK tests

- New config with `ingestCrypto` → POST body has `ciphertext` and no `events`.
- Config with no `ingestCrypto` → no upload.
- Config failure and empty cache → `IngestClient.send` is not called.
- Cached key survives a later config failure.
- `required: true` never sends plaintext.
- Round trip: SDK envelope opens with the matching test private key and yields the original events.
- Wrong associated data or a flipped byte fails to open.
- Production `http` DSN → init completes and `send` is not called.
- `localhost` HTTP DSN still uploads.
- Existing ingest-interceptor tests still pass. App API traffic is not encrypted by this change.
- Queue save writes ciphertext. Load returns the original events.
- Upgrade from a plaintext `scout_event_queue.json` keeps the events and removes the plaintext file.
- Secure-storage failure writes no plaintext queue.

## Local queue encryption

The offline queue is the local copy of events that have not reached Scout yet. Today it is `scout_event_queue.json` in the app support directory.

SDK 1.2.0:

1. Creates a random queue key and stores it in the iOS Keychain or Android Keystore through `flutter_secure_storage`, marked this-device-only.
2. Encrypts the queue JSON with AES-256-GCM before each save.
3. On upgrade, reads the old plaintext file once, writes the encrypted file, then deletes the plaintext file.
4. If the key cannot be stored, keeps events in memory only and writes no plaintext file.

A copied queue file or a backup without the device key does not reveal the events. A rooted phone that can act as the app can still open the queue. Install and session files are not event payloads and stay unchanged.

## Out of scope for the SDK

- Encrypting the config response or the ingest `202` response.
- Encrypting `scout_install.json` and `scout_active_session.json`.
- Certificate pinning.
- Changing which headers or bodies the app interceptor captures.
