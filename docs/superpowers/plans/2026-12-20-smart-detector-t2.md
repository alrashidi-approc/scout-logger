# Smart Detector T2 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship Layer 2 of the smart detector: a resumable off-peak onboarding scan that learns baselines, clusters errors, mines contrast patterns, suggests noise, finds past incidents, backfills the screens catalog, writes learned flows, and shows a first-day report. `PATTERNS_ENABLED` stays false.

**Architecture:** Pure Dart miners live under `apps/server/lib/scan/` (no DB). A chunked `OnboardingScanJob` reads rollups first, then raw `events` in 1-hour windows, reuses T1 `buildJourney` / `isProblemSignal` / `inferSessionSteps`, and writes only scan tables. Dashboard adds Labs > Onboarding. Learned flows feed T1 `flow_abandoned` after a successful scan.

**Tech Stack:** Dart 3.5, Shelf, PostgreSQL, Flutter Web, `package:test`, `flutter_test`.

**Spec:** `docs/superpowers/specs/2026-12-19-smart-detector-design.md` (same text as `docs/smart-detector-design.md`). T2 is spec §4.8 (learned flows), §5, §9 T2 migration, §10, §13 T2 rules, §14 T2 tests, §15 step 3. `smart-detector-tasks/` is not in the repo; this plan follows those sections.

## Global Constraints

- Implement T2 only. Do not start T3 (roles / shared library).
- Branch: `feat/smart-detector-t2` from `feat/smart-detector-t1` after T1 files are committed. Do not implement T2 on a dirty T1 tree mixed with unrelated WIP.
- `PATTERNS_ENABLED=false` by default. Flag off: no scan job, no scan writes, T1 pattern code stays off, legacy detectors write as today.
- Flag on but `scanReady` false: skip scan work until migration 068 is applied. Flag on but `patternsReady` false: skip scan too (T1 tables required).
- No new SDK releases. Infer from events apps already send.
- No LLM. Names/hints stay fixed AR+EN templates.
- No outbound alerts. Nothing in this feature calls `NotificationService`.
- No retention change. Session mining uses existing raw events (~14 d on prod). Rollups/issues cover 30 d.
- Configured expected events never match, count, hit, make a session bad, or appear as a noise suggestion.
- T2 never modifies `events`, `issues`, or rollups. Pause/cancel is honored between chunks; resume uses `cursor`.
- Engine/scan SQL: `SET LOCAL statement_timeout = '5s'` via `ScoutDb.timed('5s', ...)`. A 1 h chunk that times out splits to 15 min; if 15 min still times out, skip and record it. 200 ms pause between chunks.
- Reports, findings, and APIs never return session ids, user/install ids, IPs, emails, or raw messages.
- Response bodies inspected in memory for emptiness/length only.
- Noise suggestions stay owner-confirmed. Never auto-hide. Never auto-write expected settings.
- Merge suggestions stay owner-confirmed (T1). Scan only backfills `project_screens`.
- Scan window default 01:00–06:00 Asia/Kuwait. Lock `onboarding-scan`. One project at a time.
- Sampling: keep all bad sessions; uniform sample of good sessions, max 3000 good/day. Reweight stats by sampling rate.
- Memory: per-session token sets only, cap 200 tokens/session.
- Candidates: `status: candidate`, `origin: mined`. They do not run until the owner promotes them to `shadow`.
- Hits retention 14 d; findings 180 d; scans/reports 180 d; added to `ScoutStore.purgeOperationalTables`.
- Commands: `dart analyze` + `dart test` in touched packages; `dart test -t db` against the dev compose DB; `flutter test` for dashboard changes.
- Commit only when the user asks. Suggested messages are listed per task.

---

## Scope of this plan

T2 from spec §15: onboarding scan + report.

Out of scope: T3 roles/shared library, alerting, `$role.auth` runtime resolution, new SDK, retention change, auto-applying expected rules, auto-merging screens.

## File map

| Path | Responsibility |
|---|---|
| `apps/server/lib/db/migrations/068_onboarding_scan.sql` | T2 tables + `incident_labels` columns |
| `apps/server/lib/db/schema_requirements.dart` | `scanReady` |
| `apps/server/lib/scan/scan_key.dart` | Error cluster scan key |
| `apps/server/lib/scan/session_outcome.dart` | bad / good / neutral |
| `apps/server/lib/scan/tokens.dart` | Session tokens, no identifiers |
| `apps/server/lib/scan/contrast_miner.dart` | Candidates + Fisher + BH FDR |
| `apps/server/lib/scan/noise.dart` | Probably-expected suggestions |
| `apps/server/lib/scan/flow_miner.dart` | Frequent paths + completion screens |
| `apps/server/lib/scan/incidents.dart` | Robust-z incidents from rollups |
| `apps/server/lib/scan/chunk_reader.dart` | 1 h event chunks, timeout split |
| `apps/server/lib/scan/onboarding_scan.dart` | Resumable job + report JSON |
| `apps/server/lib/retention/onboarding_scan_scheduler.dart` | Off-peak lock |
| `apps/server/lib/patterns/pattern_catalog.dart` | Load project candidates/shadow rows |
| `apps/dashboard/lib/screens/onboarding_screen.dart` | Labs report UI |
| `packages/scout_models/lib/src/session_inference.dart` | Learned-flow abandonment |

Query `events` (and `sqlFullPayload`) the same way T1 `_recomputeSessionFriction` does. Do not query `events_p` as the live table: spec §2 says the `events_p` swap is NO-GO.

---

### Task 0: Branch

**Files:** none

- [ ] **Step 1: Confirm T1 is saved**

Run: `git status --short` and `git branch --show-current`

Expected: T1 work is committed on `feat/smart-detector-t1`. If T1 is still uncommitted, stop and ask the user to commit T1 first. Do not start T2 on top of an uncommitted T1 mix.

- [ ] **Step 2: Create the T2 branch**

```bash
git checkout feat/smart-detector-t1
git checkout -b feat/smart-detector-t2
```

Expected: `Switched to a new branch 'feat/smart-detector-t2'`

- [ ] **Step 3: Commit** (only if the user asks)

Do not commit yet.

---

### Task 1: Migration 068 + `scanReady`

**Files:**
- Create: `apps/server/lib/db/migrations/068_onboarding_scan.sql`
- Modify: `apps/server/lib/db/schema_requirements.dart`
- Test: `apps/server/test/db/onboarding_scan_migration_test.dart`

**Interfaces:**
- Consumes: existing `runMigrations`, `openTestDb`
- Produces: `SchemaRequirements.scanReady` (`bool`). True when `onboarding_scans` and `project_flows` exist. Keep `toJson()` unchanged.

- [ ] **Step 1: Write the failing test**

```dart
@Tags(['db'])
library;

import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();

  test('068 creates scan tables and incident_labels columns', () async {
    final conn = await db.connect();
    final tables = await conn.execute('''
      SELECT tablename FROM pg_tables
      WHERE schemaname = 'public'
        AND tablename IN (
          'project_flows', 'onboarding_scans', 'onboarding_reports',
          'pattern_baselines', 'error_clusters', 'noise_suggestions'
        )
    ''');
    expect({for (final r in tables) r[0] as String}, {
      'project_flows',
      'onboarding_scans',
      'onboarding_reports',
      'pattern_baselines',
      'error_clusters',
      'noise_suggestions',
    });
    final cols = await conn.execute('''
      SELECT column_name FROM information_schema.columns
      WHERE table_name = 'incident_labels'
        AND column_name IN ('source', 'confirmed', 'metric')
    ''');
    expect(cols.length, 3);
    final schema = await db.ensureSchema();
    expect(schema.scanReady, isTrue);
  });
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd apps/server && dart test -t db test/db/onboarding_scan_migration_test.dart`

