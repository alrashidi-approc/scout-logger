# Ingest envelope encryption (SDK → Scout)

_Locked 2026-12-21, updated the same day to encrypt the on-device event queue. Dashboard visibility, capture redaction, and Scout database encryption at rest stay out of this spec._

## 1. Goal

New `scout_logger_plus` builds send event batches as ciphertext. A network observer, an HTTP downgrade, or a TLS proxy that logs bodies sees an envelope, not the event JSON.

SDK 1.2.0 also stores the offline event queue as ciphertext. A copied app-support file, or a backup that does not include the device key, does not reveal queued events.

Old SDK builds keep posting the current plaintext JSON. The server accepts both until each project turns plaintext off, and only after that project's apps have shipped the new SDK.

HTTPS stays required for production. Envelope encryption is a second layer on top of TLS.

## 2. What exists today

| Piece | Current behavior |
|---|---|
| Upload | `POST /v1/events/batch`, `Authorization: Bearer sk_live_…`, `Content-Type: application/json`, body `{"events":[…]}` (`scout_logger_plus` `ingest_client.dart`) |
| Config | `GET /v1/client/config` returns `{ok, configVersion, updatedAt, sdk}`. Old SDKs ignore unknown fields. |
| DSN | `parseDsn` keeps whatever scheme is in the DSN. Production `PUBLIC_URL` is HTTPS; `http` DSNs are still accepted. |
| Retry | Any non-2xx requeues the batch and retries with backoff (`event_queue.dart`). A permanent 400 would loop forever. |
| Body limit | `readBody` caps the request at 10 MiB. |
| Server crypto | `ENCRYPTION_KEY` + `KeyCipher` protect stored ingest keys and notification secrets. That key is symmetric and must not be shipped to phones. |
| SDK version | Events do not carry an SDK version. The server cannot tell old and new SDKs apart except by the body shape. |

## 3. Compatibility

Deploy the server before any app ships the new SDK. The production Scout server is one deployment, so SDK 1.2.0 never sends plaintext.

| SDK | Server | DSN | Upload |
|---|---|---|---|
| Old | Old | unchanged | Plaintext JSON, as today |
| Old | New, cutoff off | unchanged, including a current `http` DSN | Plaintext JSON, accepted |
| Old | New, cutoff on | unchanged | `426`. Old SDK retries. Do not turn the cutoff on while this app is live. |
| 1.2.0 | New | `https` | Encrypted envelope only |
| 1.2.0 | New | production `http` | App keeps running. Scout does not upload until the DSN is `https`. |
| 1.2.0 | Old, no `ingestCrypto` | `https` | Hold the queue. Do not fall back to plaintext. |

Rules for SDK 1.2.0:

- A successful config response that includes `ingestCrypto` means every later upload is an envelope. Encryption failure holds the queue.
- A successful config response with no `ingestCrypto`, or a failed config fetch with no cache, holds the queue and retries config. Plaintext fallback would let a proxy strip `ingestCrypto` and read the JSON.
- A failed config fetch with a cached `ingestCrypto` still encrypts with the cached public key.
- `useRemoteConfig: false` still fetches `ingestCrypto`. Capture settings stay local; the public key does not.
- A production `http` DSN does not throw out of `Scout.init`. The host app keeps running, Scout stays idle, and the error callback reports that the DSN must be `https`.
- `http://localhost` and `http://127.0.0.1` stay allowed for local dev, and local uploads may stay plaintext.

Old SDKs are unchanged. They never read `ingestCrypto` and never send an envelope. Existing stored events are not rewritten. Historical dashboard data stays readable exactly as today.

## 3.1 Cases that must keep working

| Case | Result |
|---|---|
| Client does not update the app | Old SDK keeps posting JSON. Server cutoff stays off. Ingest, dashboard, and stored history continue. |
| Client already has months of stored events | No migration. New uploads append. Event ids and dedupe stay the same. |
| Phone still has an offline queue from the old SDK, then the app updates | SDK 1.2.0 reads the old plaintext `scout_event_queue.json` once, writes the encrypted queue, then deletes the plaintext file. Those events are encrypted again at flush time for upload. |
| App updates SDK but the baked DSN is still `http://…` | App launch stays up. That install sends nothing until the DSN is replaced with the dashboard `https` DSN. |
| App updates the DSN to `https` and keeps the old SDK | Works. Old SDK already speaks HTTPS. Body stays plaintext JSON inside TLS until the SDK is updated. |
| Server is deployed and no app has updated yet | Every current app keeps working. `ingestCrypto` is ignored by old SDKs. |
| Project cutoff is turned on too early | Old installs get `426` and retry forever. Cutoff stays blocked until plaintext has been quiet for 7 days and encrypted ingest has arrived. Turning the cutoff off restores the old SDK immediately. |
| Config proxy strips `ingestCrypto` | SDK 1.2.0 holds the queue. It does not send plaintext. |
| TLS proxy logs bodies from an updated app | Logs show the envelope, not event JSON. |

## 3.2 What this does and does not close

This closes one claim: an updated app’s upload body is ciphertext on the way into Scout, including when TLS is inspected or the hop is logged.

