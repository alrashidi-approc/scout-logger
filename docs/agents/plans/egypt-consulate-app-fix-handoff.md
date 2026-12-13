# Egypt Consulate — app fix handoff (from Scout Logger)

**Project:** Egypt Consualte (name as in Scout; typo for Consulate)  
**Scout project id:** `b527365f926f55c3988c17d66d5d5b2a`  
**Release signals seen:** `v1.1.0+134`, `v1.0.4+134` (production)  
**Source:** Scout dashboard · captured 2026-12-10  
**Audience:** Egypt Consulate app engineering (not Scout product work)

Use this as a ranked backlog. Ignore Scout issue-list noise (many “HIGH” transport / TimeoutException siblings) and fix these product problems first.

---

## Snapshot

| Window | Signal | Value |
|--------|--------|-------|
| 7d | Events | 227,097 (−32%) |
| 7d | Errors | 8,046 (−36%) |
| 7d | Crashes | 962 (−13%) |
| 7d | Error rate | **3.5%** (8,046 / 227,097) |
| 7d | Crash-free sessions | **89.5%** (9,128 sessions · 962 crashes) |
| 7d | Logged-in w/ errors | 285 / 2,013 logged-in |
| 30d | Events | 884,211 (−58%) |
| 30d | Errors | 33,691 (−70%) |
| 30d | Crashes | 3,973 (−71%) |
| 30d | Crash-free sessions | **83.0%** |
| 30d | Error rate | **3.8%** |
| 30d | Unique users | 6,029 (−17%) |
| 30d | Open issues | **36,915** |
| 30d | New issues | **5,035** |
| 30d | Top issue | Null check operator used on a null value (**24,297** events) |

Trends are improving vs prior period, but absolute stability is still poor (crash-free ~83–89%). Treat the backlog below as the path to raise crash-free and cut error rate.

---

## P0 — fix first

### 1. `Null check operator used on a null value` (~24.3k events)

- **What:** Classic Dart `!` on null — Scout marks this Critical / top issue for 30d.
- **Why it matters:** Dominates volume; drives crash/error perception and user pain.
- **App actions:**
  - Open the issue in Scout → grab stack / culprit / screen from a recent event.
  - Find every `!` on that path; replace with null-safe handling or early return + user message.
  - Add a regression test or assert for the null case (empty API payload, missing prefs, cold start).
  - Ship a release and confirm this fingerprint’s event count drops (don’t trust open-issue count alone).

### 2. `Exception: ui_stuck_loading` (~1.2k+ events · ~45 users; also split into tiny 1-event siblings)

- **What:** App (or wrapper) reports UI stuck on a loading state.
- **Why:** Real UX hang; Scout may list it multiple times — treat as **one** bug class.
- **App actions:**
  - Find where `ui_stuck_loading` is thrown / logged; add timeout + recoverable UI (retry / dismiss).
  - Ensure loading flags clear on error, cancel, and dispose.
  - Deduplicate telemetry: one report per stuck episode, not per frame/tick.

---

## P1 — stability & platform

### 3. Crash-free **83%** (30d) / **89.5%** (7d)

- Target: get crash-free into the high 90s.
- Diff releases around remaining crash volume; separate true fatals from TimeoutExceptions mis-shown under Crash in Scout.
- Prioritize null-check + stuck-loading first — they likely move this metric most.

### 4. `TimeoutException after 0:01:00.000000: Future not completed` (many sibling issues · up to ~948 events / 78 users)

- **What:** Futures hanging past 60s (network, plugin, or missing completer).
- **App actions:**
  - Find 60s timeouts; ensure every path completes or cancels (dispose, navigation away).
  - Prefer shorter user-visible timeouts + retry UX over silent 60s waits.
  - Scout splits these into many issues — collapse by exception type + call site when triaging.

### 5. Firebase App Check token unavailable

- **What:** App Check token missing/unavailable (seen on recent events, JO).
- **App actions:**
  - Verify App Check provider setup for production (debug vs release).
  - Fail soft when token unavailable if the feature can degrade; don’t spam global error handler.

### 6. `GET …/khadamat-service/api/v1/mobile/app-version` — transport failure (~2.8k · ~231 users)

- **What:** No usable HTTP response on app-version check (timeout / connectivity), not necessarily a 5xx.
- **App actions:**
  - Soft-fail version check (cache last known version; don’t block launch).
  - One retry with backoff; avoid startup storms on bad networks.

---

## P2 — hygiene

### 7. Open-issue explosion (36,915 open · 5,035 new / 30d)

- Many rows are Scout fingerprint splits of the same exception — **not** 36k unique product bugs.
- When triaging: group by exception message + top frame / API path; resolve/mute duplicates after the real fix.
- After null-check + stuck-loading + timeout fixes, expect open count and “new issues” to fall if Scout grouping is also improved later.

---

## How to use Scout while fixing

1. Project **Egypt Consualte** → **Reports → Executive / Engineering** for the Critical highlight and KPIs.
2. **Issues** → search `Null check` / `ui_stuck_loading` / `TimeoutException`; open one fat issue, not every sibling.
3. For network rows: check `hasResponse` / `statusCode` / `errorType` — transport ≠ HTTP 500.
4. Crash filter currently mixes ERROR-tagged timeouts with true crashes — verify `type` on the event before calling it a fatal.
5. After a fix: new release tag + watch 7d crash-free and error rate, and the specific issue’s event trend.

---

## Out of scope for the app team

These are **Scout Logger product** problems (tracked in `docs/superpowers/plans/2026-12-10-scout-accuracy-improvements.md`):

- Same `TimeoutException` / `ui_stuck_loading` split into many fingerprints
- Crash filter returning ERROR-tagged timeouts as “crashes”
- Network transport shown as INFO + HIGH
- Inflated open-issue / new-issue counts from grouping

Fixing those in Scout cleans the backlog view; it does **not** replace fixing null-check, stuck loading, and timeouts above.
