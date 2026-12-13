# EPA Kuwait — app fix handoff (from Scout Logger)

**Project:** EPA kuwait (`kw.org.epa.khadamat`)  
**Scout project id:** `28192a25ec4aa1644c9f18bfd2fcee5e`  
**Latest release signal:** `5.0.35+35`  
**Source:** Scout dashboard · captured 2026-12-10  
**Audience:** EPA / Khadamat app engineering (not Scout product work)

Use this as a ranked backlog. Ignore Scout issue-list noise (many “HIGH” transport rows) and fix these product problems first.

---

## Snapshot

| Window | Signal | Value |
|--------|--------|-------|
| 7d | Events | 150,587 (−4%) |
| 7d | Errors | 2,863 (**+68%**) |
| 7d | Crashes | 136 (+13%) |
| 7d | Error rate | **1.9%** (2,863 / 150,587) |
| 7d | Crash-free sessions | 98.4% (8,526 sessions · 136 crashes) |
| 7d | Users with errors | 446 / 1,209 logged-in |
| 30d | Crashes | 304 (**+398%**) — strongest regression |

---

## P0 — fix first

### 1. `POST …/empCardImageM` — transport failure (~29.5k events)

- **What Scout shows:** No usable HTTP response (timeout / TLS / connectivity / client abort), not a clean 4xx/5xx.
- **Why it matters:** Largest single issue; employee card image upload path.
- **App actions:**
  - Reproduce on device + bad network (airplane toggle mid-upload).
  - Confirm timeout, retry, and cancel behavior on this call.
  - Verify multipart body size / compression; fail fast on huge images with a user message.
  - Log request id / duration locally; confirm server receives the request when “transport failure” fires.
  - Prefer one retry with backoff; avoid tight retry storms.

### 2. `GET …/inbox` — transport failure (~9.2k events · ~1.4k users)

- **What:** Same class of failure — no response on inbox load.
- **Why:** Broad user impact on a core screen.
- **App actions:**
  - Offline / soft-fail UX (cached inbox + retry) instead of hard error spam.
  - Check polling / refresh interval — reduce chatter when offline.
  - Confirm base URL, VPN, and Kuwait network path for this host.

---

## P1 — stability

### 3. Crash volume +398% (30d)

- Treat as a release/stability regression until proven otherwise.
- Diff releases around the jump; watch native/Flutter fatals vs `PlatformException`s mis-tagged as crashes in Scout.

### 4. Notification `PlatformException` Error **2003** — “Source is not authorized”

- Repeated across versions; looks like push / notification entitlement or FCM/APNs source config.
- **App actions:**
  - Verify notification channel / Firebase / APNs credentials for production builds.
  - Guard plugin calls when unauthorized; don’t surface as an unhandled exception.
  - Confirm only one notification plugin init path.

### 5. `GET …/lookups/permissionTypes` (~3.6k · ~822 users)

- High volume; decide if expected (auth expiry) vs real outage.
- If 401/session: refresh token or treat as expected and stop alarming users.
- If transport: same offline handling as inbox.

---

## P2 — quality

### 6. `Exception: Invalid image data` (split across multiple Scout issues)

- Image decode failures (bad bytes, cache corruption, wrong format).
- **App actions:**
  - Validate / re-encode before decode; catch decode errors with a user-facing fallback.
  - Clear bad cache entries; don’t rethrow into global error handler.

### 7. `GET …/lookup/delegationEmp` (~200 · ~112 users)

- Lower volume; still fix if it’s a broken route or always-failing dependency.

---

## How to use Scout while fixing

1. Open project **EPA kuwait** → Issues; prefer **Reports → Engineering** for the ranked list above.
2. For network rows: open one event and check `statusCode` / `hasResponse` / `errorType` — transport ≠ HTTP 500.
3. Same exception may appear as several issues (Scout grouping quirk). Deduplicate by **exception type + message + API path**, not by issue title alone.
4. After a fix ships, verify with a new release tag and watch 7d error/crash deltas, not only open-issue count.

---

## Out of scope for the app team

These are **Scout Logger product** problems (tracking separately):

- Same crash/error split into many fingerprints
- Network transport shown as INFO + HIGH severity
- Crash filter mixing true fatals with ERROR-tagged `PlatformException`s

Fixing those in Scout will clean the backlog view; it does **not** replace fixing empCardImageM / inbox / 2003 above.