It does not, by itself, make every Scout data-leak claim impossible:

- Apps that have not updated still send JSON. Inside HTTPS that JSON is protected by TLS. On a remaining `http` DSN it is readable on the network.
- After decrypt, Scout stores and shows events to authorized dashboard users, the same as today. Hiding that data from Scout itself is the later “secure Scout as a tool” work.
- A rooted or jailbroken phone that can run as the app can still use the device key. Local encryption stops copied files and backups, and it does not stop a fully compromised device.

The transit aim is fully met for a project only after that app uses SDK 1.2.0, the DSN is `https`, and `requireEncrypted` is on. The local-storage aim is met for an install once it is running SDK 1.2.0 and the one-time queue migration has finished.

## 4. Crypto

Use one maintained library on both sides (`package:cryptography`). Do not add a custom cipher.

Per batch:

1. SDK builds the same JSON it sends today: `{"events":[…]}`.
2. SDK draws a random 256-bit content key and a 96-bit nonce.
3. SDK encrypts the JSON with AES-256-GCM.
4. SDK seals the content key to the server X25519 public key: generate an ephemeral X25519 keypair, compute the shared secret with the server public key, derive a 32-byte wrap key with HKDF-SHA256 (empty salt, info `scout-ingest-v1-wrap`), and encrypt the content key with AES-256-GCM. `sealedKey` is `wrapNonce || wrappedKeyCiphertext || wrapTag`, with a fresh 12-byte wrap nonce.
5. Server opens the sealed key with the private key named by `kid`, then decrypts the JSON, then runs the existing ingest path unchanged.

Associated data for both the payload AES-GCM and the key-wrap AES-GCM, UTF-8, joined by `|`:

```text
scout-ingest-v1|<kid>|<projectId>|<ts>
```

`projectId` is the id already present in the DSN. A ciphertext copied onto another project's ingest key fails authentication.

`ts` is the UTC time of this encryption, not the event time. The SDK encrypts at flush time, so an offline retry gets a fresh `ts` and a fresh nonce. The server rejects `ts` more than 24 hours in the past or more than 5 minutes in the future.

Replay of a still-fresh envelope can resubmit the same events. Ingest is already idempotent on event id, and the existing ingest rate limits still apply. This spec does not add a nonce store.

## 4.1 On-device queue

Today `FileEventQueueStore` writes `scout_event_queue.json` as plaintext JSON in the app support directory. SDK 1.2.0 replaces that file.

- Generate a random 32-byte queue key on first run. Store it with `flutter_secure_storage`: iOS Keychain, Android Keystore. Use this-device-only accessibility so the key is not copied into a backup.
- Encrypt the queue JSON with AES-256-GCM and a fresh 12-byte nonce on every save. Associated data is `scout-queue-v1|<projectId>`.
- Write `scout_event_queue.v1` as `nonce || ciphertext || tag`. The file contains no event JSON.
- Do not store the queue key in the app support directory, SharedPreferences, or the DSN.
- If the old plaintext file exists, read it, save the encrypted file, and delete the plaintext file only after that save succeeds. A failed migration leaves the plaintext file in place and retries on the next launch. It does not delete unsent events.
- If the secure key cannot be created or read, keep events in memory and do not write plaintext. Events not yet uploaded can be lost if the process is killed. That is preferred to writing a readable queue.
- If the encrypted file cannot be opened, delete it and start with an empty queue. The same happens today when the JSON file is corrupt.
- Web still keeps no disk queue.
- `scout_install.json` and `scout_active_session.json` are not event payloads and stay unchanged in this release.

Old SDK builds keep writing the plaintext queue. This change starts only when the app ships 1.2.0.

## 5. Wire format

Encrypted request:

```http
POST /v1/events/batch
Authorization: Bearer sk_live_…
Content-Type: application/scout-ingest-v1+json
```

```json
{
  "v": 1,
  "kid": "ik_…",
  "alg": "X25519-AES256GCM",
  "ts": "2026-12-21T12:00:00.000Z",
  "epk": "<base64url ephemeral X25519 public key>",
  "nonce": "<base64url 12 bytes>",
  "sealedKey": "<base64url>",
  "ciphertext": "<base64url ciphertext||gcm tag>"
}
```

The server chooses the path from the body, not from the SDK:

- JSON object with `events`, or a JSON array → legacy plaintext path.
- JSON object with `v`, `kid`, and `ciphertext` → decrypt, then the same ingest path.
- Anything else → `400`.

The success response stays the current plaintext JSON: `{ok, accepted, total, rejected, configVersion}`. Response encryption is out of scope.

`GET /v1/client/config` gains one object. Old SDKs ignore it.

```json
{
  "ingestCrypto": {
    "v": 1,
    "kid": "ik_…",
    "alg": "X25519-AES256GCM",
    "publicKey": "<base64url 32-byte X25519 public key>",
    "required": false
  }
}
```

`required` mirrors that project's plaintext cutoff. When `required` is true, the new SDK never sends plaintext, even if a later config fetch fails.

## 6. Keys

Generate one server X25519 keypair. The private key never leaves the server and is never placed in the DSN, the app, or the dashboard.

