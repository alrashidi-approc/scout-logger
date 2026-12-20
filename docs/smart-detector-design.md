# scout-logger: Smart Problem Detector (learns per project, shares patterns)

_Delivery addendum (2026-12-19): implement T1 → T2 → T3 sequentially, one branch per task. Stash unrelated WIP on `feat/scout-accuracy-improvements` first. T4 (new SDK) stays dropped. Testing and error handling follow the task files in `smart-detector-tasks/` and the sections below._

_v4 (updated with Mahmoud's decisions of 2026-12-16, §12, incl. **no new SDK releases**: the server infers everything from the events apps already send), 2026-12-16 (Asia/Kuwait), Scout Sentinel. Replaces the earlier pattern-engine design (moved to `pattern-tasks-old/`). Read-only review of `alrashidi-approc/scout-logger` branch `feat/scout-accuracy-improvements` @ `e84bdbb` (2026-12-16 11:44 UTC+3; that commit touches only the dashboard event detail, and the server code is the same as `592ed30`) and SDK `scout_logger_plus` branch `tracing` @ `0ab0d68` (v1.1.1, 2026-12-16 11:42 UTC+3). It keeps the v3 rules from `detection-audit-and-plan.md`: shadow first, rollups over raw scans, and alerting is a separate later feature._

## 1. Goal in one paragraph
Each project gets a detector that finds problems users **feel** (crash after a screen, retry loops, leaving after an error, a broken endpoint…) before anyone reports them. It starts working on day one with a **starter pack** (Layer 1). If the project already has logs, an **onboarding scan** learns baselines, groups errors, finds which event sequences really hurt sessions and which errors are harmless noise, and writes a first-day report (Layer 2). Every pattern then **trains** in shadow with the owner's feedback until it earns "eligible" (Layer 3). Patterns proven in one project are generalized with **semantic roles** (auth, booking, payment…) and promoted to the shared starter pack after they prove themselves on ≥3 projects (Layer 4). Detection is statistical and deterministic. Names and root-cause hints come from fixed templates in Arabic + English; **no LLM for now**. **No outbound alerts in this feature.** Privacy: monitor the APP, not the USER.

## 2. What already exists (verified, reused)
| Area | Where | Use |
|---|---|---|
| Events | `events` (001/045/050/056; `events_p` in 057, swap is NO-GO); full payload via `event_details` / `sqlFullPayload` | Columns: `type, occurred_at, received_at, session_id, release, environment, platform, app_version, country, status_code, route, level, category, failure_kind, is_error, is_success, is_heartbeat, issue_id`. Payload: `screen.currentRoute`, `network.*` (method, statusCode, durationMs, hasResponse, failure.kind, readable.faultKind), `action.name`, `friction`, session `action/reason/summary`, `breadcrumbs`, `screenTrail`. Indexes `(project_id, session_id, occurred_at)`, `(project_id, occurred_at)`, `(project_id, type, occurred_at)`. |
| Sessions | `app_sessions` (002/009/044/066): `started_at, ended_at, last_seen_at, duration_ms, route_trail[], friction_kinds, friction_signals`; closed by `SessionSweepScheduler` → `ScoutStore.closeStaleSessions` (marks dirty) | Outcome + exposure. |
| Live per-session hook | ingest → `session_dirty` (055) → `FrictionBackfill` (`apps/server/lib/retention/friction_backfill.dart`, 2 s, lock `friction`) → `AnalyticsStore.backfillSessionFriction` → `_recomputeSessionFriction` (`apps/server/lib/store/analytics_store.dart`) loads ≤80 dirty sessions' events and runs `detectFrictionSignals` (`packages/scout_models/lib/src/friction.dart`: nav_loop, long_dwell, slow_request, silent_failure, rate_anomaly, drop_off, SDK friction kinds) | Journey patterns plug in here and reuse the loaded events, with **zero extra reads**. |
| Rollups (receive time; no purge found in `purgeOperationalTables`, so they keep history since 053 went live) | `rollup_project_minute`, `rollup_project_hour` (events, errors, crashes, network_*, net_*, sessions, by country), `rollup_route_hour` (method, route, calls, errors, success, expected, latency buckets, duration sum/count), `rollup_issue_hour`; `device_daily_stats`, `releases`, `issues`, `issue_actors` | Baselines, aggregate patterns, incident finding. No release/OS dimension in rollups (slices via `device_daily_stats`). No ISP/ASN. |
| Shadow detectors | `apps/server/lib/detectors/` (`stats.dart`: Poisson tail, Wilson, two-proportion, hour-of-week median+MAD; rate_spike, traffic_drop, release_health, issue_lifecycle, endpoint_health; `runner.dart` `DetectionRunner`), `apps/server/lib/retention/detection_scheduler.dart` (5 min, lock `detection-shadow`) | Kept. They become plugin-kind starter patterns. Fingerprints currently include the hour (one row per hour); episodes fix that. |
| Findings + labels | `detected_problems` (061), `incident_labels` + `detection_runs` (062), `apps/server/lib/store/problem_store.dart` (labels real/false_alarm/duplicate/not_actionable), `GET/PATCH /projects/<id>/problems` in `apps/server/lib/routes/api_routes.dart`, `apps/server/bin/backtest.dart` + `lib/detectors/backtest.dart` | Extended. |
| Dashboard | `apps/dashboard/lib/screens/problems_screen.dart`, route `/p/:projectId/labs/problems` (`router/app_router.dart`), Labs flag `show.problems` (`utils/ui_visibility.dart`) | Extended (Labs > Problems). |
| Project truth | `expected_network.dart` (`matchExpectedNetworkResponse`), `network_fault.dart` (`classifyNetworkFault` + status-class overrides), `network_failure.dart` (14 kinds), `apps/server/lib/util/event_filters.dart` `isErrorEvent`, `apps/server/lib/util/issue_rules.dart`, issue status/muted | Applied again at evaluation time with the current rules. |
| Error fingerprints | `apps/server/lib/util/ids.dart` (`eventFingerprint`, `v2Fingerprint`, `normalizeMessage`, `eventTitle`), `apps/server/lib/util/insights.dart` (stack frames, culprit) | Reused by the scan clustering. Regroup stays NO-GO; the scan only **suggests** merges. |
| Retention | `retention_config.dart` defaults 30 d routine / 90 d errors; **prod is set to 14 d routine / 45 d errors** (v3 §0) | Full sessions exist only for ~14 days on prod, so session mining uses ≤14 d while rollups/issues cover 30 d (§5.6). |

**SDK constraint (Mahmoud, Dec 16):** no new SDK releases for this feature. Apps keep sending exactly what they send today. The server infers session end, flows, stuck loading, empty screens and tap frustration from the events that already exist (§4.8). Signals that depend on an **existing** SDK/project option are marked "Needs: enable X in the existing config", which is a config change, not a release.

### 2.1 Available signals today (verified in SDK and server code)
SDK repo `scout_logger_plus`: `main` = 1.0.3 (Aug 4). `feat/sdk-1.1.0` (1.1.0, Dec 15) and `tracing` (1.1.1, Dec 16) add a disk queue, backoff, `network.failure.kind` and per-route `aggregate` events. The earlier review (`implementation-review.md`, Dec 14) found SDK 1.1.0 not yet published. **The exact SDK version inside the shipped EPA/Egypt builds is not knowable from code**, and events carry no SDK version field. The table therefore splits "1.0.3" and "1.1+". The inference layer uses only what every version sends, and uses 1.1+ fields when present.

| Signal | Where it lives (SDK → server) | Sent by | Notes |
|---|---|---|---|
| Session id | SDK `session_tracker.dart` → `events.session_id` (`payload.session.id` fallback) | all versions | |
| Session start / heartbeat / end | `session_tracker.dart` (`action` start/heartbeat every 2 min/end) → `app_sessions` (`started_at, last_seen_at, ended_at, duration_ms`); heartbeats are not stored in `events` | all versions | `end` only on normal close/detach or `background_timeout` (default 30 min in background); a killed app sends no end → server `closeStaleSessions` closes after 5 min idle (`_sessionIdleMinutes`) |
| Screen views / navigation | Every event carries `payload.screen.{currentRoute, previousRoute, screenName, currentScreenMs}` + `screenTrail[]` (≤40 steps: route, navigationType, `at`, dwell `durationMs`); `app_sessions.route_trail` (066, last ≤50 routes, from heartbeat route) | all versions (if the app attaches Scout's navigator observers; `trackNavigation` default on) | Screen **names** also come from breadcrumbs type `navigation` |
| Actions | `Scout.trackAction(name)` → `span` event (`payload.action.name` + `data`) and breadcrumb type `action` | only if the app calls `trackAction` | **Unknown** whether EPA/Egypt call it; the capability check measures it |
| Network calls | `network.{method, url, statusCode, durationMs, hasResponse, error, errorType, slow, slowThresholdMs, request, response{statusCode, headers, body}, readable}` → columns `status_code, route, content_type, failure_kind, is_error` | all versions | Scope `networkLogScope` (default `all`): with `errorsOnly` only failures/slow calls are stored per session. Response **body**: sent by SDK when `networkCaptureBodies` (default on), but the server keeps success bodies only if project `sdk.captureSuccessBodies` (default **false**) and failed bodies if `captureFailedBodies` (default true). Response **headers** (may contain `content-length`) are kept. No size field exists |
| Network failure kind | 1.0.3: `readable` outcome `success/http_error/no_response/failed` + `errorType` (Dio type e.g. `receiveTimeout`, `connectionTimeout`); 1.1+: `network.failure.kind` (14 kinds incl. `receive_timeout`, `device_offline`) → `events.failure_kind` | all versions (server infers kinds for older events, `network_failure.dart`) | |
| Errors (incl. Egypt `ui_stuck_loading`) | `type=error` + `message`, stack, `category` | all versions | Egypt's `Exception: ui_stuck_loading` is a normal error event (`docs/agents/plans/egypt-consulate-app-fix-handoff.md`) |
| Crashes | `type=crash` (level error + category crashing) | all versions | |
| App lifecycle | **Breadcrumbs only**: type `lifecycle` "App backgrounded" / "App foregrounded" / "Went offline" / "Back online", attached to the **next** event in that session | all versions | Not standalone events; visible only when a later event is uploaded |
| Offline / connectivity | Breadcrumbs above + `payload.device.isOnline/connectivity` (when collected) | all versions | |
| App version / release / platform / environment | `events.release, app_version, platform, environment` | all versions | |
| Country | `events.country` from server geo/IP (and SDK country) | all versions | No ISP/ASN |
| Per-route counts incl. healthy calls | 1.1+ `aggregate` events → `rollup_route_hour` via `queueNetworkAggregates` | 1.1+ only | Totals only; not per session |
| Taps (rage/dead), screen state (loading/loaded/empty), flow markers, render time | **not sent by any version** (`friction_taps.dart` on `tracing` is not wired) | none | Inferred by proxies (§4.8) |

## 3. Architecture overview
```
             ┌──────── Layer 4: shared library (roles, promotion) ────────┐
             │ shared_patterns  ◄── generalize (roles) ◄── proven project patterns
             ▼                                                        ▲
 Layer 1  patterns/*.json (starter pack) + DB-promoted shared patterns │
          + project overrides/custom/candidates (settings + table)     │
             │  PatternCatalog.effectiveFor(project)  (+ capability gating)
             ▼
 ingest → session_dirty → friction worker (2 s) ──► JourneyEvaluator ──► pattern_session_hits
                                                └► session outcome + tokens ──► session_signatures
 every 5 min DetectionRunner ──► journey findings + aggregate evaluator (rollups) ──► detected_problems (episodes)
                                                                                    │
 Layer 2  OnboardingScan job (off-peak, chunked, resumable) ──► baselines, error clusters,  │
          contrast-mined candidates, noise suggestions, incidents+backtest, onboarding report │
                                                                                    ▼
 Layer 3  Labs > Problems: feedback (useful / not useful / not actionable / duplicate)
          → precision per pattern@version → "eligible" flag (no alerts)
```

## 4. Layer 1: engine + starter pack
### 4.1 Pattern definition (declarative JSON, schema v1)
Global files ship in `apps/server/patterns/*.json` (copied into the image; `PATTERNS_DIR`). Per-project data goes in `projects.settings.patterns` (`overrides`, `custom`, `criticalScreens`), where `criticalScreens` is chosen by the project from the discovered-screens catalog (§4.6), and candidate/shared patterns go in DB tables. Each pattern is validated at load. **A bad pattern is logged and skipped; the server never crashes.**

Fields: `id`, `version`, `family` (journey | aggregate), `kind` (`journey.sequence`, `aggregate.ratio`, `aggregate.count`, `aggregate.quantile`, `aggregate.new_key`, `plugin`), `status` (disabled | candidate | shadow | eligible; **no "live" in this feature**), `origin` (starter | project | mined | shared), `requires` (capabilities, §4.5), `scope` (environments, projects, `groupBy` from an allow-list: screen, network.method, network.route, network.status, network.failureKind, release, platform, country, issue, role), `match.steps[]` (`where`, `count`, `within`, `sameKey`, `after`, `absent`, `then: session_end`), `source` (aggregate: table + numerator/denominator/metric + groupBy), `aggregate` (journey → exposure: sessions_active | sessions_on_screen), `windows`, `minSample`, `baseline` (`cold_start` → `hour_of_week` | `trailing` | `previous_release` | `static`), `coldStart` (absolute thresholds used before 7 d of baseline), `trigger` (minValue, minLift, minDelta, test + pMax, direction, confirmRuns), `severity[]` (first match wins; `critical: true` matches when the finding's screen is one of the project's `criticalScreens` from §4.6; nothing is critical until the project chooses), `dedupe` (key, cooldown, resolveAfterClearRuns, supersedes), `exclude` (expectedResponses, ignoredIssues, clientSideFailureKinds, where), `hint`/`action` templates (whitelisted variables only), `fixtures`.
`where` operators: eq, in, notIn, gte, lte, exists, prefix, regex (≤200 chars, nested-quantifier guard like `IssueRules`), any/all, `"$settings.x"`, "$screen.critical" (resolves to the project's `criticalScreens`), and `"$role.auth"` (Layer 4: resolves to the project's screens/endpoints mapped to that role). The validator **rejects** user/install ids, IP, email and message as groupBy or template variables (message is allowed only inside `where.regex`).

Example (starter J1):
```json
{ "id": "retry_loop", "version": 1, "family": "journey", "kind": "journey.sequence", "status": "shadow", "origin": "starter",
  "requires": ["sessions"],
  "title": "Users retrying {{method}} {{route}} after failures",
  "scope": { "environments": ["production"], "groupBy": ["network.method", "network.route"] },
  "match": { "steps": [ { "id": "fail", "where": { "type": "network", "isError": true },
                          "count": 3, "within": "60s", "sameKey": ["network.method", "network.route"] } ] },
  "exclude": { "expectedResponses": true, "clientSideFailureKinds": ["request_cancelled", "device_offline"] },
  "aggregate": { "exposure": "sessions_active", "windows": ["1h", "6h"] },
  "minSample": { "sessions": 5, "exposure": 50 },
  "coldStart": { "minSessions": 10, "minShare": 0.03 },
  "baseline": { "method": "hour_of_week", "lookback": "28d", "minHistory": "7d" },
  "trigger": { "minValue": 0.01, "minLift": 3, "test": "two_proportion", "pMax": 0.01 },
  "severity": [ { "level": "high", "critical": true, "minSessions": 10 }, { "level": "high", "minSessions": 25, "minShare": 0.05 },
                { "level": "medium", "minSessions": 10, "minShare": 0.02 }, { "level": "low" } ],
  "dedupe": { "key": ["network.method", "network.route"], "cooldown": "6h", "resolveAfterClearRuns": 3 },
  "hint": "{{sessions}} sessions ({{share}}) hit 3+ failures of {{method}} {{route}} within 60s in {{window}} (baseline {{baselineShare}}). Top failure: {{topFailureKind}}.",
  "action": "Check {{route}} on the server for {{window}}; timeouts → upstream/latency, 5xx → open the matching issue.",
  "fixtures": "test/patterns/fixtures/retry_loop" }
```
Example (starter A1, aggregate): `{"id":"endpoint_broken","kind":"aggregate.ratio","source":{"table":"route_hour","numerator":"errors","denominator":"calls","groupBy":["method","route"]},"windows":["1h"],"minSample":{"denominator":50},"coldStart":{"minValue":0.3,"minDenominator":50},"baseline":{"method":"trailing","lookback":"14d","minHistory":"7d"},"trigger":{"minValue":0.2,"minLift":3,"minDelta":0.1,"test":"two_proportion","pMax":0.001,"direction":"up","confirmRuns":2},"dedupe":{"key":["method","route"],"cooldown":"6h","supersedes":["retry_loop"]}, …}`

### 4.2 Starter pack (16 patterns, universal, all on current events)
Coverage: ✅ works on current events · ⚙️ works if an existing option/setting is enabled · 🟡 proxy (exact taps not observable). No pattern needs a new SDK.

| id | Kind | Sketch (inferred steps from §4.8 in *italics*) | Coverage |
|---|---|---|---|
| `crash_after_screen` | journey | crash, grouped by screen; exposure = sessions on that screen | ✅ |
| `retry_loop` | journey | ≥3 failing calls, same method+route, ≤60 s | ✅ (failed calls are always uploaded) |
| `failure_then_exit` | journey | error/crash/failed call (not expected) → *inferred session end* within 60 s, nothing in between; group by screen | ✅ |
| `slow_screen` | journey | ≥2 slow calls on the same screen within 2 min (slow = `network.slow` or duration ≥ project slow threshold) | ⚙️ needs `networkLogScope` = all / slowOnly / errorsAndSlow (default `all`) so successful slow calls are stored |
| `endpoint_broken` | aggregate.ratio | 5xx/timeout/no-response share per route vs baseline (`rollup_route_hour`) | ✅ |
| `new_error_type` | aggregate.new_key | new issue, ≥2 actors or ≥3 events in 1 h (crash: first sight), not ignored | ✅ |
| `traffic_drop` | aggregate.count down | volume ≤30% of hour-of-week, 2 runs, ingest-health guard | ✅ |
| `error_rate_spike` | aggregate.ratio | errors ÷ volume, Poisson, 1 h + 6 h | ✅ |
| `latency_regression` | aggregate.quantile | route p95 / slow_share lift ≥2 (p95 saturates at 3000 ms until L12) | ✅ |
| `release_crash_cluster` | plugin release_health | newest release crash-free vs previous at same adoption age | ✅ |
| `country_failures` | aggregate.ratio | failure share per country vs others, same hour | ✅ country (no ISP) |
| `stuck_loading` | journey | *inferred stuck loading* (§4.8.6) or a project stuck marker such as Egypt's `ui_stuck_loading`; grouped by screen | ✅ (long-duration part ⚙️ with slow-call logging) |
| `empty_after_success` | journey | *inferred empty screen after success* (§4.8.7) → back/exit quickly | ⚙️ needs response size: project `sdk.captureSuccessBodies` on, or `content-length` header present; else "Needs: response size in network logs (project setting)" |
| `repeat_request` | journey | *same request repeated ≥3× within 20 s* (rage-tap proxy) | 🟡 proxy; ⚙️ healthy repeats need `networkLogScope` = all |
| `screen_bounce` | journey | *A→B→A→B within 20 s* (dead/rage-tap and confusion proxy) | 🟡 proxy; ✅ when screen trails are sent |
| `flow_abandoned` | journey | *session ends mid-path* through a picked critical screen, or mid learned flow (T2); weighted after a failure | ✅ (learned flows after T2) |

Optional project pattern (JSON only): `repeat_action` (same action ≥3× in 10 s), only for apps that call `trackAction`.
**Not possible without taps:** exact rage-tap and dead-tap detection. Only the 🟡 proxies are used, and their cards say "inferred from repeated requests/navigation, not taps".

**Cold start:** until a project/group has ≥7 days of baseline, only `coldStart` absolute thresholds apply (stricter: higher minimums). Findings are stored with `learning=true` and hidden by default. After that, per-project hour-of-week baselines take over, per endpoint/screen.

### 4.3 Evaluation
- **Journey (near real time):** inside `_recomputeSessionFriction` (same events, same batch). It builds a normalized `JourneyEvent` (reusing `classifyNetworkFault`, `matchExpectedNetworkResponse`, `normalizeRoute`) and runs one generic `journey.sequence` matcher. Hits are upserted idempotently into `pattern_session_hits` (PK project, pattern, session, hit_key), so re-evaluating the same session never double counts. Caps: 50 patterns/project, 5 steps, last 2,000 events/session, 20 ms CPU per pattern per batch. Exceptions are caught per pattern, and friction still completes.
- **Aggregate + journey findings (every 5 min):** in `DetectionRunner`. Project expected settings are re-applied at finding time (§4.7). Journey share = distinct hit sessions ÷ exposure (`app_sessions` active in the window, or `route_trail @> ARRAY[screen]`). Aggregate patterns read rollup source adapters only (`project_minute`, `project_hour`, `route_hour`, `issue_hour`, `pattern_hits`). All engine SQL uses `SET LOCAL statement_timeout = '5s'`; a timeout skips that pattern for the run and is counted.
- **Windows use receive time**. Hits that arrive >30 min late (offline buffers) feed history but never open a "now" finding.

### 4.4 Findings = episodes, 5-part format
One open row per pattern + dedupe key. It is updated while the trigger holds, resolved after N clear runs, and a new episode can open only after the cooldown. `supersedes` hides duplicates (endpoint_broken hides retry_loop on the same route). Payload: `signal {metric, value, baseline, lift, window, before, after, p}`, `impact {sessions, exposure, share}`, `scope {screen, method, route, role, release, platform, country}`, `breakdown` (slices only when ≥5 sessions), `examples` (≤3 event ids), `hint`, `action`, `defHash`. On screen: **title + severity · signal before→after + window · where · likely cause · action**.

### 4.5 Graceful degradation (capabilities)
A cheap daily job computes `project_capabilities` from the last 24 h of rollups and a small sample of events: `sessions` (≥80% of events have session_id), `screens` (screen.currentRoute present), `actions` (spans with action.name), `network_all` (healthy calls stored, not only aggregates), `slow_calls` (successful slow calls stored → network scope), `actions` (trackAction used), `success_body` or `content_length` (response size visible), `screen_trail`, `route_trail`, `lifecycle_crumbs`, `failure_kind_v11`. There are no SDK-release requirements. A missing item shows as "Needs: enable X in the app's existing SDK config" or "Needs: … (project setting)". A pattern whose `requires` isn't met is shown as "Needs: …" in the Patterns tab instead of running silently with bad data.

### 4.6 Critical screens: chosen by the project from a discovered-screens catalog
**Decision (Mahmoud, Dec 16):** the tool never hard-codes or auto-decides critical screens. Each project chooses them in project settings, and **only from a list of screen names the tool discovered in that project's own events**, so there is no typed free text and no duplicates.

**Discovered-screens catalog** (`project_screens`, T1). Sources:
- ongoing ingest: the journey hook (`journey_runner.dart`) already sees every session's events, so it collects the distinct `screen.currentRoute` values (and `screenTrail[].route` / navigation crumbs) per batch, and upserts them in one statement;
- the onboarding scan (T2) backfills the catalog from the last ~14 days of raw events;
- `app_sessions.route_trail` (066) is a secondary source.

Columns: project_id, canonical_key, display_name, sources text[], first_seen, last_seen, events int, sessions int, alias_of (canonical_key of the entry this is merged into, if any), alias_confirmed bool.

**Normalization** (`normalizeScreenKey`, pure Dart in `packages/scout_models`): trim and collapse whitespace (including non-breaking and Arabic spaces), strip query/fragment, strip a trailing slash, lowercase, percent-decode, and replace route parameters and IDs (`:id`, `{id}`, numeric, UUID, long hex, tokens with `%` + whitespace) with `:id`, using the same segment rules as `isDynamicSegment` in `packages/scout_models/lib/src/route.dart`. **It does not reuse `normalizeRoute` directly**, because that function strips leading host/context segments for network routes and changing it would split existing network issues. One canonical_key per project. `display_name` is the most frequent original spelling (bounded to 120 chars, run through redaction).

**Near-duplicates → suggestions only.** Candidates are pairs whose canonical_key differs by a separator (`_`, `-`, space, case), a trailing `Screen`/`Page`/`View` suffix, a one-character typo (Damerau–Levenshtein distance 1, only for keys ≥6 chars), or singular/plural. A suggestion is shown as "Looks like the same screen: `/login` ↔ `/login_screen`, merge?". **The owner confirms**, and then one entry becomes the alias_of the other. Merging never happens automatically. A project can also un-merge.

**Settings.** `projects.settings.patterns.criticalScreens` = a list of canonical_keys that must all exist in the catalog (server validation rejects anything else). Selecting a canonical entry covers all of its confirmed aliases. Removing a screen from the catalog never happens automatically; a selected screen that hasn't been seen for 30 days is marked "not seen recently".
- API (T1): `GET /projects/<id>/screens?q=` (catalog + merge suggestions), `POST /projects/<id>/screens/merge` / `unmerge` (confirm or undo), `GET/PUT /projects/<id>/patterns/critical-screens`.
- Dashboard (T1): Settings > **Critical screens**: a searchable multi-select over the catalog (name, last seen, sessions), the merge suggestions with Confirm/Dismiss, and a note "The tool never decides this for you".

**How patterns use it.** Severity rule `critical: true` (boost), and the optional predicate value `"$screen.critical"` in a step, for example flow abandonment on a critical screen. The abandoned-flow part of the session outcome (§5.4) uses critical screens when the project has chosen any. If the project hasn't chosen any yet, there is no severity boost and the abandoned-flow test falls back to non-terminal screens. Nothing is invented by the tool. **T3 reuses this catalog:** role mapping for screens runs over canonical keys (aliases resolved), so roles are suggested once per screen.

### 4.7 Project settings always win (expected is never a problem)
**Decision (Mahmoud, Dec 16):** anything a project configured as expected (expected responses, status-class overrides/taxonomy, issue ignore rules and ignored/muted issues) is **never shown or counted as a problem** by any starter pattern, candidate, onboarding scan, backtest or shared/generalized pattern, **including in shadow**. Unconfigured failures are still shown.
- **One place:** a project-aware `isProblemSignal` (`JourneyContext`) used by the matcher, aggregate evaluator, tokens, outcomes, noise and backtest. It loads the project's **current** settings every run/chunk, so a rule added today applies to old data in the scan and backtest too.
- **Configured expected events** are dropped before matching, so they can't be a step, a failure, a hit or part of a count. For aggregate patterns, rollup counts that include them are corrected at read time: per route, from the raw events of the last ~14 days, or by the `expected` column in `rollup_route_hour` for route patterns. Correction is best-effort outside raw retention, and the card says so.
- **Findings fully explained by expected signals** are never created. An open finding becomes `resolved` with reason `expected_by_settings` on the next run after the owner adds a matching rule.
- **Ignored/muted issues** and `IssueRules` matches are excluded the same way (including in new_error_type and the scan clusters' "top problems").
- **EPA example:** the `empCardImageM` 404 is configured expected → excluded everywhere. The `empCardImageM` **no-response timeouts** are not configured → they stay visible as real failures, and they are excluded only if/when the project adds them to its settings. The noise step (§5.5) may suggest a rule, but only the owner can confirm it into settings.
- **Shared library:** a shared shape carries no origin-project settings. On every project it runs under that project's own expected settings through the same gate.

### 4.8 Server-side inference layer (no new SDK events)
A pure module `packages/scout_models/lib/src/session_inference.dart` (T1) turns one session's stored events, screen trail and breadcrumbs into **derived session steps** that patterns can match like normal events. Derived steps are computed on read (friction worker / scan), never written back as events, and never add reads. Thresholds live in `settings.patterns.inference` with defaults below. Inferred steps carry `inferred: true` and a `confidence` (`high`/`low`) shown on the card.

1. **Session timeline.** Per session, merge stored events (time-ordered, heartbeats excluded) with `screenTrail` steps (each a `screen_view` with enter time, dwell, `navigationType`) and breadcrumbs (navigation, action, network, lifecycle). De-duplicate identical navigation steps seen in several events' trails.
2. **Inferred session end.** The session is ended if an `end` event exists, or `app_sessions.ended_at` is set (sweep close after 5 min idle). End time = the `end` time, else the **last activity** (last event or last trail step). End kind: `closed` (end event without `background_timeout`), `background` (end `background_timeout`, or last lifecycle crumb "App backgrounded" with no later "App foregrounded"), `idle` (sweep close), `killed_or_unknown`. An end is **final** only after `inactivityGap` (default 30 min) without new events, so a backgrounded app that returns does not count as an exit. `failure_then_exit` and all "→ exit" rules use this inferred end.
3. **Screen bounce (tap-frustration proxy).** Screen sequence A→B→A→B (or A→B→A) within `bounceWindow` (default 20 s), with ≥2 returns → derived `bounce@A`.
4. **Repeated request (retry proxy).** Same method+route called ≥3 times within 20 s, success or failure → derived `repeat_request`. If the repeats are failures it is the `retry_loop`; if successes, it suggests repeated tapping or polling.
5. **Repeated action.** Same `action.name` (span or action breadcrumb) ≥3 times within 10 s → derived `repeat_action`. Only where the app calls `trackAction`.
6. **Stuck loading.** On screen S, after entering S (or after a user action on S): a request from S that gets **no response**, **times out**, or lasts ≥ `stuckMs` (default 10 s, or the project's slow threshold if larger), AND within `leaveSec` (default 30 s) the user leaves: inferred end, back navigation (`navigationType: pop`), or navigation away from S **without** a following successful forward step. Also any error/crash whose message matches a project-specific stuck marker (default list includes Egypt's `ui_stuck_loading`; configurable per project in `settings.patterns.inference.stuckMarkers`). Confidence high when an explicit marker or a timeout exists, low when only a long duration exists.
7. **Empty screen after success.** A 2xx call from S whose response is **empty or tiny**: body `[]`, `{}`, `null`, `""`, or JSON with an empty list/data field, or body length ≤ `emptyBytes` (default 20), or response header `content-length` ≤ `emptyBytes`. Then the user goes back, exits or moves on within `leaveSec` (30 s) without another successful call on S. **Only when the response size is visible:** success bodies are kept only if the project setting `sdk.captureSuccessBodies` is on, otherwise only `content-length` headers if present. If neither is available, the pattern is shown as "Needs: response size in network logs (enable *capture success bodies* in project SDK settings)", a config change, not a release. Privacy: bodies are inspected in memory only for length/emptiness; nothing from bodies is stored in hits or findings.
8. **Flow paths.** T1 uses paths through the project's **picked critical screens** (§4.6): a session that reaches a critical screen, does not reach a later screen that good sessions normally reach after it (learned in T2), and ends → `flow_abandoned`. Weight higher when the last signal before the end is a failure. If no critical screens are picked, flow abandonment uses non-terminal screens (as before).
9. **Offline filter.** Derived failures that happen while "Went offline" is the latest connectivity crumb, or with client-side kinds (`device_offline`, `no_route`), are tagged `offline: true`; patterns may exclude them (default: excluded from stuck/retry findings, still counted in country failures).

**Learned from history (T2, onboarding scan):**
- **Common flows:** from session screen paths (`route_trail` + trails) of ~14 d, mine frequent paths (prefix-tree / sequential pattern mining with minimum support ≥2% of sessions, max length 6), and for each screen its **usual next screens** and **usual completion screens** (where good sessions go next). Stored per project in `project_flows` (aggregates only). Used for "abandoned mid-flow": a session ends on a screen that is not a usual completion screen for the flow it was in, and the next-step probability from good sessions is high. The abandoned-flow outcome in contrast mining (§5.4) uses this instead of the plain non-terminal rule.
- **Baselines for inferred signals:** typical dwell per screen (median + MAD), typical response size class per route (empty vs non-empty share), typical request repeats per screen, so the proxies use per-project norms instead of fixed thresholds once 7 d exist.
- **Project-specific stuck markers:** error clusters (§5.3) whose messages contain "stuck", "loading", "timeout" and that precede exits are proposed as stuck markers for the owner to confirm.

**Honest limits:** exact rage taps and dead taps are **not observable**; only the proxies above (repeated requests/actions, bounces). Render time is not observable (dwell ≠ render). "Loading"/"empty" states are inferred from requests, durations, responses and navigation, never known directly. Lifecycle signals are only visible when a later event carries the breadcrumb.

## 5. Layer 2: onboarding scan
Session mining covers the **existing ~14 days of raw routine events; retention is not changed** (decision, Dec 16). Rollups/issues extend the window to 30 d for baselines, incidents and clusters.

A resumable background job per project (`onboarding_scans` row with state + cursor). It is started from the dashboard ("Scan last 30 days") or automatically for a new project with history. It runs only in an **off-peak window** (default 01:00–06:00 Asia/Kuwait, configurable), with lock `onboarding-scan`, one project at a time.

### 5.1 Cost rules (Postgres-safe)
- Rollups first: baselines and incidents come only from rollup tables (cheap, indexed).
- Raw events are read in **1-hour chunks** per project (`project_id = @p AND occurred_at >= @a AND occurred_at < @b AND NOT is_heartbeat` on `events_p_project_time_nohb`/`events_project_time`), selecting only needed columns plus `screen.currentRoute`, `network.failure.kind`, `action.name` and `friction.kind` from the payload. `statement_timeout 5s` per chunk. On a timeout the chunk splits to 15 min; if it still times out, it is skipped and recorded. A 200 ms pause between chunks.
- **Sampling:** keep **all bad sessions** and a uniform sample of good ones (max 3,000 good/day). Statistics are reweighted by the sampling rate.
- Memory: per-session token sets only (not payloads), with a cap of 200 tokens/session.
- Expected size: EPA ~16k events/day, Egypt ~28k/day → 14 days ≈ 0.2–0.4 M rows read in ~340 chunks. Minutes, off-peak.

### 5.2 (a) Baselines
Per project × group (route, screen, country) × hour-of-week: median + MAD of the rates the starter pack uses, from rollups (30 d or whatever exists). Stored in `pattern_baselines`, so new patterns skip cold start for groups with enough history.

### 5.3 (b) Error fingerprint clusters
For issues seen in the window, the scan computes a **scan key** = `normalizeMessage(title)`, then strips any remaining digits, hex/uuid/base64-like tokens (≥16 chars), emails/phones and URL query strings, then adds type + top in-app frame (`stackCulpritFromTrace`). Issues sharing a scan key form a cluster. Output: "37,197 open issues → N clusters; top clusters by sessions affected", plus **merge suggestions** (no automatic regroup; regroup is NO-GO).

### 5.4 (c) Contrast mining (bad vs good sessions), in simple words
1. **Session outcome.** *Bad* = has a crash, OR ended ≤60 s after an error/failed call (not expected), OR (if the project has chosen critical screens, §4.6) ends on one of its **critical screens** right after a failure (abandoned flow); if none are chosen, ends on a non-terminal screen right after a failure instead (a "terminal" screen is the most common last screen of good sessions), OR *abandoned mid-flow* (learned flows / critical-screen paths, §4.8). Session end = the inferred end (§4.8.2). Configured-expected failures never make a session bad (§4.7). *Good* = ended normally, no error in the last 60 s, duration ≥30 s. Anything else is neutral and ignored.
2. **Tokens.** Each event becomes a short token without data: `crash@/screen`, `err:<cluster>`, `fail:POST /route:receive_timeout`, `http:GET /route:5xx`, `slow:/route`, `screen:/checkout`, `action:pay`, `friction:rage_click` (only if ever present), plus derived tokens `stuck@/screen`, `empty@/screen`, `repeat:/route`, `bounce@/screen`, `flow_abandoned:<flow>`, `offline` (from breadcrumbs).
3. **Candidates.** Single tokens and **ordered pairs** (A then B within 60 s). Triples only when both pairs are already significant, which keeps the search small.
4. **Stats per candidate X:** n_X = sessions with X; bad_X = bad sessions with X. *Support* = bad_X ÷ bad. *Confidence* = bad_X ÷ n_X. *Lift* = confidence ÷ overall bad rate. Significance = Fisher exact test (or χ² when all cells ≥5) with **Benjamini–Hochberg FDR 1%** across all candidates. Keep when n_X ≥20, bad_X ≥10, lift ≥2, FDR passes, and X appears on ≥3 different days (so one bad hour can't drive it). Rank by **excess bad sessions** = bad_X − n_X × overall bad rate (real impact, not just ratio).
5. **Redundancy:** drop a pair if a single token explains it (pair lift ≤ 1.1 × the best single-token lift).
6. **Output:** each survivor becomes a `journey.sequence` JSON with `status: candidate`, `origin: mined` and its stats (support, confidence, lift, q-value, excess). The owner can promote it to shadow with one click.

### 5.5 (d) Noise suggestions ("probably expected")
A network/error token is suggested as **expected** when it is frequent (on ≥80% of days, coefficient of variation ≤0.5) AND does not change session outcome (lift CI 95% contains 1 and |lift − 1| ≤0.1) AND the session continues normally after it (next event within 60 s is not an error and the session doesn't end). Suggestions come with the numbers and a one-click "Add expected rule" that pre-fills the existing Settings expected-response form. **Never auto-hidden.** No-response failures (transport/timeout) get suggested only if they also pass the outcome test, and the card says "No response from server" clearly. Tokens already covered by the project's expected settings are skipped (nothing to suggest). Example: the EPA `empCardImageM` 404 is already configured, so it is not suggested. The `empCardImageM` no-response timeouts are suggested only if they pass the outcome test, and they are excluded only after the owner confirms a rule into settings.

### 5.6 (e) Past incidents + backtest
From `rollup_project_hour`/`rollup_route_hour` over 30 d, a robust z (|x − median| ÷ (1.4826·MAD)) ≥4 vs hour-of-week on error rate, crash rate, volume (drop) or route failure share. Consecutive hours merge into one incident. Incidents are written to `incident_labels` with `source='scan'`, `confirmed=false` (the owner confirms). Then every starter pattern (aggregate ones over rollups; journey ones over the sampled sessions) is **replayed** and the scan reports per pattern: incidents caught, minutes earlier than the peak, false findings per week. Journey replay is limited to the days that still have raw events (~14 d on prod).

### 5.7 Onboarding report
Stored in `onboarding_reports` (JSON, aggregates only) and shown at `/p/:projectId/labs/onboarding`:
1. Health summary (30 d): sessions, bad-session rate, crash-free, top routes by failures.
2. **Top problems** by excess bad sessions (from clusters + candidates + starter findings in replay), each in the 5-part format.
3. Suggested patterns (candidates) with stats and "Try in shadow".
4. Probably-expected noise with "Add expected rule".
5. Past incidents and which patterns would have caught them.
6. Available signals for this project + config hints ("Enable *capture success bodies* in project SDK settings to unlock empty-after-success"); learned flows summary.
7. Discovered screens count + the link to Settings > Critical screens ("12 screens found; choose which are critical").

## 6. Layer 3: per-project training
- Every starter/candidate/shared pattern runs `shadow` per project. Findings appear only in Labs > Problems.
- Feedback buttons map to the existing DB labels: **Useful** = `real`, **Not useful** = `false_alarm`, **Not actionable** = `not_actionable`, **Duplicate** = `duplicate`, plus an optional reason (≤200 chars, redacted). History goes in `problem_feedback`.
- **Precision** per project × pattern@version over a rolling 14 d = useful ÷ (useful + not useful + not actionable); duplicates excluded (**decision: "Not actionable" is a miss**).
- **Eligible** (confirmed) = precision ≥0.8 AND ≥10 labeled findings AND ≥14 days on the same version (+ backtest caught ≥1 incident if any confirmed incidents exist). Shown as a badge only. **No alerts**; a version bump resets the clock.
- **Noisy** = >20 findings/day (3-day average) → suggested to tune or disable.
- Owner can tune per project (overrides: status, minSample, trigger, severity, exclude.where, cooldown). Any logic change bumps the version.

## 7. Layer 4: semantic roles + shared library
- **Roles** (fixed list v1): `auth`, `onboarding`, `home`, `search`, `listing`, `detail`, `booking`, `payment`, `checkout`, `upload`, `profile`, `settings`, `notifications`, `support`, `other`.
- **Mapping** in `project_roles` (project, kind screen|endpoint, key, role, source heuristic|owner, confidence, confirmed). Screen keys come from T1's discovered-screens catalog (§4.6), canonical with aliases resolved; endpoint keys come from `rollup_route_hour.route`. Heuristics: token dictionaries over route/screen names in EN + AR transliteration (login|signin|auth|otp|verify → auth; book|appointment|reserve|slot|mawid → booking; pay|payment|checkout|invoice|cart → payment; search|find|query → search; upload|image|photo|attachment|scan|ocr → upload; profile|account|me|user → profile; home|dashboard|main|root → home…). Plus position hints (the first screen after launch is home or auth). Suggestions are **heuristic only (no LLM for now)**. The owner confirms in Settings > Labs > Roles.
- **Generalize:** a project pattern that is eligible (§6) is converted by replacing literal screens/routes with `$role.X` when they are confirmed-mapped (if any literal has no role, it can't be generalized). Project-specific ids, thresholds tied to volume and message regexes are dropped, and minSample is kept relative (shares, not counts). Result: a `shared_patterns` row (shape only).
- **Trial:** shared patterns run in shadow on **every other project** that has the needed confirmed roles + capabilities (no opt-in toggle, decision Dec 16). They use that project's existing data, and each project still controls its own expected settings (§4.7). Each trial also runs a backtest on that project.
- **Promotion:** eligible on ≥3 projects (each by §6's rule) → status `promoted`. The catalog then serves it as part of the global starter pack. `bin/export_shared_patterns.dart` writes it as a JSON file for a repo PR, so git stays the source of truth. A demotion rule applies when precision drops below 0.6 on ≥2 projects.
- **What crosses projects:** event kinds, roles, step structure, windows, relative thresholds, aggregated precision per project (numbers only). **Never** data, event ids, messages, routes of the origin project, or anything about users.

## 8. Names and hints: deterministic templates (no LLM)
**Decision (Mahmoud, Dec 16): no LLM for now.** Candidate and starter patterns get names, root-cause hints and recommended actions from fixed bilingual templates (Arabic + English), built from the pattern shape, roles and aggregate numbers. The dashboard shows the language that matches its locale. Storage keeps both (`title_en/title_ar`, `hint_en/hint_ar`, `action_en/action_ar`) in the finding payload. _Future (not in scope): a pluggable naming/explaining helper could be reconsidered later. Detection would stay statistical regardless._

## 9. Storage (new migrations; next free numbers after 066, 064 unused; renumber if the pre-UI tasks add migrations first)
- **T1 `067_smart_detector_engine.sql`:** `pattern_session_hits`; `detected_problems` + columns (pattern_id, pattern_ver, def_hash, origin, dedupe_key, first/last_detected_at, resolved_at, runs, clear_runs, learning, suppressed_by) + partial unique open-episode index; `problem_feedback`; `project_patterns` (project-scoped definitions: candidate/custom/overrides with status, origin, stats jsonb, created_at); `project_capabilities` (project_id PK, caps jsonb, computed_at); `project_screens` (§4.6: project_id, canonical_key, display_name, sources, first_seen, last_seen, events, sessions, alias_of, alias_confirmed; PK (project_id, canonical_key)).
- **T2 `068_onboarding_scan.sql`:** `project_flows` (project_id, flow_id, path text[], support, sessions, completion_screens text[], computed_at); `onboarding_scans` (id, project_id, status queued|running|paused|done|failed, window, cursor, progress, stats jsonb, error), `onboarding_reports` (scan_id, project_id, report jsonb, created_at), `pattern_baselines` (project_id, metric, group_key, how_slot smallint, median, mad, n, computed_at; PK project+metric+group+slot), `error_clusters` (project_id, scan_key, issue_ids text[], sessions, events, first/last_seen), `noise_suggestions` (project_id, token, stats jsonb, status suggested|accepted|dismissed); `incident_labels` + `source TEXT DEFAULT 'manual'`, `confirmed BOOLEAN DEFAULT TRUE`, `metric TEXT`.
- **T3 `069_semantic_roles.sql`:** `project_roles`, `shared_patterns` (id, version, shape jsonb, origin_project_count, status candidate|trial|promoted|demoted, created_at), `shared_pattern_trials` (shared_id, project_id, status, precision, labeled, eligible_at). No origin project data inside `shape`.
- Retention: hits 14 d; findings 180 d; scans/reports 180 d; added to `ScoutStore.purgeOperationalTables`.

## 10. Privacy
- The engine and scan never store or output user ids, install ids, IPs, emails, names, tokens or raw messages. `session_id` (random SDK id) lives only in `pattern_session_hits` (14 d) for idempotency and is never returned by the API.
- Reports and findings: counts, rates, routes/screens, release/platform/country slices only when ≥5 sessions. Example event ids are visible to authorized members only.
- Hint text and issue titles pass through server redaction (L1) and `safeText` (L4) before display.
- The shared library moves shapes only: event kinds, roles, windows, relative thresholds and aggregate numbers. No raw data, IDs, messages, origin routes or users.

## 11. Rollout
| Step | What | Prod |
|---|---|---|
| T1 merged | engine + starter pack in shadow, Labs > Problems feedback | `PATTERNS_ENABLED=false` by default. Mahmoud enables it after R0/R15/R7/R3 are deployed and 044/066/067 applied, then watches the 48 h guardrails: `session_dirty` backlog flat, friction batch time +<20%, runner <30 s |
| T2 merged | onboarding scan + report | Run once per app off-peak (EPA first), review the report together |
| 2–4 weeks of labeling | eligible badges appear | still no alerts |
| T3 merged | roles + shared library | automatic for every project (shape only); needs ≥3 projects for promotion (today EPA + Egypt, so promotion waits for a 3rd app such as Mowassel/Mawid) |
| Later, separate feature | alerting from eligible patterns | — |

## 12. Decisions (Mahmoud, 2026-12-16) and remaining questions
**Decided:**
1. **Critical screens:** each project chooses them in Settings, only from the normalized, deduplicated list of screens discovered in its own events. Near-duplicates are merged only as owner-confirmed suggestions. Patterns reference them through severity boost and the `"$screen.critical"` predicate, and flow abandonment uses them (§4.6).
2. **Session mining** stays on the existing ~14-day raw retention; no retention change.
3. **Project settings always win:** anything configured as expected is never shown or counted as a problem anywhere, shadow included. Unconfigured failures are still shown. EPA: the `empCardImageM` 404 is excluded; the no-response timeouts stay visible until the project adds them to its settings. Noise suggestions stay owner-confirmed (§4.7).
4. **Shared library:** no opt-in toggle. It uses existing project data directly, and only pattern shapes cross projects. **No LLM for now**; heuristic roles and deterministic AR/EN templates.
5. **"Not actionable" counts as a miss.** Eligible = precision ≥0.8 with ≥10 labels over 14 days.
6. **No new SDK releases** (Dec 16): the apps keep sending what they send today. The server infers session end, flows, stuck loading, empty screens and tap frustration from existing events (§2.1, §4.8). Config-only changes to existing SDK/project options may be suggested.

**Open:** none.

## 13. Error handling
- Invalid pattern JSON is logged and skipped; the server never crashes.
- Journey evaluation is isolated per pattern (try/catch, 20 ms CPU cap per pattern per batch). Failures are counted; friction still completes.
- Engine SQL uses `SET LOCAL statement_timeout = '5s'`. A timeout skips that pattern or chunk and is counted. T2 splits a timed-out 1 h chunk to 15 min, then skips and records it.
- `PATTERNS_ENABLED=false` (default): no pattern code runs; legacy detectors write as today.
- Flag on but `patternsReady` false: skip pattern work until migration 067 is applied.
- Configured-expected events never match, count, or hit. An open finding that becomes expected resolves with `expected_by_settings`.
- Missing capabilities show `Needs: …` and do not run the pattern on bad data.
- Critical-screens PUT accepts only catalog canonical keys. Merge is owner-confirmed.
- New tables and APIs never return session ids, user/install ids, IPs, emails, or raw messages. Response bodies are inspected in memory for emptiness/length only.
- Nothing in this feature calls `NotificationService` or any outbound channel.
- T2 never modifies `events`, `issues`, or rollups. Pause/cancel is honored between chunks; resume uses `cursor`.
- T3 shapes are rejected if they contain origin routes, screens, ids, or messages.

## 14. Testing
- **T1 pure:** model/validator; matcher (expected 404 hidden, timeout not hidden); journey evaluator hit/miss + determinism; `normalizeScreenKey` + merge suggestions; session inference (killed app, background timeout, stuck loading, empty-after-success, bounce, repeat request).
- **T1 catalog:** 16 starter files valid; ≥2 hit + ≥2 miss fixtures each; EPA expected 404 = miss; same route no-response/timeout ×3 = hit until configured expected.
- **T1 DB/API/UI:** migration on empty DB and on 066; hits idempotent; one session with 3 failing calls + end → 1 `retry_loop` + 1 `failure_then_exit`; episode runs/resolve/cooldown; cold start; feedback + precision; flag off leaves legacy detectors unchanged; screens catalog PUT unknown key → 400; Problems cards + Patterns tab; Critical screens picker has no free-text field.
- **T2:** tokens/outcomes/miner/FDR/noise/clusters/incidents pure tests; scan end-to-end, resume, cancel, timeout split; expected-precedence; screens backfill; learned flows; report JSON has no identifiers.
- **T3:** role heuristics; generalizer drops literals; promotion at 3 projects not 2; demotion; shared trial respects the trial project's expected settings; AR/EN templates; roles UI.
- Commands: `dart analyze` + `dart test` in touched packages; `dart test -t db` against the dev compose DB; `flutter test` for dashboard changes.

## 15. Delivery
1. Stash unrelated WIP on `feat/scout-accuracy-improvements`.
2. Branch `feat/smart-detector-t1` and implement T1 only (engine, starter pack, inference, expected gate, screens catalog, Problems training UI). `PATTERNS_ENABLED` stays false.
3. After T1, branch T2 (onboarding scan + report).
4. After T2, branch T3 (roles + shared library).
5. No alerts, no LLM, no new SDK, no retention change.
