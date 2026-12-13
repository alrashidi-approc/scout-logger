# scout-logger: Detection Audit & Plan (Scout Sentinel)

_Date: 2026-12-13 (Asia/Kuwait). Source: read-only review of `/Users/mahmoudalrashidi/Documents/mahmoud/approc/scout-logger` (branch `feat/scout-accuracy-improvements`, uncommitted changes present) and the SDK at `.../approc/scout_logger_plus` (v1.0.3, HEAD `c286ec0`) on **mahmoud's iMac**. No files changed, no DB/server connections, no secrets printed._

> Legend: **[verified]** = read in code with file:line. **[assumption]** = inferred, not verified (e.g. production traffic, proxy setup). Capacity numbers are back-of-envelope estimates, not measurements.

---

## 1. Executive summary

**Verdict:** the *ideas* in the current detection are mostly best-practice-shaped (fingerprint normalization + in-app frames like Sentry, regression status, robust median spike rule, noise tagging, suspects). But the *engine underneath* is not ready for hundreds of thousands to millions of devices, and a few correctness bugs will produce wrong signals. Detection should not be trusted (or marketed as the headline feature) until the P0 items below are fixed and a measurement loop exists.

**Top 8 problems (fix first):**
1. **Ingest rate limit caps the whole app at ~333 req/s.** `app.dart` limits each *ingest key* to 20,000 req/min, but one key is shared by every install of an app. With the SDK flushing every 15 s (`scout_options.dart:16`) plus a heartbeat every 2 min (`session_tracker.dart:17`), ~5k–40k concurrent devices saturate it → 429 for everyone. [verified limits; capacity = estimate]
2. **Per-IP limit may be one bucket for all users.** `rate_limit` keys on the socket address (`http_utils.dart:72-75`). If production sits behind Cloudflare Tunnel / a reverse proxy, every request has the proxy's IP → 600 req/min for the entire world. Mobile CGNAT also shares IPs. [code verified; proxy setup = assumption, Mahmoud's other app uses cloudflared]
3. **SDK amplifies overload instead of backing off.** Queue is in-memory and unbounded; failed batches are re-queued and retried every 15 s with no backoff/jitter and no Retry-After handling (`event_queue.dart:38-57`). A 429/500 storm turns into a retry storm and growing memory on devices.
4. **Hot-row serialization during crash storms.** `_upsertIssue` takes `SELECT … FOR UPDATE` on the issue row (`scout_store.dart:1192-1195`) and the lock is held until the whole batch commits — after N single-row event INSERTs (`:1147-1162`) and all rollup upserts (`:1168`). Every batch containing the same crash queues behind it. Same for `daily_stats` (one row per project/day/country, `:1073-1116`) and `releases` (one row per release, `:1036-1061`). Deadlocks are retried 3× (`:821-824`); the per-event fallback re-throws non-data errors (`:838-839`) → 500 → SDK resends forever. Only 4 ingest connections (`scout_db.dart:70`).
5. **Detection queries scan raw events every 5 minutes.** `windowedCounts` (`scout_store.dart:1757-1795`) and `incidentCounts` (`:1727-1755`) parse JSONB via inline `sqlIsErrorEvent` over up to 25 windows of raw events, per project; `refreshIssueSignals` (`:3532-3700`) runs 4 event scans over 192 h for every active issue (incl. `COUNT(DISTINCT …)` and a `CROSS JOIN LATERAL` ×4). At millions of events/day this will exceed the 30 s statement timeout and/or eat the DB.
6. **Detection buckets on device time.** `occurred_at` = device clock unless >5 min in the future (`:898-902`). Offline/queued events land in *past* buckets → current window under-counts, history gets rewritten, spikes are detected late or never.
7. **Regression reopens on late/old events.** Any event for a `resolved` issue reopens it (`:1201, 1228-1229`) — even if it occurred before `resolved_at` or comes from an old release still installed. Sentry/Crashlytics treat regression relative to the release the fix shipped in.
8. **"Affected users" is 0 for anonymous apps.** Only *identified* user ids are counted (`:958`, `:1203-1214`); install ids are ignored. With the privacy direction (no user ids) priority/severity scoring (`insights.dart:96`) loses its strongest signal. `daily_stats.unique_users` is always written as 0 (`:1104`).

**Privacy verdict:** today the system monitors the *user* heavily: e-mail/phone/name/username stored per user (`user_stats`), a hardware-backed persistent device id, IP-derived city + lat/lon on every event, full network request/response bodies (8 KB) for *every* successful call by default, and user IPs sent over plain HTTP to ip-api.com (whose free tier is non-commercial only). Breadcrumbs *are* already a ring buffer (50) — the right primitive — but are attached to every event, not only problems.