Expected: FAIL — tables missing, or `scanReady` undefined.

- [ ] **Step 3: Write the migration and schema flag**

`068_onboarding_scan.sql`:

```sql
CREATE TABLE IF NOT EXISTS project_flows (
  project_id          TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  flow_id             TEXT NOT NULL,
  path                TEXT[] NOT NULL,
  support             DOUBLE PRECISION NOT NULL,
  sessions            INT NOT NULL,
  completion_screens  TEXT[] NOT NULL DEFAULT '{}',
  computed_at         TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (project_id, flow_id)
);

CREATE TABLE IF NOT EXISTS onboarding_scans (
  id          TEXT PRIMARY KEY,
  project_id  TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  status      TEXT NOT NULL,
  window_from TIMESTAMPTZ NOT NULL,
  window_to   TIMESTAMPTZ NOT NULL,
  cursor      JSONB NOT NULL DEFAULT '{}'::jsonb,
  progress    DOUBLE PRECISION NOT NULL DEFAULT 0,
  stats       JSONB NOT NULL DEFAULT '{}'::jsonb,
  error       TEXT,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS onboarding_scans_project_created
  ON onboarding_scans (project_id, created_at DESC);

CREATE TABLE IF NOT EXISTS onboarding_reports (
  scan_id     TEXT PRIMARY KEY REFERENCES onboarding_scans(id) ON DELETE CASCADE,
  project_id  TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  report      JSONB NOT NULL,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS pattern_baselines (
  project_id  TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  metric      TEXT NOT NULL,
  group_key   TEXT NOT NULL,
  how_slot    SMALLINT NOT NULL,
  median      DOUBLE PRECISION NOT NULL,
  mad         DOUBLE PRECISION NOT NULL,
  n           INT NOT NULL,
  computed_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (project_id, metric, group_key, how_slot)
);

CREATE TABLE IF NOT EXISTS error_clusters (
  project_id  TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  scan_key    TEXT NOT NULL,
  issue_ids   TEXT[] NOT NULL,
  sessions    INT NOT NULL DEFAULT 0,
  events      INT NOT NULL DEFAULT 0,
  first_seen  TIMESTAMPTZ,
  last_seen   TIMESTAMPTZ,
  PRIMARY KEY (project_id, scan_key)
);

CREATE TABLE IF NOT EXISTS noise_suggestions (
  project_id  TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  token       TEXT NOT NULL,
  stats       JSONB NOT NULL DEFAULT '{}'::jsonb,
  status      TEXT NOT NULL DEFAULT 'suggested',
  PRIMARY KEY (project_id, token)
);

ALTER TABLE incident_labels
  ADD COLUMN IF NOT EXISTS source TEXT NOT NULL DEFAULT 'manual',
  ADD COLUMN IF NOT EXISTS confirmed BOOLEAN NOT NULL DEFAULT TRUE,
  ADD COLUMN IF NOT EXISTS metric TEXT;
```

In `SchemaRequirements`, add `scanReady` the same way as `patternsReady`: query `pg_tables` for `onboarding_scans` and `project_flows`. Add the field to the constructor. Keep `toJson()` unchanged.

- [ ] **Step 4: Run test to verify it passes**

Run: `cd apps/server && dart test -t db test/db/onboarding_scan_migration_test.dart`

Expected: PASS (or skip if Postgres on 5433 is down — then start `./dev db` and re-run).

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: add onboarding scan migration 068`

---

### Task 2: Scan key + error clusters

**Files:**
- Create: `apps/server/lib/scan/scan_key.dart`
- Test: `apps/server/test/scan/scan_key_test.dart`

**Interfaces:**
- Consumes: `normalizeMessage` (`apps/server/lib/util/ids.dart`), `stackCulpritFromTrace` (`apps/server/lib/util/insights.dart`)
- Produces:
  - `String scanKey({required String title, required String type, String? stack})`
  - `List<ErrorCluster> clusterIssues(List<IssueScanRow> issues)`

```dart
class IssueScanRow {
  const IssueScanRow({
    required this.id,
    required this.title,
    required this.type,
    required this.eventCount,
    required this.firstSeen,
    required this.lastSeen,
    this.stack,
    this.sessions = 0,
  });
  final String id;
  final String title;
  final String type;
  final int eventCount;
  final DateTime firstSeen;
  final DateTime lastSeen;
  final String? stack;
  final int sessions;
}

class ErrorCluster {
  const ErrorCluster({
    required this.scanKey,
    required this.issueIds,
    required this.sessions,
    required this.events,
    required this.firstSeen,
    required this.lastSeen,
  });
  final String scanKey;
  final List<String> issueIds;
  final int sessions;
  final int events;
  final DateTime firstSeen;
  final DateTime lastSeen;
}
```

- [ ] **Step 1: Write the failing test**

```dart
import 'package:scout_server/scan/scan_key.dart';
import 'package:test/test.dart';