Store keys in `ingest_crypto_keys`:

- `kid` text primary key
- `public_key` text, base64url
- `private_key_enc` text, existing `KeyCipher` under `ENCRYPTION_KEY`
- `created_at` timestamptz
- `retired_at` timestamptz null

On boot, if no row has `retired_at` null, create one active key.

Rotation: insert a new active key, set `retired_at` on the previous key, and keep decrypting the retired `kid` for 14 days. Config advertises only the active key. After 14 days the retired private key is deleted and envelopes with that `kid` return `400`.

Local and production both need the keypair. A missing `ENCRYPTION_KEY` already fails server boot; envelope keys use that same secret to wrap the private key at rest.

## 7. Server accept rules

Auth stays the ingest bearer key. Project identity still comes from that key.

| Condition | Response |
|---|---|
| Valid envelope | `202`, same body as today |
| Plaintext, project cutoff off | `202`, same body as today |
| Plaintext, project cutoff on | `426` with `{"ok":false,"error":"encrypted_ingest_required"}` |
| Unknown `kid`, bad tag, bad `ts`, or decrypt failure | `400` with `{"ok":false,"error":"ingest_decrypt_failed"}` |
| Body over 10 MiB | `413`, unchanged |

After a successful accept, record the mode on the project: `lastPlaintextIngestAt` or `lastEncryptedIngestAt`. The dashboard uses those timestamps to decide whether a cutoff is safe. No event payload is stored differently.

`426` and `400` are permanent for that batch shape. The new SDK drops a batch that receives `400 ingest_decrypt_failed` after one refresh of `ingestCrypto`, and reports the failure through the existing ingest error callback. It does not retry that ciphertext forever. A `426` makes the SDK refresh config and resend as an envelope. The old SDK will retry `426` forever, which is why the cutoff stays off until that app has been updated.

## 8. Project cutoff

`projects.settings.ingest.requireEncrypted` defaults to `false`.

The owner can turn it on only when `lastPlaintextIngestAt` is empty or older than 7 days, and `lastEncryptedIngestAt` is within the last 7 days. The server enforces that check. Turning it back off is always allowed, so a missed old build can be recovered.

Until the cutoff is on, plaintext remains readable to anyone who can already break or bypass TLS on that upload. The cutoff is what closes the old path for that project.

## 9. HTTPS

SDK 1.2.0 does not upload to a DSN whose scheme is not `https`, except host `localhost` and `127.0.0.1`. `Scout.init` still returns so a production app with an old `http` DSN does not crash. Old SDKs keep their current DSN parser and keep uploading to whatever DSN they already have. The server keeps accepting that traffic while the project cutoff is off. Do not disable HTTP on the server until every live DSN is `https`.

Certificate pinning is not part of this spec.

## 10. Rollout

1. Inventory live DSNs. Any production `http` DSN stays accepted by the server, and that app must receive the `https` DSN before or with SDK 1.2.0.
2. Ship the server: keypair, dual accept, config field, timestamps, cutoff default off. Old apps keep working. Existing stored events stay as they are.
3. Ship SDK `1.2.0` with envelope support and the HTTPS upload check.
4. Each app updates to that SDK. Confirm `lastEncryptedIngestAt` moves and `lastPlaintextIngestAt` goes quiet for 7 days.
5. Turn on `requireEncrypted` for that project.
6. Repeat per project. There is no global plaintext ban in this spec.

Rollback before any cutoff: old SDK behavior is untouched. After a cutoff, turn that project's cutoff off, then roll the server back only if no project still requires encryption.

## 11. Tests

Server:

- Plaintext batch still returns `202` while the cutoff is off.
- Envelope batch decrypts to the same stored events as the equivalent plaintext batch.
- Wrong key, flipped ciphertext, stale `ts`, and unknown `kid` return `400` and store nothing.
- Envelope AAD with another `projectId` fails.
- Cutoff on rejects plaintext with `426` and still accepts a valid envelope.
- Cutoff cannot be enabled while plaintext arrived in the last 7 days.
- Retired `kid` decrypts during the 14-day window and fails after the private key is deleted.
- Config response includes `ingestCrypto` and old fields stay the same.

SDK:

- New server config → flush sends `application/scout-ingest-v1+json` and the body has no `events` field.
- Config with no `ingestCrypto` → no upload, queue held.
- Config fetch failure and no cache → no upload.
- `400 ingest_decrypt_failed` → refresh key once, then drop that batch.
- Production `http` DSN → `Scout.init` completes, no upload.
- `localhost` HTTP DSN still uploads for local dev.
- Existing ingest interceptor tests still pass: the app's own Dio traffic is unchanged.
- Saved queue file contains no event JSON, and a reload restores the same events.
- An existing plaintext queue is migrated once, then the plaintext file is gone.
- A missing secure key writes no plaintext queue file.

## 12. Out of scope

- Hiding stored events from dashboard users, share links, or the database.
- Changing what the SDK captures (headers, bodies, network scope).
- Encrypting the ingest response or the config response.
- Encrypting `scout_install.json` and `scout_active_session.json`.
- Certificate pinning.
- A global kill switch that rejects plaintext for every project at once.