**Redesign in one line:** pre-aggregate health counters in memory → flush to small time-bucketed rollup tables (by server receive time), run statistically-guarded detectors over rollups (seasonal baseline + Poisson/Wilson tests + multi-window + min-volume), write **detected_problems** in shadow mode, measure precision/recall with labels + backtest, and only then switch on alerting. In parallel, move the SDK to "aggregates for healthy traffic, full context only on problems."

---

## 2. Benchmark: how mature tools do it

| Practice | Mature tools | scout-logger today |
|---|---|---|
| Grouping on normalized in-app frames + message | Sentry groups by in-app stack frames (all frames when none are in-app), plus custom fingerprints and similarity merge ([Sentry grouping](https://docs.sentry.io/concepts/data-management/event-grouping/)) | ✅ v2 fingerprint: normalized message + top-3 in-app frames (`ids.dart` `eventFingerprint`); similar-issues panel |
| Issue states incl. **Regressed** / **Escalating** (volume above forecast) | Sentry states: Regressed = resolved issue came back; Escalating = exceeded forecast volume ([Sentry states](https://docs.sentry.io/product/issues/states-triage/)) | ⚠️ regression exists but not release-aware; "spike" flag ≈ escalating but not surfaced as a state |
| Release health: crash-free sessions/users, adoption | Sentry crash-free sessions = % sessions not ended by crash; crash-free users = % distinct users without crash ([Sentry release health](https://docs.sentry.io/product/releases/health/)); Bugsnag user/session stability score ([Bugsnag stability](https://docs.bugsnag.com/product/stability/)) | ❌ `releases` only has event_count/crash_count; sessions not linked to crashes |
| Velocity / regressed alerts per issue | Crashlytics regressed + velocity alerts (velocity off by default, configurable threshold) ([Crashlytics alerts](https://firebase.google.com/docs/crashlytics/alerts-default)) | ⚠️ `issues.spike` computed, not used for alerting (fine — alerting later) |
| Seasonal anomaly detection | Datadog anomaly monitors: `basic`/`agile`/`robust` with hourly/daily/weekly seasonality ([Datadog anomaly](https://docs.datadoghq.com/monitors/types/anomaly/)) | ❌ project monitor = mean+kσ over last 24 windows, no seasonality, counts not rates |
| SLO burn-rate, multi-window | Google SRE: page at 14.4× burn over 1 h **and** 5 m short window (2% budget), 6× over 6 h, ticket 1× over 3 d ([SRE workbook](https://sre.google/workbook/alerting-on-slos/)) | ❌ none |
| Spike protection on ingest volume | Sentry drops events over a per-project threshold derived from average volume ([Sentry spike protection](https://docs.sentry.io/pricing/quotas/spike-protection/)) | ⚠️ fixed in-memory limits, too low for mobile scale, not volume-aware |
| Sampling | Sentry `sampleRate` for errors (default 1.0) and separate trace sampling ([Sentry Flutter sampling](https://docs.sentry.io/platforms/dart/guides/flutter/configuration/sampling/)) | ❌ no sampling; all success network calls sent with bodies |
| PII scrubbing | Sentry: SDK-side + server-side scrubbing, on by default ([Sentry scrubbing](https://docs.sentry.io/security-legal-pii/scrubbing/server-side-scrubbing/)) | ⚠️ SDK redacts headers/query keys/context keys by name; no server-side scrubbing; bodies/e-mail/phone stored |

---

## 3. Audit of existing detection components

| Component | Verdict | Issues (file:line) | Fix |
|---|---|---|---|
| **Fingerprint v2** `apps/server/lib/util/ids.dart` (`eventFingerprint`, `normalizeMessage`) | **Good / best-practice-shaped** | Network fingerprint is `METHOD + route` only, so 401, 404 and 500 on the same endpoint merge into one issue (intentional, by the comment) → a 5xx outage hides inside a mostly-4xx issue. Obfuscated Flutter release builds (`--obfuscate`) will give unstable frames (no symbol upload). `normalizeMessage` replaces all numbers → "HTTP 500" and "HTTP 503" merge (acceptable). | Keep. Add a status-class dimension for network *detection* (rollups by 2xx/4xx/5xx/transport), not to the fingerprint. Defer symbolication. |
| **Issue upsert / regression** `scout_store.dart:1185-1295` | **Correctness bugs + scale risk** | (a) FOR UPDATE held through the whole batch (`:1192` → commit). (b) Reopen on any event, incl. late/old ones (`:1228-1229`). (c) `affected_users` counts identified users only (`:958`), via a `NOT EXISTS` probe on `events` per batch (`:1203-1214`). (d) Race fallback recursion is fine (`:1293`). | Resolve ids without locking first; apply counter UPDATEs last in sorted order; reopen only if `occurred_at > resolved_at` (and later: release ≥ resolved-in release); count distinct actors with an `issue_actors` insert-if-absent table (install id or hashed user id). |
| **ingestBatch / _writeBatch** `scout_store.dart:761-862, 1136-1183` | **Scale risk (P0)** | Per request: uncached key lookup (`:205-226`), project settings read (`:774-777`), platform policy read (`:791`), per-minute `closeStaleSessions` UPDATE (`:770-773`). Events inserted one row at a time (`:1149-1162`). Heartbeat = one UPDATE on `app_sessions` per device every 2 min (`:920-928, 3068-3079`) → MVCC churn. Deadlock retry ×3 then per-event replay; non-22/23 errors re-thrown → 500 (`:829-844`). Notifications kept in memory, lost on restart (`:846`). | Cache key→project and settings (TTL 30–60 s). Multi-row `INSERT … SELECT FROM unnest(…)`. Return 503 + Retry-After instead of 500 on lock/deadlock/timeout. Move heartbeats out of row UPDATEs (in-memory session table flushed periodically, or derive sessions from start/end + rollups). |
| **Rollups** (`daily_stats`, `releases`, `user_*`, `device_*`) `scout_store.dart:1023-1131`, `util/identity_rollups.dart`, `util/rollup_batch.dart` | **Good batching idea, hot rows at scale** | RollupBatch merges per batch and sorts keys (good, `rollup_batch.dart:35-40`) but every batch still upserts the same hot rows (project/day/country; project/release). `device_stats` / `device_daily_stats` = one row per install per day → table grows with DAU (1M rows/day). No hourly/5-min rollup → detectors fall back to raw events. | In-process aggregator: accumulate counters in memory per (key, bucket) and flush every 10–30 s in one sorted multi-row upsert, so 1 write per key per flush instead of per batch. Add `health_5m` rollup keyed by **server receive time**. |
| **issueSignals** `apps/server/lib/util/insights.dart:45-114` | **Logic good, inputs and cost not** | Median of 168 hourly buckets ×5 with floor 10 (`:46-47, 71-74`) is robust (good). But: a new issue (<7 d) has median 0 → any issue with ≥10 events/h is a "spike" (new vs spike conflated); per-issue only (no rate denominators); no seasonality; buckets by device time. `refreshIssueSignals` scans raw events 4× per run for every issue seen in 8 days (`scout_store.dart:3532-3700`) → O(events in 8 days) every 5 min. | Feed from `issue_5m`/`issue_hourly` rollup; separate "new" from "spiking"; use a Poisson test vs seasonal expectation; also normalise by the release's session volume. |
| **monitor_scheduler (project spike)** `notifications/monitor_scheduler.dart` + `windowedCounts` `scout_store.dart:1757-1795` | **Not best practice; off by default** | Raw counts, not rates → any traffic surge looks like an error spike. mean+kσ with 24 history windows, no seasonality; `stddev == 0 → limit = mean` means it fires as soon as it reaches the floor. Inline JSONB predicate instead of `is_error`; `lower(environment)` filter has no index. No tests. Always marked emergency. | Replace with detectors over rollups (Section 5). Keep the code until shadow mode shows the new detectors are better. |
| **Notification router dedup** `notifications/notification_router.dart`, `notification_service.dart` | **Fine for now (alerting is later)** | Dedup by "sent in last N min" (stateless). Crash = emergency bypasses dedup (`notification_service.dart:120-121`) → a crash storm can page per issue. Batches in memory. | Later: drive alerts from `detected_problems` state transitions. |
| **Uptime** `health_check/uptime_monitor.dart` | **Good design** | Confirms with 2 retries before alerting (good). Only probes URLs you configure; in-process timer. | Keep. Use as a correlating signal on detected problems. |
| **Ingest rate limits** `app.dart` (ipClient 600/min, keyClient 20k/min), `middleware/rate_limit.dart` | **P0 at scale** | Key limit = whole-app cap. IP from socket only (`http_utils.dart:72-75`) — single bucket behind a proxy. Fixed window, in-memory, resets on restart. | Per-key limit derived from the project's baseline volume (spike protection) with a high floor, configurable; trusted proxy header (`CF-Connecting-IP` only when configured); always send Retry-After; SDK honours it. |
| **Geo enrichment** `services/geo_enricher.dart:89-130, 239-253` | **Legal + scale + privacy risk** | Calls `http://ip-api.com` (plain HTTP) per uncached IP inside the ingest request; the free tier is for non-commercial use only ([ip-api legal](https://ip-api.com/docs/legal)). Stores city/region/timezone/lat/lon (`:29-37`, `:78-83`). `hashIp` = unsalted SHA-256 of /24 (`:126-130`) → trivially reversible. Trusts the first `x-forwarded-for` entry (spoofable). | Country only, from a header set by the edge (Cloudflare `CF-IPCountry`) or a local offline country DB; no third-party calls; drop city/lat/lon; salted/rotating hash or none. |
| **Retention** `scout_store.dart:3715-3794`, `retention_config.dart` | **OK at small scale** | Batched `DELETE … WHERE id IN (SELECT … LIMIT 10000) RETURNING id` on a single huge table → bloat, vacuum pressure, long runs. Identity tables (`user_stats` etc.) never expire. | Later: time-partition `events` (monthly/weekly) and drop partitions. Add retention for identity tables. |
| **Timers / single process** `bin/server.dart` | **Acceptable now, document it** | All schedulers are `Timer.periodic` in one process; running 2 replicas would double-run detectors and double-alert. | Use a Postgres advisory lock per job (pattern already exists: `_searchTextLock` in `scout_store.dart:2509`). |
| **SDK queue** `scout_logger_plus/lib/src/event_queue.dart:7-58` | **P0 at scale** | Unbounded in-memory list; re-queue on failure; no backoff/jitter; no persistence (events lost on kill; crash events rely on the urgent flush, `scout.dart:345`). | Bounded persistent queue (drop oldest non-errors first), exponential backoff + jitter, honour Retry-After, cap retries. |

---

## 4. Privacy assessment ("monitor the app, not the user")

**What is stored per event today [verified]** (`_ingestOne` `scout_store.dart:903-993`, SDK `scout.dart:580-598`):
- Columns: `user_id`, `session_id`, `install_id`, `release`, `environment`, `platform`, `app_version`, `country`, `region`, `city`, `message`, `payload` (full), `enrichment`, `search_text`.
- `payload` (SDK adds this to **every** event): `user` {id/anonymousId = install id, e-mail, name, traits when set via `setUser` — `scout.dart:245-250`}, `device` {deviceName (often the owner's name on iOS), deviceId, model, OS, RAM, disk, battery, timezone, locale, connectivity — `device_collector.dart:102-126`}, `screenTrail`, `breadcrumbs` (last 50), `custom` (key-redacted), `session`, and for network events the request/response headers (redacted by name), **bodies up to 8 KB** and a curl command (`scout_options.dart:24-25`, `network_capture.dart:59, 74, 91-93`).
- `deviceFingerprint`: hardware-backed persistent id from `device_guard` (`device_fingerprint.dart:7-17`, `scout.dart:188-193`), which survives reinstalls.
- `enrichment.geo`: country, region, city, timezone, latitude, longitude from ip-api (`geo_enricher.dart:29-37, 78-83`) plus `clientIpHash` (unsalted /24 hash).
- `search_text` duplicates user id, session, install, **phone, e-mail, username, name, request & response bodies** (`util/event_search_text.dart:24-38`).

**Per-user tables [verified]:** `user_stats` (e-mail, display_name, phone, username, device_name, locale, last_route — `migrations/017_identity_rollups.sql`, written in `identity_rollups.dart:36-88`), `user_daily_stats`, `device_stats`, `device_daily_stats`, `user_device_links`, `user_first_seen`. The dashboard has Users, User detail, Devices, Device detail, Session timeline/replay and Advanced search screens (`apps/dashboard/lib/screens/users_screen.dart`, `user_detail_screen.dart`, `devices_screen.dart`, `device_detail_screen.dart`, `session_detail_screen.dart`, `advanced_search_screen.dart`).

**Healthy traffic:** SDK default `networkLogScope = all` (`scout_options.dart:53`, `enums.dart`) → every successful API call is a raw event with bodies, kept 30 days (`retention_config.dart` routineDays). This is the biggest source of both volume and unnecessary personal data.

**What is already right:** breadcrumbs are a bounded in-memory ring buffer (`breadcrumbs.dart:2-29`); headers/query/context keys are redacted (`secrets.dart`, `scout_options.dart:26-50`); the raw IP is not stored; ingest keys are hashed; per-project retention exists.

**Gaps vs GDPR-style minimisation (Art. 5(1)(c)) [assessment, not legal advice]:** hashed or pseudonymous ids are still personal data; the hardware id + city/lat-lon + device name + e-mail/phone make users identifiable; bodies can carry national ids, phone numbers or addresses (note the custom redact keys `civilid`, `securpass` — evidence that sensitive data flows through these APIs); IPs go to a third party over plain HTTP; there are no per-user deletion or retention rules for the identity tables.

**Target model:**
1. **Healthy traffic → aggregates only.** The SDK keeps per-endpoint counters (count, errors by class, latency histogram) and session counters, flushed every 1–5 min as one `metrics` event. No raw success events, no bodies. Optional 1% raw sampling with a `sampleRate` weight for debugging.
2. **Problems → full context.** On an error/crash/ANR/slow-threshold breach, attach the ring buffer (breadcrumbs, screen trail, last N network summaries *without bodies* by default) to *that* event only.
3. **Identity off by default.** Use a random install UUID (rotatable, no hardware id). `user_id` only if the app opts in, and stored as HMAC(project salt, id). No e-mail/phone/name server-side unless a project explicitly enables "support mode" with short retention.
4. **Geo = country only**, from the edge header; never city or lat/lon.
5. **Scrubbing on both sides.** SDK: denylist keys plus value patterns. Server: the same patterns at ingest on message, breadcrumbs, custom and bodies (e-mail, phone, 14-digit Egyptian national id, 12-digit Kuwaiti civil id, Luhn card numbers, JWT/bearer tokens).
6. **Retention:** raw problem events 30–90 d; healthy aggregates kept long; identity tables 30 d after last seen; bodies stripped after 7 d.

---

## 5. Redesigned detection architecture (Postgres, solo-dev scale)

### 5.1 Data flow
```
SDK ──batch──▶ /v1/events/batch ──▶ ingest (validate, scrub, classify)
                         │                        │
                         │               raw problem events ─▶ events (time-partitioned later)
                         │
                         └─▶ in-memory Aggregator (per process) ── flush every 15 s ──▶
                               health_5m   (project, bucket, env, release, platform, os_major, country)
                               endpoint_5m (project, bucket, release, method, route, status_class, latency histogram)
                               issue_5m    (issue_id, bucket, events, actors_approx)
                               session_5m  (project, bucket, release, started, crashed, errored, anr)
Detector job (every 5 min, advisory lock) ─▶ reads rollups only ─▶ detected_problems (+ evidence JSON)
Dashboard "Detected problems" ◀── API ◀── detected_problems   (alerting later reads state transitions)
```
- **Bucket on server receive time** (`events.created_at` already exists) for detection; keep `occurred_at` for analysis. Count late events (`occurred_at < received − 1 h`) separately so SDK backlog is visible but does not distort "now".
- **Cardinality guard:** top-N releases (e.g. 5 most recent per platform), OS major version only, country top-20 + "other", routes normalized (existing `normalizeRoute`) + cap of 500 routes per project ("other" beyond that).
- **Latency:** fixed log-scale histogram buckets (e.g. 0-100, 100-200, 200-400 … 25.6 s+) stored as `int[]`; p50/p95 computed from summed histograms. Mergeable, cheap, exact enough.
- **Sampling and accuracy:** never sample errors/crashes/ANRs; healthy traffic arrives as exact counters, so denominators stay exact. If raw sampling is used, every event carries `sampleRate` and rollups add `1/sampleRate`.
- **Partitioning (defer until >~50M rows):** native range partitioning of `events` by month on `created_at`; retention becomes `DROP PARTITION`.

### 5.2 Detectors (each writes a candidate; guards decide)
| Detector | Signal | Baseline / test | Guards |
|---|---|---|---|
| **Release health** | crash-free sessions & crash-free installs per release | vs previous release at the same adoption age (first 24/72 h) | ≥500 sessions in the new release; two-proportion test or Wilson intervals that don't overlap; absolute drop ≥0.3 pp |
| **New issue in release** | fingerprint first seen in release R | — | ≥3 events from ≥2 installs (crash: ≥2 installs) within 1 h; exclude simulator/debug |
| **Regression** | resolved issue gets events with `occurred_at > resolved_at` from a release ≥ the release current at resolution | — | ≥2 installs |
| **Issue escalation** | issue events in the last 1 h | seasonal expectation (same hour-of-week median of the last 4 weeks, fallback to the 24 h median) × release share; Poisson upper-tail p < 0.001 | ≥20 events, ≥3× expected, ≥3 installs |
| **Error / crash rate** | errors ÷ events, crashes ÷ sessions per project, then drill-down | multi-window: 5 m **and** 1 h both above the seasonal baseline by k·MAD (SRE-style short + long window) | ≥200 events in 1 h; rate ≥2× baseline and ≥ absolute floor |
| **Traffic drop** | events or sessions started per 5 m | same hour-of-week median of 4 weeks | expected ≥50 per window; observed ≤30% of expected for 3 consecutive windows; cross-check uptime and ingest error counters (so a scout outage ≠ an app outage) |
| **Endpoint latency** | p95 per route | route's own seasonal p95 | ≥50 calls in 1 h; p95 ≥2× baseline and ≥ slow threshold (3 s default) |
| **Endpoint failures** | 5xx/transport rate per route | route baseline | ≥30 calls; Wilson lower bound of the current rate > baseline upper bound |
| **ANR / freeze / slow start** | needs new SDK signals (not collected today) | release vs previous release | SDK task first |

**Localisation (root-cause hint):** for any firing detector, compute each segment's (release, platform, OS major, country, route) share of the anomaly vs its share of normal traffic (lift); report segments with lift ≥2 and ≥40% of the excess. This generalises the existing `suspects` (`scout_store.dart:80-88`).

### 5.3 detected_problems table and lifecycle
`detected_problems(id, project_id, kind, scope_key, severity, status[open|resolved|muted], first_detected_at, last_evaluated_at, resolved_at, metric, observed, expected, p_value, segments jsonb, evidence jsonb, issue_id, release, detector_version, shadow bool, label[null|true_positive|false_positive|duplicate|not_actionable], labelled_by, labelled_at)`
- Upsert by `(project_id, kind, scope_key)`; auto-resolve after N clean evaluations; re-open = new row linked to the previous one.
- Severity by impact: share of active installs affected × kind weight (crash > error > latency), not by event volume.

### 5.4 Quality measurement loop (before any alerting)
1. **Shadow mode:** detectors write `shadow = true` rows; the dashboard shows them; nothing is sent.
2. **Labelling:** one-click "real / false alarm / duplicate / not actionable" in the dashboard, plus `incident_labels` (project, start, end, kind, note) for real incidents found any other way (user reports, store reviews).
3. **Backtest harness:** `bin/backtest.dart --project X --from --to --detector v2` replays rollups with a simulated clock and writes runs to `detection_runs` plus a CSV. Metrics: precision = TP / (TP+FP); recall = detected labelled incidents / all labelled incidents; median time-to-detect; alerts per week.
4. **Synthetic injection tests:** unit and DB tests inject a crash burst, a traffic drop, a latency shift or a new release into fixture rollups and assert detection within N windows, plus no detection on seasonal ramps and low volume.
5. **Promotion gate:** a detector goes "live" (eligible for alerting) only when shadow precision ≥0.8 over ≥2 weeks with ≤3 false alarms/week/project. (Thresholds are suggestions to tune.)

### 5.5 Defer (not worth it for a solo dev yet)
ML/embedding grouping, a dedicated TSDB/ClickHouse, Kafka/queues, PagerDuty, per-user funnels, symbol upload/deobfuscation (do it when obfuscated builds are used), multi-region.

---

## 6. Cursor task prompts

### How to use (paste this header into every Cursor session)
> You are working on scout-logger (Dart shelf server + Postgres + Flutter Web dashboard; SDK is a separate repo `scout_logger_plus`). Do **ONE** task per session. **Read every file listed before editing it**, plus `AGENTS.md`, `CODING_STANDARDS.md` and `.cursor/rules/`. **Extend, don't rewrite:** match local style, no new layers. Shared JSON shapes go in `packages/scout_models`. Add focused tests beside the change (`apps/server/test/…`, `apps/server/test/db/…` for SQL). Never touch `.env`. New migration = next free number (check `apps/server/lib/db/migrations/`; the latest seen was `044_session_friction.sql`). Use `*.concurrent.sql` for index builds on `events`. Finish by running `dart test` in the touched package and opening a PR (do not merge) with a short "what / why / how tested".

### Phase 0: real bugs and scale risks
**T1. Ingest limits that fit mobile scale.** Files: `apps/server/lib/app.dart`, `lib/middleware/rate_limit.dart`, `lib/middleware/http_utils.dart`, `lib/config/server_config.dart`, `.env.example`. Goal: per-key limit configurable (`INGEST_KEY_LIMIT_PER_MIN`, default 300000) and per-IP limit configurable; take the client IP from `CF-Connecting-IP`/`X-Forwarded-For` **only** when `TRUSTED_PROXY=true`; 429 always has Retry-After. Acceptance: tests for proxy on/off IP resolution and the limits read from config; existing `rate_limit_test.dart` passes.

**T2. No 500 retry storms on lock contention.** Files: `apps/server/lib/store/scout_store.dart` (`ingestBatch` ~761-862), `lib/routes/ingest_routes.dart`. Goal: retry 40P01/40001/55P03/57014 with small jittered backoff; if still failing return **503 + Retry-After: 30** (not 500); data errors are still dropped per event. Acceptance: tests with a fake session throwing each code → 503 + header; data error → 202 with `rejected` count.

**T3. Short issue locks + multi-row event insert.** Files: `scout_store.dart` `_writeBatch` / `_upsertIssue` (~1136-1295). Goal: (1) resolve issue ids with `INSERT … ON CONFLICT DO NOTHING` then `SELECT id, status, resolved_at` without FOR UPDATE; (2) insert all events in one `INSERT … SELECT FROM unnest(...)`; (3) apply issue counter UPDATEs last, sorted by fingerprint, then rollups. Acceptance: `test/db/scout_store_test.dart` and the new concurrency test (2 parallel batches, same fingerprint, 500 events each) give the exact `event_count` with no deadlock; ingest replay benchmark not slower.

**T4. Release-aware, late-event-safe regression.** Files: `scout_store.dart` `_upsertIssue`, migration `0NN_issue_resolved_release.sql` (add `resolved_in_release`), `updateIssueStatus` (~1621) sets it on manual resolve. Goal: reopen only if the batch has an event with `occurred_at > resolved_at` and (when known) a release ≠ any release older than `resolved_in_release`. Acceptance: DB tests for a late event (no reopen), an old-release event (no reopen), a new event (reopen + `regressed_at`).

**T5. Affected installs for anonymous apps.** Files: migration `0NN_issue_actors.sql` (`issue_actors(issue_id, actor_hash, first_seen_at) PK(issue_id, actor_hash)`), `scout_store.dart` (~958, 1203-1214), `lib/util/insights.dart`. Goal: actor = hashed install id (or hashed user id when identified); count new actors via `INSERT … ON CONFLICT DO NOTHING RETURNING` instead of `NOT EXISTS` on `events`; feed `affected_users`. Acceptance: DB test with 3 installs and 0 user ids → 3; no query on `events` in the upsert path.

**T6. Ingest per-request cache.** Files: `scout_store.dart` (`findProjectByIngestKey` 205, settings read 774-791). Goal: in-memory TTL cache (60 s) for key→project and project settings/policy; invalidate on key revoke and settings PATCH in-process. Acceptance: test shows 1 DB read for 100 batches; revoke takes effect within 60 s, immediately on the same process.

**T7. Geo without third parties.** Files: `lib/services/geo_enricher.dart`, `lib/routes/ingest_routes.dart`, `test/geo_enricher_test.dart`. Goal: country from `CF-IPCountry` (when `TRUSTED_PROXY`) else the device locale country; remove the ip-api call; stop storing region/city/lat/lon/timezone; `hashIp` removed or HMAC with a daily rotating salt. Acceptance: tests; no outbound HTTP in ingest.

**T8. Single-runner jobs.** Files: `lib/retention/*.dart`, `lib/notifications/monitor_scheduler.dart`, `lib/health_check/uptime_monitor.dart`. Goal: wrap each periodic run in `pg_try_advisory_lock` (pattern: `_searchTextLock` in `scout_store.dart:2509`). Acceptance: a test runs two schedulers concurrently and the job body runs once.

### Phase 1: rollups + quality measurement
**T9. In-memory aggregator + `health_5m`/`endpoint_5m`/`issue_5m`/`session_5m`.** Files: new `lib/util/aggregator.dart`, migration `0NN_health_rollups.sql`, hook in `ingestBatch`, flush timer in `bin/server.dart`, latency histogram helper in `packages/scout_models`. Bucket = `created_at` 5-min floor; cardinality caps per `5.1`; flush every 15 s in one sorted multi-row upsert; flush on shutdown. Acceptance: unit tests for merge/histogram/caps; DB test that ingesting fixtures yields the expected rows; a crash loses at most one flush interval (documented).

**T10. Move detection reads off raw events.** Files: `scout_store.dart` `incidentCounts`, `windowedCounts`, the hourly part of `refreshIssueSignals`. Goal: read from the T9 rollups. Acceptance: same outputs as before on fixtures (golden test); `EXPLAIN` shows no `events` scan.

**T11. `detected_problems` table, API, dashboard list (shadow only).** Files: migration, new `lib/store/problem_store.dart`, `lib/routes/api_routes.dart` (`GET /projects/<id>/problems`, `PATCH …/problems/<pid>` for label/mute), `packages/scout_models/lib/src/api_responses.dart`, dashboard `lib/screens/problems_screen.dart` + route in `lib/router/app_router.dart` + nav in `widgets/shell.dart`. Acceptance: API tests; widget test for the list with label buttons; no notifications are sent.

**T12. Backtest harness + labels.** Files: new `apps/server/bin/backtest.dart`, migration (`incident_labels`, `detection_runs`), `lib/detectors/detector.dart` (interface: `evaluate(rollups, now) → List<Candidate>`). Acceptance: CLI replays a fixture window and prints precision/recall/time-to-detect; tests with injected incidents.

### Phase 2: detectors (each one detector + tests, writes shadow problems)
**T13. Stats helpers.** `lib/util/stats.dart`: Poisson upper-tail p, Wilson interval, two-proportion z, seasonal baseline (same hour-of-week median + MAD over 4 weeks, fallback 24 h), min-volume guard. Acceptance: table-driven tests vs known values.

**T14. Release health.** Server: link crashes to sessions (`app_sessions.crashed/errored` from `session_id` on crash/error events) into `session_5m`; detector compares crash-free sessions/installs of the new release vs the previous one at the same age. Files: `scout_store.dart` (`_trackAppSession` ~3043), `lib/detectors/release_health.dart`, dashboard release card. Acceptance: fixture where R2 crash-free drops 99.5→98.0% with 2k sessions → problem; 50 sessions → none.

**T15. New issue in release + regression + issue escalation** (`lib/detectors/issue_detectors.dart`), using `issue_5m` + T13. Acceptance: tests per guard in `5.2`.

**T16. Error-rate / crash-rate, multi-window + localisation** (`lib/detectors/rate_detector.dart`, `lib/detectors/localize.dart`). Acceptance: a traffic surge with a stable ratio → none; ratio ×3 in one release → problem with that release in segments.

**T17. Traffic drop** (`lib/detectors/traffic_drop.dart`), with ingest-health cross-check. Acceptance: night lull → none; 80% drop for 15 min at peak → problem.

**T18. Endpoint latency + failures** (`lib/detectors/endpoint_detector.dart`) from `endpoint_5m` histograms. Acceptance: p95 1 s→3.5 s with 200 calls → problem; 20 calls → none.

### Phase 3: privacy (server first; SDK = separate repo)
**T19. Identity minimisation (server).** Files: `identity_rollups.dart`, `event_search_text.dart`, `scout_store.dart` `_ingestOne`, project settings model in `scout_models`. Goal: project setting `identityMode: off|hashed|full` (default `hashed`): HMAC user ids with a per-project salt; don't write e-mail/phone/name/username/device_name unless `full`; remove PII and bodies from `search_text`. Acceptance: tests per mode; migration that nulls those columns for `hashed` projects (opt-in script, not automatic).

**T20. Server-side scrubber.** New `lib/util/scrubber.dart` applied in `_ingestOne` to message, breadcrumbs, custom, network bodies/URLs. Patterns: e-mail, phone, 14-digit EG national id, 12-digit KW civil id, Luhn cards, JWT/bearer. Acceptance: table tests; benchmark <0.2 ms/event.

**T21. Retention for identity and bodies.** `retention_config.dart`, `runEventRetentionForAllProjects`: expire identity tables 30 d after last seen; strip `payload.network.*.body` after 7 d. Acceptance: DB tests.

**T22 (SDK repo).** `event_queue.dart`: bounded persistent queue, backoff + jitter, honour Retry-After, drop oldest non-errors first. `scout_options.dart`: default `networkLogScope: errorsOnly`, `networkCaptureBodies: false`. Add a client-side metrics aggregator (per-route count/errors/latency histogram, sessions) sent every 60 s; attach breadcrumbs/screenTrail only to problem events; replace the `device_guard` hardware id with a random install UUID; drop `deviceName`. Acceptance: unit tests, example app.

**T23 (SDK repo).** ANR/freeze (main-isolate watchdog), slow frames, cold-start time, "previous session crashed" marker sent at next launch. Acceptance: unit tests + a server compat note in `docs/SDK-DASHBOARD-COMPAT.md`.

### Later: alerting (only after the T12 gate passes)
- L1: alerts from `detected_problems` state transitions (open/escalate/resolve) with cooldown; reuse `NotificationService` / Telegram.
- L2: daily digest of shadow problems for tuning.
- L3: SLO / burn-rate alerts on crash-free sessions per app.

---

## 7. Assumptions and unknowns
- Production traffic volume, number of apps, and whether `alrashididev.uk` is behind Cloudflare/cloudflared are **not verified** (no connections made). The rate-limit findings T1/T2 matter regardless; the per-IP single-bucket risk depends on the proxy.
- Capacity figures (e.g. saturation at ~5k–40k concurrent devices) assume one ingest key per app, the default SDK flush (15 s) and heartbeat (2 min).
- I read the hot paths fully; other parts of `scout_store.dart` (4159 lines) and the dashboard were skimmed.
- The uncommitted working tree may change line numbers; numbers refer to the files as read on 2026-12-13.
- Not legal advice; the GDPR points are a minimisation review.

## 8. Sources
Sentry grouping https://docs.sentry.io/concepts/data-management/event-grouping/ · Sentry issue states https://docs.sentry.io/product/issues/states-triage/ · Sentry release health https://docs.sentry.io/product/releases/health/ · Sentry spike protection https://docs.sentry.io/pricing/quotas/spike-protection/ · Sentry Flutter sampling https://docs.sentry.io/platforms/dart/guides/flutter/configuration/sampling/ · Sentry server-side scrubbing https://docs.sentry.io/security-legal-pii/scrubbing/server-side-scrubbing/ · Crashlytics alerts https://firebase.google.com/docs/crashlytics/alerts-default · Datadog anomaly monitors https://docs.datadoghq.com/monitors/types/anomaly/ · Google SRE workbook, alerting on SLOs https://sre.google/workbook/alerting-on-slos/ · Bugsnag stability https://docs.bugsnag.com/product/stability/ · ip-api terms https://ip-api.com/docs/legal
