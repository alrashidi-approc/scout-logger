# Scout accuracy improvements — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make Scout issue grouping, severity, and crash/network classification accurate enough that per-app reports are trustworthy (validated against EPA kuwait + Egypt Consualte noise).

**Architecture:** Fix classification on the server + shared models first (`eventFingerprint`, `computeIssueSeverity`, `classifyNetworkFault`, issue list filters), then dashboard labels/filters, then report digests so engineering reports stop ranking transport volume as top “bugs.” SDK fingerprint changes (if still sending v1 tags-based fingerprints) live in **scout_logger_plus** and must stay compatible with server `v2:` fingerprints.

**Tech Stack:** Dart server (`apps/server`), `packages/scout_models`, Flutter dashboard (`apps/dashboard`), optional follow-up in scout_logger_plus.

**Evidence (2026-12-10):**

| Project | id | What confirms Scout gaps |
|---------|----|--------------------------|
| EPA kuwait | `28192a25ec4aa1644c9f18bfd2fcee5e` | Transport INFO+HIGH; PlatformException 2003 / Invalid image data split 4–5+ ways; crash filter shows ERROR tags |
| Egypt Consualte | `b527365f926f55c3988c17d66d5d5b2a` | `ui_stuck_loading` + `TimeoutException` split into many issues; Crash tab lists TimeoutException as ERROR+HIGH; app-version transport INFO+HIGH; **36,915 open / 5,035 new** partly grouping explosion; real Critical remains null-check (24.3k) |

## Global Constraints

- Prefer extending existing helpers over new layers (`eventFingerprint`, `computeIssueSeverity`, `classifyNetworkFault`, report_service).
- Shared JSON / fault enums → `scout_models`, then server + dashboard.
- Do not break existing stored issue rows: fingerprint scheme already versions with `v2:` prefix; keep quiet-old-row behavior.
- Network “expected” overrides and issueRules ignores must keep working.
- Every task ships with tests in the matching `apps/server/test` / `packages/scout_models/test` / `apps/dashboard/test` tree.

---

## Problem → improvement map

| # | Problem (observed) | Improvement | Primary code |
|---|-------------------|-------------|----------------|
| 1 | Same exception → many issues | Normalize messages (PlatformException codes, drop noise); tighten stack frames used in hash | `apps/server/lib/util/ids.dart` `eventFingerprint` + `normalizeMessage` |
| 2 | Transport / NET volume ranked HIGH | Severity must not treat high-volume network transport like crashes; downgrade or separate “ops noise” | `apps/server/lib/util/insights.dart` `computeIssueSeverity` |
| 3 | Transport shown as INFO + HIGH | Align level / severity / faultClass for network issues in list API + dashboard | `issueLevel` + store issue enrichment |
| 4 | Crash filter ≠ true crashes | Crash filter = `type == crash` (fatals), not ERROR-tagged PlatformExceptions / TimeoutExceptions | list_issues filters + dashboard Issues screen |
| 5 | Reports elevate transport as top bugs | Engineering report ranks actionable app defects; network transport in its own bucket or lower weight | `apps/server/lib/reports/report_service.dart` + `balancedTopIssues` |
| 6 | Sibling issues different P3/P4/MEDIUM | Single severity function + stable inputs; document in UI | `_issueSeverity` in `scout_store.dart` |
| 7 | Hide-noise exists but All list still flooded | Default engineering views exclude non-issueWorthy / expected network; keep raw All for power users | issue list defaults + `issueWorthy` from fault info |

---

## File map

| File | Role |
|------|------|
| `apps/server/lib/util/ids.dart` | `eventFingerprint`, `normalizeMessage`, stack helpers |
| `apps/server/lib/util/insights.dart` | `computeIssueSeverity` |
| `apps/server/lib/store/scout_store.dart` | Issue list, `_issueSeverity`, crash/type filters |
| `packages/scout_models/lib/src/network_fault.dart` | `classifyNetworkFault` (transport = critical today) |
| `apps/server/lib/reports/report_service.dart` | Executive / engineering digest ranking |
| `apps/dashboard/lib/utils/issue_view.dart` | `issueLevel` display |
| `apps/dashboard/lib/screens/issues_screen.dart` | Crash / filter UX |
| `packages/scout_logger_plus` (other repo) | Client fingerprint if still tagging-based |

---

### Task 1: Normalize error/crash fingerprints

**Files:**
- Modify: `apps/server/lib/util/ids.dart` (`normalizeMessage`, `eventFingerprint`)
- Test: `apps/server/test/ids_test.dart` (create if missing) or extend nearest fingerprint tests

**Acceptance:**
- `PlatformException(Error 2003, …)` with different trailing text → **same** fingerprint when code + type match.
- `Invalid image data` with different tags/versions → **same** fingerprint (tags must not enter hash).
- Network fingerprint stays method + route only (unchanged).
- Existing `v2:` rows stay; document any new `v3:` only if hash inputs change incompatibly.

