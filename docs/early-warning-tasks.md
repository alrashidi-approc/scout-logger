# scout-logger early-warning — Cursor task prompts

## How to use (for the Cursor agent)
- Work on ONE task per agent/session. Pick the task number you were given, read only the files it lists, implement it, add the tests, run `dart test` in `apps/server` (or `flutter test` in `apps/dashboard` for Task 9), then open a PR. Do not start the next task.
- Read the existing code first and extend it. Do not rewrite or invent new layers.
- Recommended start: Task 1 and Task 2 (independent of the rest).

Before starting: commit or stash the dirty working tree on `feat/scout-accuracy-improvements` (uncommitted changes in scout_store.dart, api_routes.dart, server.dart, migration 044). Migration numbers below assume 044 is the latest.

Common footer for every prompt: Follow `CODING_STANDARDS.md` and `.cursor/rules/`. Match local style, no new abstraction layers. Add focused tests beside the change. Don't touch `.env`. Open a PR; don't merge.

Order: 1 → 2 (quick win) → 3 → 4 → 5 → 6 → 7 → 8 → 9 → 10. Tasks 1–2 are independent of 3–5. By impact: 2, then 7, then 6.

---
## Task 1 — Test the existing monitor + fix its query
Goal: lock in current spike behaviour before changing it.
Files:
- `apps/server/lib/notifications/monitor_scheduler.dart`: extract `_anomaly` and `_releaseEnvFilter` into a testable top-level function.
- `apps/server/lib/store/scout_store.dart`: `incidentCounts` and `windowedCounts` use the generated indexed `is_error` column instead of inline `sqlIsErrorEvent(...)`.
- New `apps/server/test/monitor_scheduler_test.dart`.
Acceptance: tests cover floor not met, zero variance, spike above limit, <4 windows, production-only env filter. Behaviour identical. DB tests pass, plus a DB test that counts match the old inline expression on fixtures.

## Task 2 — Alert on issue spikes and new issues (highest impact)
Goal: turn the existing `issues.spike` flag and first-seen issues into notifications.
Files:
- `packages/scout_models/lib/src/notification_config.dart`: add categories `issue_spike` and `new_issue` (default on in Normal preset, production only).
- `apps/server/lib/store/scout_store.dart`: `refreshIssueSignals` returns issues whose `spike` flipped false → true (spike_at already set on transition).
- `apps/server/lib/retention/issue_signals_scheduler.dart` (or a new NotificationService method): send via `NotificationService`.
- `apps/server/lib/notifications/notification_router.dart`: new-issue condition — type error/crash, production only, ≥2 distinct users or ≥3 events (crash fires on first sight). Once per issue, dedup key `issueId:new`.
- Tests in `apps/server/test/notification_test.dart`.
Acceptance: spike transition alerts exactly once (not every 5-min run). Non-production and ignored issues never alert. Body includes title, `priority_reasons`, `suspects`. Delivery logged in `notification_deliveries`.

## Task 3 — `event_hourly` rollup table
Goal: cheap indexed data for all detectors.
Files:
- New `apps/server/lib/db/migrations/045_event_hourly.sql`: `event_hourly(project_id, hour, environment, release, type, events, errors, crashes, network_total, network_errors, slow_requests, p95_ms)` (+ per normalized route latency histogram or p95).
- `apps/server/lib/util/rollup_batch.dart` / wherever `daily_stats` is written in `ingestBatch`: also write hourly counts in the same transaction.
- One-off idempotent backfill for last 28 days following `apps/server/lib/db/backfills.dart`.
- `apps/server/test/db/` test.
Acceptance: fixture batch produces expected hourly rows; backfill idempotent; no measurable ingest slowdown on replay test; migration runs on empty and populated DB. First verify `payload.network.durationMs` is populated in real events.