void main() {
  test('scanKey strips digits, ids, emails, and query strings', () {
    final a = scanKey(title: 'Timeout for user 42 on /pay?x=1', type: 'error');
    final b = scanKey(title: 'Timeout for user 99 on /pay?x=2', type: 'error');
    expect(a, b);
    expect(a.contains('@'), isFalse);
    expect(a.contains('42'), isFalse);
  });

  test('issues with the same scan key form one cluster and suggest a merge', () {
    final clusters = clusterIssues([
      IssueScanRow(
        id: 'i1',
        title: 'SocketException: failed host lookup',
        type: 'error',
        eventCount: 10,
        firstSeen: DateTime.utc(2026, 12, 1),
        lastSeen: DateTime.utc(2026, 12, 2),
        sessions: 4,
      ),
      IssueScanRow(
        id: 'i2',
        title: 'SocketException: failed host lookup',
        type: 'error',
        eventCount: 3,
        firstSeen: DateTime.utc(2026, 12, 3),
        lastSeen: DateTime.utc(2026, 12, 3),
        sessions: 2,
      ),
    ]);
    expect(clusters, hasLength(1));
    expect(clusters.single.issueIds, ['i1', 'i2']);
    expect(clusters.single.events, 13);
  });
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd apps/server && dart test test/scan/scan_key_test.dart`

Expected: FAIL — library missing.

- [ ] **Step 3: Implement**

`scanKey`:
1. `normalizeMessage(title)`.
2. Strip remaining digits, hex/uuid/base64-like tokens (≥16 chars), emails/phones, URL query strings.
3. Append `|type`.
4. Append `|` + `stackCulpritFromTrace(stack)` when the culprit is non-null.

`clusterIssues`: group by `scanKey`. `issueIds` sorted. Sum `eventCount` into `events`. Sum `sessions`. Min `firstSeen`, max `lastSeen`. Do not update `issues` rows. Merge suggestions in the report are clusters with `issueIds.length >= 2`.

- [ ] **Step 4: Run test**

Run: `cd apps/server && dart test test/scan/scan_key_test.dart`

Expected: PASS.

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: cluster issues by scan key`

---

### Task 3: Session outcome

**Files:**
- Create: `apps/server/lib/scan/session_outcome.dart`
- Test: `apps/server/test/scan/session_outcome_test.dart`

**Interfaces:**
- Consumes: `JourneyEvent`, `JourneyContext.isProblemSignal`, inferred `session_end`
- Produces: `SessionOutcome classifySession({required List<JourneyEvent> events, required JourneyContext ctx, required List<String> terminalScreens, List<LearnedFlow> flows = const []})`

```dart
enum SessionOutcome { bad, good, neutral }

class LearnedFlow {
  const LearnedFlow({
    required this.flowId,
    required this.path,
    required this.completionScreens,
    this.support = 0,
  });
  final String flowId;
  final List<String> path;
  final List<String> completionScreens;
  final double support;
}
```

- [ ] **Step 1: Write the failing test**

```dart
import 'package:scout_models/scout_models.dart';
import 'package:scout_server/patterns/journey_event.dart';
import 'package:scout_server/scan/session_outcome.dart';
import 'package:scout_server/util/issue_rules.dart';
import 'package:test/test.dart';

JourneyContext ctx({List<ExpectedNetworkResponse> expected = const []}) => JourneyContext(
      expected: expected,
      faultOverrides: const {},
      issueRules: IssueRules(),
      ignoredIssueIds: const {},
      criticalScreens: const [],
      slowThresholdMs: 3000,
    );

JourneyEvent ev(String type, String at, {bool error = false, String? screen, String? method, String? route, int? status}) =>
    JourneyEvent(
      type: type,
      at: DateTime.parse(at).toUtc(),
      isError: error,
      screen: screen,
      method: method,
      route: route,
      status: status,
    );

void main() {
  test('crash makes a session bad', () {
    expect(
      classifySession(
        ctx: ctx(),
        terminalScreens: const ['/home'],
        events: [ev('crash', '2026-12-20T10:00:00Z', screen: '/pay')],
      ),
      SessionOutcome.bad,
    );
  });

  test('configured 404 does not make a session bad', () {
    expect(
      classifySession(
        ctx: ctx(expected: [
          ExpectedNetworkResponse(method: 'GET', path: '/empCardImageM', statusCodes: [404]),
        ]),
        terminalScreens: const ['/home'],
        events: [
          ev('network', '2026-12-20T10:00:00Z', error: true, method: 'GET', route: '/empCardImageM', status: 404, screen: '/home'),
          JourneyEvent(type: 'session_end', at: DateTime.parse('2026-12-20T10:02:00Z').toUtc(), screen: '/home'),
        ],
      ),
      SessionOutcome.good,
    );
  });

  test('timeout then end within 60s is bad', () {
    expect(
      classifySession(
        ctx: ctx(),
        terminalScreens: const ['/home'],
        events: [
          ev('network', '2026-12-20T10:00:00Z', error: true, method: 'GET', route: '/empCardImageM', screen: '/card'),
          JourneyEvent(type: 'session_end', at: DateTime.parse('2026-12-20T10:00:30Z').toUtc(), screen: '/card'),
        ],
      ),
      SessionOutcome.bad,
    );
  });

  test('normal end, no error in last 60s, duration >= 30s is good', () {
    expect(
      classifySession(
        ctx: ctx(),
        terminalScreens: const ['/home'],
        events: [
          ev('log', '2026-12-20T10:00:00Z', screen: '/home'),
          JourneyEvent(type: 'session_end', at: DateTime.parse('2026-12-20T10:01:00Z').toUtc(), screen: '/home'),
        ],
      ),
      SessionOutcome.good,
    );
  });
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd apps/server && dart test test/scan/session_outcome_test.dart`

Expected: FAIL.

- [ ] **Step 3: Implement spec §5.4.1**

Bad if any of:
- a `crash` event
- inferred `session_end` ≤60 s after a problem signal (`ctx.isProblemSignal`)
- project has `criticalScreens` and the session ends on one of them right after a failure; if none chosen, ends on a non-terminal screen right after a failure
- abandoned mid-flow: session ends on a screen that is not a completion screen of a learned flow it was in, and that flow's next-step support is high; if no flows yet, skip this clause

Good if: ended normally (`session_end` present), no problem signal in the last 60 s, duration ≥30 s.

Else `neutral`.

Session end time = inferred `session_end` from `buildJourney`. Duration = last event at − first event at.

- [ ] **Step 4: Run test**

Run: `cd apps/server && dart test test/scan/session_outcome_test.dart`

Expected: PASS.

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: classify scan sessions as bad or good`

---

### Task 4: Session tokens

**Files:**
- Create: `apps/server/lib/scan/tokens.dart`
- Test: `apps/server/test/scan/tokens_test.dart`

**Interfaces:**
- Consumes: `JourneyEvent`, `scanKey` cluster map `issueId → cluster`, `ctx.isProblemSignal`
- Produces: `List<String> sessionTokens({required List<JourneyEvent> events, required JourneyContext ctx, required Map<String, String> clusterByIssue, int cap = 200})`

Token forms (spec §5.4.2): `crash@/screen`, `err:<cluster>`, `fail:POST /route:receive_timeout`, `http:GET /route:5xx`, `slow:/route`, `screen:/checkout`, `action:pay`, `friction:rage_click` (only if present), `stuck@/screen`, `empty@/screen`, `repeat:/route`, `bounce@/screen`, `flow_abandoned:<flow>`, `offline`.

- [ ] **Step 1: Write the failing test**

```dart
import 'package:scout_server/patterns/journey_event.dart';
import 'package:scout_server/scan/tokens.dart';
import 'package:scout_server/util/issue_rules.dart';
import 'package:test/test.dart';

void main() {
  final ctx = JourneyContext(
    expected: const [],
    faultOverrides: const {},
    issueRules: IssueRules(),
    ignoredIssueIds: const {},
    criticalScreens: const [],
    slowThresholdMs: 3000,
  );

  test('timeout becomes fail token; expected events are dropped', () {
    final tokens = sessionTokens(
      ctx: ctx,
      clusterByIssue: const {},
      events: [
        JourneyEvent(
          type: 'network',
          at: DateTime.utc(2026, 12, 20, 10),
          isError: true,
          method: 'POST',
          route: '/pay',
          failureKind: 'receive_timeout',
          screen: '/pay',
        ),
      ],
    );
    expect(tokens, contains('fail:POST /pay:receive_timeout'));
    expect(tokens, contains('screen:/pay'));
  });

  test('token list is capped at 200 and never contains session or user ids', () {
    final events = [
      for (var i = 0; i < 250; i++)
        JourneyEvent(type: 'log', at: DateTime.utc(2026, 12, 20, 10, 0, i), screen: '/s$i'),
    ];
    final tokens = sessionTokens(ctx: ctx, clusterByIssue: const {}, events: events);
    expect(tokens.length, lessThanOrEqualTo(200));
    expect(tokens.any((t) => t.contains('sess_') || t.contains('user')), isFalse);
  });
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd apps/server && dart test test/scan/tokens_test.dart`

Expected: FAIL.

- [ ] **Step 3: Implement**

Drop events where `!ctx.isProblemSignal(e)` and the event is an error/network failure. Keep non-error screen/action/inferred tokens. Unique tokens, insertion order, truncate at `cap`. Never emit `session_id`, `user_id`, `install_id`, IP, email, or `message`.

- [ ] **Step 4: Run test**

Run: `cd apps/server && dart test test/scan/tokens_test.dart`

Expected: PASS.

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: emit scan tokens without identifiers`

---

### Task 5: Contrast miner + Fisher + FDR

**Files:**
- Create: `apps/server/lib/scan/contrast_miner.dart`
- Test: `apps/server/test/scan/contrast_miner_test.dart`

**Interfaces:**
- Consumes: per-session `{tokens, outcome, day, weight}`
- Produces:
  - `double fisherExact({required int a, required int b, required int c, required int d})` two-sided p
  - `List<double> benjaminiHochberg(List<double> pValues)` q-values in input order
  - `List<MinedCandidate> mineCandidates(List<SessionSample> sessions)`

```dart
class SessionSample {
  const SessionSample({
    required this.tokens,
    required this.outcome,
    required this.day,
    this.weight = 1,
  });
  final List<String> tokens;
  final SessionOutcome outcome;
  final String day; // yyyy-mm-dd
  final double weight;
}

class MinedCandidate {
  const MinedCandidate({
    required this.key,
    required this.support,
    required this.confidence,
    required this.lift,
    required this.q,
    required this.excess,
    required this.n,
    required this.bad,
    required this.days,
  });
  final String key; // token or "A >> B"
  final double support;
  final double confidence;
  final double lift;
  final double q;
  final double excess;
  final int n;
  final int bad;
  final int days;
}
```

Keep when `n >= 20`, `bad >= 10`, `lift >= 2`, FDR 1% passes, and the candidate appears on ≥3 different days. Rank by excess bad sessions. Drop a pair if pair lift ≤ 1.1 × best single-token lift. Ordered pairs: A then B within 60 s (caller encodes pair keys as `A >> B` after building pair tokens from timestamps). Triples only when both pairs already survived.

Reweight: treat each session as `weight` counts (`good` sample weight = 1 / sampleRate).

- [ ] **Step 1: Write the failing test**

```dart
import 'package:scout_server/scan/contrast_miner.dart';
import 'package:scout_server/scan/session_outcome.dart';
import 'package:test/test.dart';

void main() {
  test('fisherExact is small when association is strong', () {
    final p = fisherExact(a: 30, b: 2, c: 5, d: 80);
    expect(p, lessThan(0.01));
  });

  test('BH FDR is monotone and at least as large as p', () {
    final q = benjaminiHochberg([0.001, 0.02, 0.04, 0.8]);
    expect(q[0], lessThanOrEqualTo(q[1]));
    expect(q[0], greaterThanOrEqualTo(0.001));
  });

  test('keeps a token that hurts sessions across 3 days', () {
    final sessions = <SessionSample>[
      for (var d = 1; d <= 3; d++) ...[
        for (var i = 0; i < 15; i++)
          SessionSample(
            tokens: const ['fail:POST /pay:receive_timeout'],
            outcome: SessionOutcome.bad,
            day: '2026-12-0$d',
          ),
        for (var i = 0; i < 40; i++)
          SessionSample(
            tokens: const ['screen:/home'],
            outcome: SessionOutcome.good,
            day: '2026-12-0$d',
          ),
      ],
    ];
    final mined = mineCandidates(sessions);
    expect(mined.any((c) => c.key == 'fail:POST /pay:receive_timeout'), isTrue);
  });

  test('drops a one-hour fluke that appears on one day only', () {
    final sessions = <SessionSample>[
      for (var i = 0; i < 30; i++)
        SessionSample(
          tokens: const ['fail:GET /x:no_response'],
          outcome: SessionOutcome.bad,
          day: '2026-12-01',
        ),
      for (var i = 0; i < 80; i++)
        SessionSample(tokens: const ['screen:/home'], outcome: SessionOutcome.good, day: '2026-12-01'),
    ];
    expect(mineCandidates(sessions), isEmpty);
  });
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd apps/server && dart test test/scan/contrast_miner_test.dart`

Expected: FAIL.

- [ ] **Step 3: Implement**

Fisher: hypergeometric two-sided p on the 2×2 table `[bad_X, good_X; bad_not, good_not]`. Use χ² when all cells ≥5.

BH: sort p ascending, `q_i = min_{k>=i} (p_k * m / k)`, cap at 1, restore original order.

Ignore `neutral` sessions. `support = bad_X / bad`. `confidence = bad_X / n_X`. `lift = confidence / overallBadRate`. `excess = bad_X - n_X * overallBadRate`.

- [ ] **Step 4: Run test**

Run: `cd apps/server && dart test test/scan/contrast_miner_test.dart`

Expected: PASS.

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: mine contrast patterns with FDR`

---

### Task 6: Noise suggestions

**Files:**
- Create: `apps/server/lib/scan/noise.dart`
- Test: `apps/server/test/scan/noise_test.dart`

**Interfaces:**
- Consumes: token occurrences with day, session outcome, whether the session continued, `JourneyContext`
- Produces: `List<NoiseSuggestion> suggestNoise(...)`

```dart
class NoiseSuggestion {
  const NoiseSuggestion({
    required this.token,
    required this.daysShare,
    required this.cv,
    required this.lift,
    required this.liftCiLow,
    required this.liftCiHigh,
    required this.noResponse,
  });
  final String token;
  final double daysShare;
  final double cv;
  final double lift;
  final double liftCiLow;
  final double liftCiHigh;
  final bool noResponse;
}
```

- [ ] **Step 1: Write the failing test**

```dart
import 'package:scout_models/scout_models.dart';
import 'package:scout_server/patterns/journey_event.dart';
import 'package:scout_server/scan/noise.dart';
import 'package:scout_server/util/issue_rules.dart';
import 'package:test/test.dart';

void main() {
  test('stable 404 that does not change outcome is suggested', () {
    final rows = [
      for (var d = 1; d <= 10; d++)
        NoiseObs(token: 'http:GET /empCardImageM:404', day: '2026-12-${d.toString().padLeft(2, '0')}', bad: false, continued: true),
      for (var d = 1; d <= 10; d++)
        NoiseObs(token: 'http:GET /empCardImageM:404', day: '2026-12-${d.toString().padLeft(2, '0')}', bad: false, continued: true),
    ];
    final ctx = JourneyContext(
      expected: const [],
      faultOverrides: const {},
      issueRules: IssueRules(),
      ignoredIssueIds: const {},
      criticalScreens: const [],
      slowThresholdMs: 3000,
    );
    final out = suggestNoise(rows, ctx: ctx, windowDays: 10);
    expect(out.single.token, 'http:GET /empCardImageM:404');
  });

  test('already-expected 404 is not suggested', () {
    final ctx = JourneyContext(
      expected: [
        ExpectedNetworkResponse(method: 'GET', path: '/empCardImageM', statusCodes: [404]),
      ],
      faultOverrides: const {},
      issueRules: IssueRules(),
      ignoredIssueIds: const {},
      criticalScreens: const [],
      slowThresholdMs: 3000,
    );
    final rows = [
      for (var d = 1; d <= 10; d++)
        NoiseObs(token: 'http:GET /empCardImageM:404', day: '2026-12-${d.toString().padLeft(2, '0')}', bad: false, continued: true),
    ];
    expect(suggestNoise(rows, ctx: ctx, windowDays: 10), isEmpty);
  });
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd apps/server && dart test test/scan/noise_test.dart`

Expected: FAIL.

- [ ] **Step 3: Implement spec §5.5**

Suggest when:
- present on ≥80% of days
- coefficient of variation of daily counts ≤0.5
- lift 95% CI contains 1 and `|lift − 1| ≤ 0.1`
- session continues normally after it (`continued == true`)

Skip tokens already covered by `ctx.expected` / ignored issues. No-response tokens (`fail:...` with timeout/`no_response`) are suggested only if they pass the outcome test; set `noResponse: true`. Never write settings.

Lift CI: Wilson interval on bad-rate with vs without the token, then lift bounds.

- [ ] **Step 4: Run test**

Run: `cd apps/server && dart test test/scan/noise_test.dart`

Expected: PASS.

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: suggest expected noise without hiding it`

---

### Task 7: Flow miner

**Files:**
- Create: `apps/server/lib/scan/flow_miner.dart`
- Test: `apps/server/test/scan/flow_miner_test.dart`

**Interfaces:**
- Consumes: good-session screen paths (`List<List<String>>`)
- Produces: `List<LearnedFlow> mineFlows(List<List<String>> paths, {double minSupport = 0.02, int maxLength = 6})`

- [ ] **Step 1: Write the failing test**

```dart
import 'package:scout_server/scan/flow_miner.dart';
import 'package:test/test.dart';

void main() {
  test('mines a frequent path and its completion screen', () {
    final paths = [
      for (var i = 0; i < 30; i++) ['/login', '/home', '/pay', '/done'],
      for (var i = 0; i < 70; i++) ['/home'],
    ];
    final flows = mineFlows(paths, minSupport: 0.02, maxLength: 6);
    final pay = flows.firstWhere((f) => f.path.join('>') == '/login>/home>/pay');
    expect(pay.completionScreens, contains('/done'));
    expect(pay.support, greaterThanOrEqualTo(0.02));
  });

  test('drops paths below 2% support', () {
    final paths = [
      ['/rare', '/x'],
      for (var i = 0; i < 99; i++) ['/home'],
    ];
    expect(mineFlows(paths).any((f) => f.path.first == '/rare'), isFalse);
  });
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd apps/server && dart test test/scan/flow_miner_test.dart`

Expected: FAIL.

- [ ] **Step 3: Implement**

Prefix-tree over good sessions. Count sessions that contain each prefix of length 2..6. `support = sessions / totalGood`. `flow_id` = sha1 of `path.join('>')` truncated to 16 hex chars. `completion_screens` = screens that appear as the last screen of good sessions that contained the path, keeping those with ≥50% of completions. Store aggregates only.

- [ ] **Step 4: Run test**

Run: `cd apps/server && dart test test/scan/flow_miner_test.dart`

Expected: PASS.

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: mine frequent session flows`

---

### Task 8: Incident finder

**Files:**
- Create: `apps/server/lib/scan/incidents.dart`
- Test: `apps/server/test/scan/incidents_test.dart`

**Interfaces:**
- Consumes: hourly series `{at, value}` plus `hourOfWeekBaseline`
- Produces: `List<ScanIncident> findIncidents(List<({DateTime at, double value})> hours, {required String metric, double zMin = 4})`

```dart
class ScanIncident {
  const ScanIncident({
    required this.metric,
    required this.startedAt,
    required this.endedAt,
    required this.peakZ,
  });
  final String metric;
  final DateTime startedAt;
  final DateTime endedAt;
  final double peakZ;
}
```

- [ ] **Step 1: Write the failing test**

```dart
import 'package:scout_server/scan/incidents.dart';
import 'package:test/test.dart';

void main() {
  test('flags a robust-z spike and merges consecutive hours', () {
    final hours = <({DateTime at, double value})>[
      for (var d = 0; d < 28; d++)
        (at: DateTime.utc(2026, 11, 1 + d, 10), value: 0.02),
      (at: DateTime.utc(2026, 12, 1, 10), value: 0.40),
      (at: DateTime.utc(2026, 12, 1, 11), value: 0.38),
    ];
    final found = findIncidents(hours, metric: 'error_rate');
    expect(found, isNotEmpty);
    expect(found.first.metric, 'error_rate');
    expect(found.first.endedAt.difference(found.first.startedAt).inHours, greaterThanOrEqualTo(1));
  });
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd apps/server && dart test test/scan/incidents_test.dart`

Expected: FAIL.

- [ ] **Step 3: Implement spec §5.6**

For each hour, `z = |x − median| / (1.4826 · MAD)` using `hourOfWeekBaseline`. If MAD is 0, skip unless `x` differs from median. Flag `z >= 4`. Merge consecutive flagged hours into one incident. Metrics: `error_rate`, `crash_rate`, `volume` (drop), `route_failure`. Volume incidents require the drop direction (`x <= 0.3 * median`) as well as z.

- [ ] **Step 4: Run test**

Run: `cd apps/server && dart test test/scan/incidents_test.dart`

Expected: PASS.

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: find past incidents from rollups`

---

### Task 9: Chunk reader + timeout split

**Files:**
- Create: `apps/server/lib/scan/chunk_reader.dart`
- Test: `apps/server/test/db/scan_chunk_reader_test.dart`

**Interfaces:**
- Consumes: `ScoutDb.timed`, `sqlFullPayload`
- Produces:

```dart
class ScanChunk {
  const ScanChunk({required this.from, required this.to, required this.events, required this.skipped, this.split = false});
  final DateTime from;
  final DateTime to;
  final List<Map<String, dynamic>> events;
  final bool skipped;
  final bool split;
}

Future<ScanChunk> readEventChunk({
  required ScoutDb db,
  required String projectId,
  required DateTime from,
  required DateTime to,
  bool payloadSplit = true,
});
```

Each event map: `id, type, occurredAt, receivedAt, sessionId, release, platform, country, statusCode, route, failureKind, isError, issueId, payload` with payload reduced to `screen.currentRoute`, `screenTrail`, `breadcrumbs`, `network` (method, url, statusCode, durationMs, hasResponse, failure, slow, response headers/body for in-memory emptiness only), `action.name`, `friction.kind`, `message`. Never keep `user_id` / `install_id`.

- [ ] **Step 1: Write the failing DB test**

```dart
@Tags(['db'])
library;

import 'package:postgres/postgres.dart';
import 'package:scout_server/scan/chunk_reader.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();

  test('reads one hour of non-heartbeat events and omits identity fields', () async {
    final conn = await db.connect();
    await conn.execute("INSERT INTO projects (id, name, slug) VALUES ('scan_chunk', 'scan_chunk', 'scan_chunk')");
    await conn.execute('''
      INSERT INTO events (id, project_id, type, occurred_at, session_id, payload, is_heartbeat)
      VALUES ('e1', 'scan_chunk', 'network', '2026-12-20T10:05:00Z', 's1',
              '{"screen":{"currentRoute":"/pay"},"network":{"method":"GET","url":"/pay"}}', false)
    ''');
    final chunk = await readEventChunk(
      db: db,
      projectId: 'scan_chunk',
      from: DateTime.utc(2026, 12, 20, 10),
      to: DateTime.utc(2026, 12, 20, 11),
    );
    expect(chunk.events, hasLength(1));
    expect(chunk.events.single.containsKey('userId'), isFalse);
    expect(chunk.events.single['sessionId'], 's1');
  });
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd apps/server && dart test -t db test/db/scan_chunk_reader_test.dart`

Expected: FAIL.

- [ ] **Step 3: Implement**

SQL:

```sql
SELECT id, type, occurred_at, received_at, session_id, release, platform, country,
       status_code, route, failure_kind, is_error, issue_id, <sqlFullPayload>
FROM events
WHERE project_id = @pid
  AND occurred_at >= @from AND occurred_at < @to
  AND NOT is_heartbeat
ORDER BY occurred_at
```

Wrap with `db.timed('5s', ...)`. On `PeriodTimeoutException`:
- if `to - from > 15 minutes`, read four 15-minute subchunks and concatenate
- else return `ScanChunk(skipped: true, events: [])`

Do not UPDATE/DELETE `events`.

- [ ] **Step 4: Run test**

Run: `cd apps/server && dart test -t db test/db/scan_chunk_reader_test.dart`

Expected: PASS.

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: read scan events in timed hour chunks`

---

### Task 10: Catalog loads project patterns; candidates stay idle

**Files:**
- Modify: `apps/server/lib/patterns/pattern_catalog.dart`
- Modify: `apps/server/lib/patterns/journey_evaluator.dart`
- Modify: `apps/server/lib/detectors/runner.dart`
- Modify: `apps/server/lib/patterns/journey_runner.dart`
- Test: `apps/server/test/patterns/catalog_project_test.dart`

**Interfaces:**
- Produces: `Future<List<PatternDef>> loadEffectivePatterns(ScoutDb db, String projectId)` — starter pack plus `project_patterns` rows whose `status` is `shadow` or `eligible`. Rows with `status = candidate` are listed by API later but never evaluated.

Also skip `status == 'candidate'` inside `evaluateJourneys` and `DetectionRunner._evalPattern`.

- [ ] **Step 1: Write the failing test**

```dart
import 'package:scout_models/scout_models.dart';
import 'package:scout_server/patterns/journey_evaluator.dart';
import 'package:scout_server/patterns/journey_event.dart';
import 'package:scout_server/util/issue_rules.dart';
import 'package:test/test.dart';

void main() {
  test('candidate patterns do not produce hits', () {
    final candidate = parsePattern({
      'id': 'mined_retry',
      'version': 1,
      'family': 'journey',
      'kind': 'journey.sequence',
      'status': 'candidate',
      'origin': 'mined',
      'match': {
        'steps': [
          {'id': 'fail', 'where': {'type': 'network', 'isError': true}, 'count': 3, 'within': '60s'},
        ],
      },
    });
    final ctx = JourneyContext(
      expected: const [],
      faultOverrides: const {},
      issueRules: IssueRules(),
      ignoredIssueIds: const {},
      criticalScreens: const [],
      slowThresholdMs: 3000,
    );
    JourneyEvent fail(int s) => JourneyEvent(
          type: 'network',
          at: DateTime.utc(2026, 12, 20, 10, 0, s),
          method: 'POST',
          route: '/pay',
          isError: true,
        );
    expect(
      evaluateJourneys(patterns: [candidate], ctx: ctx, events: [fail(0), fail(10), fail(20)]),
      isEmpty,
    );
  });
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd apps/server && dart test test/patterns/catalog_project_test.dart`

Expected: FAIL — candidate currently matches because T1 only skips `disabled`.

- [ ] **Step 3: Implement**

`evaluateJourneys`: `if (pattern.status == 'disabled' || pattern.status == 'candidate') continue;`

`loadEffectivePatterns`: `loadStarterPatterns()` plus parsed `project_patterns.definition` where status in (`shadow`, `eligible`). Invalid JSON logged and skipped.

`JourneyRunner` and `DetectionRunner` call `loadEffectivePatterns` when `patternsEnabled` is true.

- [ ] **Step 4: Run tests**

Run: `cd apps/server && dart test test/patterns/catalog_project_test.dart test/patterns/journey_matcher_test.dart`

Expected: PASS.

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: keep mined candidate patterns out of shadow runs`

---

### Task 11: Learned flows drive `flow_abandoned`

**Files:**
- Modify: `packages/scout_models/lib/src/session_inference.dart`
- Modify: `apps/server/lib/patterns/journey_event.dart` (`JourneyContext.flows`)
- Modify: `apps/server/lib/patterns/journey_runner.dart` (load `project_flows`)
- Test: `packages/scout_models/test/session_inference_test.dart` (extend)
- Test: `apps/server/test/scan/session_outcome_test.dart` (extend)

**Interfaces:**
- Consumes: `LearnedFlow` list on inference
- Produces: `inferSessionSteps(..., List<LearnedFlow> flows = const [])` — add `flows` parameter; keep existing named args.

Rule: if `flows` is non-empty, emit `flow_abandoned` when the session ends on a screen that is not a completion screen of a flow whose path is a prefix of the session screen path, and the next-step support of that flow is ≥0.5. If `flows` is empty, keep the T1 critical-screen / non-terminal fallback.

- [ ] **Step 1: Write the failing test**

```dart
test('learned flow: ending on pay before done is flow_abandoned', () {
  final steps = inferSessionSteps(
    events: [
      ev('log', '2026-12-20T10:00:00Z', {
        'screenTrail': [
          {'route': '/login', 'at': '2026-12-20T10:00:00Z'},
          {'route': '/home', 'at': '2026-12-20T10:00:05Z'},
          {'route': '/pay', 'at': '2026-12-20T10:00:10Z'},
        ],
        'screen': {'currentRoute': '/pay'},
      }),
    ],
    endedAt: '2026-12-20T10:00:20Z',
    flows: [
      LearnedFlow(flowId: 'f1', path: ['/login', '/home', '/pay'], completionScreens: ['/done'], support: 0.2),
    ],
  );
  expect(steps.any((s) => s.type == 'flow_abandoned'), isTrue);
});
```

Move `LearnedFlow` into `packages/scout_models/lib/src/session_inference.dart` so inference stays pure. Server `session_outcome.dart` imports that type. Export it from `scout_models.dart` via the existing session_inference export.

- [ ] **Step 2: Run test to verify it fails**

Run: `cd packages/scout_models && dart test test/session_inference_test.dart`

Expected: FAIL — `flows` not defined.

- [ ] **Step 3: Implement**

Pass `ctx.flows` from `buildJourney` into `inferSessionSteps`. `JourneyRunner._context` loads `SELECT flow_id, path, completion_screens, support FROM project_flows WHERE project_id = @pid`. Empty table → T1 fallback.

- [ ] **Step 4: Run tests**

Run: `cd packages/scout_models && dart test test/session_inference_test.dart && cd ../../apps/server && dart test test/scan/session_outcome_test.dart`

Expected: PASS.

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: abandon flows using learned completion screens`

---

### Task 12: Onboarding scan job — resume, pause, cancel, persist

**Files:**
- Create: `apps/server/lib/scan/onboarding_scan.dart`
- Create: `apps/server/lib/retention/onboarding_scan_scheduler.dart`
- Modify: `apps/server/bin/server.dart` (start scheduler only when `patternsEnabled`)
- Modify: `apps/server/lib/config/server_config.dart` (`scanHourStart`, `scanHourEnd`, timezone default Asia/Kuwait)
- Test: `apps/server/test/db/onboarding_scan_job_test.dart`

**Interfaces:**
- Produces:
  - `Future<String> OnboardingScanJob.enqueue(String projectId)` → scan id, status `queued`
  - `Future<void> OnboardingScanJob.runDue({DateTime? now})` — no-op if flag/schema false; runs one project
  - `Future<void> pause(String scanId)` / `cancel(String scanId)` / `resume(String scanId)`
- Cursor JSON: `{phase, hour, splitMinute, goodSampled}`
- Phases in order: `rollups` → `screens` → `sessions` → `clusters` → `mine` → `noise` → `flows` → `incidents` → `replay` → `report`

`runDue` algorithm:
1. Return if `!patternsEnabled` or `!patternsReady` or `!scanReady`.
2. Pick one `queued` or `running` scan (`ORDER BY created_at LIMIT 1`).
3. If `now` in Asia/Kuwait is outside `[scanHourStart, scanHourEnd)` and the scan was auto-started, leave it queued. Manual dashboard starts may run immediately in tests; production scheduler still waits for the off-peak window unless `stats.manual = true`.
4. Rollups phase: write `pattern_baselines` from `rollup_route_hour` / `rollup_project_hour` for 30 d. Metric names: `route_error_share`, `project_error_rate`, `project_volume`, `screen_dwell` when sessions exist.
5. Screens phase: backfill `project_screens` from the last 14 d of `screen.currentRoute` / trail / `app_sessions.route_trail` using `normalizeScreenKey`. Source tag `scan`. Do not merge.
6. Sessions phase: for each hour in the raw window, `readEventChunk`, group by `session_id`, `buildJourney`, `classifySession`, `sessionTokens`. Keep all bad sessions. Reservoir-sample good sessions, max 3000/day. Persist only token sets + outcome + day in memory for this process; checkpoint cursor after each hour. Pause 200 ms. Honor pause/cancel between chunks.
7. Clusters / mine / noise / flows / incidents as Tasks 2–8. Write `error_clusters`, `project_patterns` candidates, `noise_suggestions`, `project_flows`, `incident_labels` with `source='scan'`, `confirmed=false`.
8. Candidate JSON: `id` = `mined_` + first 12 hex of sha1(key), `kind: journey.sequence`, `status: candidate`, `origin: mined`, `stats` = support/confidence/lift/q/excess. Steps from the token: a `fail:` token becomes `{type: network, isError: true}` plus method/route when present.
9. Replay: reuse `evaluateAggregate` / `evaluateJourneys` over sampled sessions and 30 d rollups. Report per starter pattern: incidents caught, minutes earlier than the peak, false findings per week. Journey replay only on days that still have raw events.
10. Write `onboarding_reports.report` (Task 13 shape). Set status `done`. On uncaught error set `failed` and `error` (no secrets).

Auto-enqueue: scheduler, once per project that has events and no `done` scan, inserts a queued row.

- [ ] **Step 1: Write the failing DB test**

```dart
@Tags(['db'])
library;

import 'package:postgres/postgres.dart';
import 'package:scout_server/scan/onboarding_scan.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();

  test('scan resumes from cursor and cancel stops between chunks', () async {
    final conn = await db.connect();
    await conn.execute("INSERT INTO projects (id, name, slug) VALUES ('scan_job', 'scan_job', 'scan_job')");
    final job = OnboardingScanJob(db, patternsEnabled: true, ignoreOffPeak: true);
    final id = await job.enqueue('scan_job');
    await job.pause(id);
    await job.runDue(now: DateTime.utc(2026, 12, 20, 0));
    var row = await conn.execute("SELECT status FROM onboarding_scans WHERE id = '$id'");
    expect(row.first[0], 'paused');
    await job.resume(id);
    await job.cancel(id);
    await job.runDue(now: DateTime.utc(2026, 12, 20, 0));
    row = await conn.execute("SELECT status FROM onboarding_scans WHERE id = '$id'");
    expect(row.first[0], anyOf('cancelled', 'paused', 'failed', 'done'));
  });

  test('flag off writes no scan row work', () async {
    final job = OnboardingScanJob(db, patternsEnabled: false, ignoreOffPeak: true);
    expect(await job.enqueue('scan_job'), throwsA(isA<StateError>()));
  });
}
```

  Second test: insert project `scan_job2`, ingest with the same `IngestEvent` + `ScoutStore.ingestBatch` helpers as `apps/server/test/db/pattern_hits_test.dart`:
  - one session: three GET `/empCardImageM` 404s, project settings `sdk.expectedNetworkResponses` includes that 404
  - one session: three GET `/empCardImageM` timeouts, no expected rule
  Run the job to `done` with `ignoreOffPeak: true`. Assert `project_patterns` has no candidate whose stats mention the configured 404. Assert a timeout candidate or top problem exists. Assert `events` row count is unchanged.

- [ ] **Step 2: Run test to verify it fails**

Run: `cd apps/server && dart test -t db test/db/onboarding_scan_job_test.dart`

Expected: FAIL.

- [ ] **Step 3: Implement job + scheduler**

Scheduler mirrors `CapabilitiesScheduler`: interval 1 minute, lock `onboarding-scan`, start only when `config.patternsEnabled`.

`ServerConfig`: `scanHourStart` default 1, `scanHourEnd` default 6, from `SCAN_HOUR_START` / `SCAN_HOUR_END`.

Never call `NotificationService`. Never UPDATE `events` / `issues` / rollup tables.

- [ ] **Step 4: Run test**

Run: `cd apps/server && dart test -t db test/db/onboarding_scan_job_test.dart`

Expected: PASS.

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: run resumable onboarding scans off-peak`

---

### Task 13: Report JSON + privacy

**Files:**
- Modify: `apps/server/lib/scan/onboarding_scan.dart` (`buildReport`)
- Test: `apps/server/test/scan/onboarding_report_test.dart`

**Interfaces:**
- Produces: `Map<String, dynamic> buildReport(...)` with keys:
  - `health`: `{sessions, badRate, crashFree, topFailingRoutes}`
  - `topProblems`: 5-part objects `{title, severity, signal, where, cause, action}`
  - `candidates`: `{id, title, support, confidence, lift, q, excess}`
  - `noise`: `{token, daysShare, cv, lift, noResponse}`
  - `incidents`: `{metric, startedAt, endedAt, caughtBy}`
  - `signals`: capability map + `needs` strings from T1
  - `flows`: `{flowId, path, support, completionScreens}`
  - `screens`: `{count, criticalScreensLink}`
  - `clusters`: `{openIssues, clusterCount, top, mergeSuggestions}`
  - `stuckMarkers`: proposed strings from clusters whose titles contain `stuck`, `loading`, or `timeout` and that precede exits. Owner confirms; scan does not write `settings.patterns.inference.stuckMarkers`.

- [ ] **Step 1: Write the failing test**

```dart
import 'dart:convert';

import 'package:scout_server/scan/onboarding_scan.dart';
import 'package:test/test.dart';

void main() {
  test('report JSON has no identifiers or raw messages', () {
    final report = buildReport(
      health: {'sessions': 10, 'badRate': 0.1, 'crashFree': 0.99, 'topFailingRoutes': []},
      topProblems: const [],
      candidates: const [],
      noise: const [],
      incidents: const [],
      signals: const {'sessions': true},
      flows: const [],
      screensCount: 12,
      clusters: {'openIssues': 2, 'clusterCount': 1, 'top': [], 'mergeSuggestions': []},
      stuckMarkers: const [],
    );
    final raw = jsonEncode(report);
    expect(raw.contains('session_id'), isFalse);
    expect(raw.contains('user_id'), isFalse);
    expect(raw.contains('install_id'), isFalse);
    expect(raw.contains('@'), isFalse);
    expect(report['screens']['count'], 12);
  });
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd apps/server && dart test test/scan/onboarding_report_test.dart`

Expected: FAIL.

- [ ] **Step 3: Implement `buildReport`**. Pass cluster titles through `redactText`. Slice breakdowns only when sessions ≥5. Example event ids omitted from the stored report (Labs members can open findings separately).

- [ ] **Step 4: Run test**

Run: `cd apps/server && dart test test/scan/onboarding_report_test.dart`

Expected: PASS.

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: store aggregate onboarding reports`

---

### Task 14: Scan APIs

**Files:**
- Modify: `apps/server/lib/routes/api_routes.dart` (after screens/patterns routes)
- Modify: `apps/server/lib/store/problem_store.dart` only if needed
- Test: `apps/server/test/db/onboarding_scan_api_test.dart`

**APIs** (all `_projectGuard`; mutations `write: true`):
- `POST /projects/<id>/onboarding/scan` → `{ok, scanId}` starts or returns the active scan. Body optional `{manual: true}`.
- `GET /projects/<id>/onboarding/scan` → `{status, progress, cursor, error}` of the latest scan. No session ids.
- `POST /projects/<id>/onboarding/scan/pause`
- `POST /projects/<id>/onboarding/scan/cancel`
- `POST /projects/<id>/onboarding/scan/resume`
- `GET /projects/<id>/onboarding/report` → latest report JSON
- `POST /projects/<id>/patterns/<patternId>/promote` → candidate → shadow; 404 if missing; 400 if not candidate
- `POST /projects/<id>/noise/<token>/accept` and `/dismiss` — accept only marks `accepted`; it does **not** write expected settings
- `POST /projects/<id>/incidents/<labelId>/confirm` → `confirmed=true`

When `PATTERNS_ENABLED` is false, these routes return 404.

- [ ] **Step 1: Write the failing DB/API test** using the same HTTP helper style as `screens_api_test.dart`. Assert: POST scan returns id; GET report has no `session`; promote unknown id → 404; flag off → 404.

- [ ] **Step 2: Run** `cd apps/server && dart test -t db test/db/onboarding_scan_api_test.dart` — FAIL

- [ ] **Step 3: Implement routes**. Token path params must be URI-decoded. Redact `error` text.

- [ ] **Step 4: PASS**

- [ ] **Step 5: Commit** only if asked. Suggested: `feat: add onboarding scan API`

---

### Task 15: Dashboard Labs > Onboarding

**Files:**
- Create: `apps/dashboard/lib/screens/onboarding_screen.dart`
- Modify: `apps/dashboard/lib/router/app_router.dart` (`/p/:projectId/labs/onboarding`)
- Modify: `apps/dashboard/lib/services/api_client.dart`
- Modify: `apps/dashboard/lib/screens/project_settings_screen.dart` (`_labsTab` link)
- Modify: `apps/dashboard/lib/utils/ui_visibility.dart` — reuse `show.problems` (onboarding is Labs detector work; do not add a new product surface unless the Problems flag is on)
- Test: `apps/dashboard/test/onboarding_screen_test.dart`

**UI:**
- Button `Scan last 30 days`
- Progress + pause/cancel/resume
- Report sections from spec §5.7 in order
- Candidate `Try in shadow`
- Noise `Add expected rule` navigates to Settings expected-response form prefilled; does not save by itself. Card copy for no-response: `No response from server`
- Incident confirm
- Link `N screens found; choose which are critical` → Settings Critical screens
- Use existing `AppTheme` / `DashboardPanel`

- [ ] **Step 1: Failing widget test**

```dart
testWidgets('onboarding report shows scan CTA and critical screens link', (tester) async {
  await tester.pumpWidget(MaterialApp(
    home: OnboardingScreen(
      projectId: 'p1',
      report: const {
        'screens': {'count': 12},
        'candidates': [],
        'noise': [],
        'incidents': [],
        'topProblems': [],
        'health': {'sessions': 0, 'badRate': 0, 'crashFree': 1, 'topFailingRoutes': []},
        'signals': {},
        'flows': [],
        'clusters': {'openIssues': 0, 'clusterCount': 0, 'top': [], 'mergeSuggestions': []},
        'stuckMarkers': [],
      },
      onScan: () {},
    ),
  ));
  expect(find.text('Scan last 30 days'), findsOneWidget);
  expect(find.textContaining('choose which are critical'), findsOneWidget);
});
```

- [ ] **Step 2: Run** `cd apps/dashboard && flutter test test/onboarding_screen_test.dart` — FAIL

- [ ] **Step 3: Implement UI**

- [ ] **Step 4: PASS**, then `flutter test` for the dashboard package.

- [ ] **Step 5: Browser check** when implementing: Labs > Onboarding. Confirm noise accept does not silently change settings.

- [ ] **Step 6: Commit** only if asked. Suggested: `feat: show onboarding scan report in Labs`

---

### Task 16: Baselines skip cold start, retention, flag wiring, verification

**Files:**
- Modify: `apps/server/lib/detectors/runner.dart` — if `pattern_baselines` has ≥7 d history for a group, `coldStart=false` for that group even when project-wide rollup age is shorter
- Modify: `apps/server/lib/store/scout_store.dart` `purgeOperationalTables` — `onboarding_scans` / `onboarding_reports` older than 180 d
- Modify: `apps/server/test/db/table_retention_test.dart`
- Modify: `apps/server/test/db/detection_runner_test.dart` must still pass with flag off

- [ ] **Step 1: Failing retention test** for 180 d reports.

- [ ] **Step 2–4: TDD**

- [ ] **Step 5: Full verification**

```bash
cd packages/scout_models && dart analyze && dart test
cd apps/server && dart analyze && dart test && dart test -t db
cd apps/dashboard && flutter test
```

Expected: all green. `PATTERNS_ENABLED` unset/false.

- [ ] **Step 6: Commit** only if asked. Suggested: `feat: ship smart detector T2 onboarding scan`

---

## Spec coverage (T2)

| Spec | Task |
|---|---|
| §4.6 scan backfills screens catalog | 12 |
| §4.7 expected settings win in scan/backtest | 3, 4, 6, 12 |
| §4.8 learned flows + inferred baselines/markers | 7, 11, 12, 13 |
| §5.1 cost rules / sampling / chunk timeout | 9, 12 |
| §5.2 baselines | 12, 16 |
| §5.3 error clusters, no auto regroup | 2, 12 |
| §5.4 contrast mining | 3, 4, 5 |
| §5.5 noise suggestions, owner confirm | 6, 14, 15 |
| §5.6 incidents + backtest replay | 8, 12 |
| §5.7 onboarding report + Labs page | 13, 15 |
| §9 migration 068 + retention | 1, 16 |
| §10 privacy | 4, 9, 13, 14 |
| §11 T2 after T1, flag default false | 0, 12, 16 |
| §13 T2 never mutates events/issues/rollups; pause/resume | 9, 12 |
| §14 T2 tests | 1–16 |
| T3 | not in this plan |

## Execution notes

- T1 on this checkout is still uncommitted on `feat/smart-detector-t1`. Task 0 blocks until that is saved.
- Migration number is 068. Next after 067.
- `evaluateJourneys` currently runs any non-disabled pattern, including future `candidate` rows. Task 10 closes that before the scan writes candidates.
- `project_patterns` exists from T1 but nothing loads it yet. Task 10 adds the loader.
- Query `events`, not `events_p`.
- After code changes, `graft build` is not required for queries (graph refreshes itself).
- Dashboard verification needs a running local stack (`./dev`) if UI is in scope for the session.