- [x] **Step 1:** Add failing tests for 2003 / Invalid image data collapse cases.
- [x] **Step 2:** Implement message normalization (strip plugin suffixes, keep exception type + code).
- [x] **Step 3:** Run server tests; commit.

---

### Task 2: Severity that doesn’t inflate network transport

**Files:**
- Modify: `apps/server/lib/util/insights.dart` `computeIssueSeverity`
- Modify: `apps/server/lib/store/scout_store.dart` `_issueSeverity` call site (pass issue type / faultKind)
- Test: `apps/server/test/insights_test.dart`

**Acceptance:**
- High event-count **transport** network issue → not automatically `high` unless crashes or clear server_error policy says so.
- True `crash` type still gets crash boost.
- Reasons string explains “network transport” vs “crash”.

- [x] **Step 1:** Failing tests: 30k-event transport → medium/low; 20-user crash → high/medium as designed.
- [x] **Step 2:** Extend `computeIssueSeverity` with `issueType` / `faultKind` (or `isNetworkTransport`).
- [x] **Step 3:** Wire store; run tests; commit.

---

### Task 3: Crash filter = real crashes

**Files:**
- Modify: issue list filter in `scout_store.dart` / event filters
- Modify: `apps/dashboard/lib/screens/issues_screen.dart` (crash tab/filter copy)
- Test: `apps/server/test/db/list_issues_test.dart`

**Acceptance:**
- Filter `crash` returns only `type == crash` (or equivalent stored kind).
- ERROR-level `PlatformException` appears under Errors, not Crashes.
- Dashboard label clarifies “Fatal crashes” vs “Errors”.

- [x] **Step 1:** Failing list_issues test with mixed crash + error rows.
- [x] **Step 2:** Fix SQL/filter; update dashboard copy.
- [x] **Step 3:** Run tests; commit.

---

### Task 4: Network level / severity display consistency

**Files:**
- Modify: `apps/dashboard/lib/utils/issue_view.dart` `issueLevel`
- Modify: server issue payload enrichment if level is stored/returned wrong
- Test: `apps/dashboard/test/issue_rules_test.dart` or new `issue_view` test

**Acceptance:**
- Transport failure is not shown as calm INFO while severity badge says HIGH.
- Prefer: level reflects fault (error/warning) OR severity is capped for transport — pick one rule and apply everywhere.

- [x] **Step 1:** Snapshot current EPA-like fixture (INFO + HIGH) → failing expectation.
- [x] **Step 2:** Align level + severity rules; commit.

---

### Task 5: Engineering report ranking

**Files:**
- Modify: `apps/server/lib/reports/report_service.dart` (`_executiveSections`, `balancedTopIssues`)
- Test: `apps/server/test/report_service_test.dart`

**Acceptance:**
- Engineering audience top issues prefer crashes + app exceptions over raw transport volume.
- Ops audience may still highlight transport / connectivity.
- Document ranking rule in report section subtitle.

- [x] **Step 1:** Failing test: digest with huge transport + smaller crash → crash ranks higher for engineering.
- [x] **Step 2:** Implement weighting; commit.

---

### Task 6: Default “signal” vs “All” issue views

**Files:**
- Modify: issues list API defaults and/or dashboard default filter
- Use: `issueWorthy` / `operationalError` from `network_fault.dart` + project expected-network rules

**Acceptance:**
- Default engineering Issues view hides non-issueWorthy / expected network when “Hide noise” or a new “Signal” default is on.
- “All” still shows everything for debugging Scout itself.

- [x] **Step 1:** Tests for default filter behavior.
- [x] **Step 2:** Wire defaults; commit.

---

### Task 7 (follow-up repo): SDK fingerprint parity

**Repo:** scout_logger_plus (not this tree’s source of truth)

- [ ] Confirm client `buildFingerprint` does not include volatile tags.
- [ ] Prefer server fingerprint on ingest when payload is complete; avoid dual divergent hashes.
- [ ] Release note for app teams after server Tasks 1–3 deploy.

---

## Out of scope (later / other plan)

- Full per-app “improvement report” product feature (new report type) — do **after** Tasks 1–5 so numbers aren’t lying.
- Auto-filing tickets into EPA / Egypt app repos.
- Changing EPA app code (see `docs/agents/plans/epa-kuwait-app-fix-handoff.md`).

---

## Suggested order

1 → 3 → 2 → 4 → 5 → 6 → 7  

Fingerprints + crash filter first (clean identity), then severity/display, then reports/defaults.

## Validation projects

Re-check after deploy:

1. **EPA kuwait** — siblings for 2003 / Invalid image data collapse or stop growing; All-list HIGH not mostly empCardImageM transport; crash count toward true fatals.
2. **Egypt Consualte** — `TimeoutException` / `ui_stuck_loading` stop multiplying; Crash filter excludes ERROR-only timeouts; open/new issue growth slows; engineering Critical still surfaces null-check (real) without drowning in transport siblings.

App handoffs (out of Scout scope):  
`docs/agents/plans/epa-kuwait-app-fix-handoff.md` · `docs/agents/plans/egypt-consulate-app-fix-handoff.md`