## Task 4 — Baseline library
Goal: pure Dart hour-of-week median + MAD baseline.
Files: new `apps/server/lib/util/baseline.dart`, new `apps/server/test/baseline_test.dart`.
Acceptance: `Baseline.forHour(series, now)` returns `(median, mad, n)` using same hour-of-week over last 4 weeks; falls back to 24h median when <2 same-hour samples; "insufficient data" for <3 days history. Tests: seasonality (same morning ramp not flagged), outliers, zeros.

## Task 5 — `alerts` table and lifecycle
Goal: alert state with cooldown, ack, auto-resolve.
Files:
- New migration `046_alerts.sql`: `alerts(id, project_id, kind, dedup_key, severity, status open/acked/resolved, title, signal JSONB, hint, opened_at, last_fired_at, resolved_at, issue_id)`.
- New `apps/server/lib/store/alert_store.dart` (`upsertFiring`, `resolveStale`).
- Deliver via existing `NotificationService`, plus a "recovered" message.
- `apps/server/lib/routes/api_routes.dart`: `GET /projects/<id>/alerts`, `PATCH /projects/<id>/alerts/<alertId>` (ack/resolve). Shapes in `packages/scout_models/lib/src/api_responses.dart`.
Acceptance: repeats within 60-min cooldown don't notify; severity escalation does; 2 clean evaluations auto-resolve and send one recovery message; API tests for list and patch.

## Task 6 — Error-rate + crash-cluster detectors
Goal: error-rate (errors ÷ events) spikes instead of raw counts (keep count mode as is).
Files: new `apps/server/lib/detectors/error_rate_detector.dart`, new `apps/server/lib/detectors/detector_scheduler.dart` (5-min timer started in `bin/server.dart`). Uses Tasks 3–5.
Guards: ≥20 events in window, 2 consecutive windows, production only, rate ≥ median + 4·1.4826·MAD AND ≥1.5× median. Crash cluster: ≥60% share of one release/device/OS among ≥5 crashes in last hour.
Acceptance: traffic surge with stable error ratio does not alert; real rate jump alerts once with top issues + suspects in signal; low volume never alerts.

## Task 7 — Traffic-drop / silence detector
Goal: catch outages visible only as missing data.
Files: new `apps/server/lib/detectors/traffic_drop_detector.dart` registered in `detector_scheduler.dart`; `ThresholdConfig` fields `trafficDropEnabled`, `minBaselineEvents` in `notification_config.dart` (default on, P1).
Acceptance: fires only when hour-of-week baseline ≥20 events/30min and current ≤25% for 2 consecutive evaluations; quiet apps/hours stay silent; auto-resolves when traffic returns; hint cross-references uptime probe status.

## Task 8 — Latency regression detector
Files: new `apps/server/lib/detectors/latency_detector.dart`, reusing per-route p95 from Task 3 and `normalizeRoute` (scout_models).
Acceptance: alerts when endpoint has ≥30 calls this hour, p95 ≥2× baseline AND above project slow threshold; max 3 endpoints per grouped alert; cooldown per Task 5.

## Task 9 — Dashboard: active alerts
Files: `apps/dashboard/lib/services/api_client.dart`, `apps/dashboard/lib/screens/alerts_screen.dart` (open alerts with ack/resolve), `apps/dashboard/lib/screens/overview_screen.dart` (open P1/P2 strip). Widget tests like `apps/dashboard/test/triage_sections_test.dart`.
Acceptance: shows severity, before/after numbers, hint, link to issue; ack/resolve call API; empty state "all clear".

## Task 10 — Ingest abuse guard + SDK silence
Files: `apps/server/lib/routes/ingest_routes.dart` (count dropped over-cap events per key in hourly rollup); per-key volume anomaly in `detector_scheduler.dart` (≥10× own baseline → P2 alert, exclude that key from error-rate detection); "no heartbeat/session events for X minutes" check using `app_sessions` / `is_heartbeat`.
Acceptance: spam on one key raises one P2 alert and no error-rate alerts; dropped-event counter visible via API.
