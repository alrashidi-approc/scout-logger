# Smart Detector T1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship Layer 1 of the smart detector: starter patterns in shadow, session inference, expected-settings gate, discovered-screens catalog, and Labs > Problems training UI. `PATTERNS_ENABLED` stays false.

**Architecture:** Pure Dart in `packages/scout_models` (screen keys, session inference, pattern model). Server engine in `apps/server/lib/patterns/` evaluates journeys on the existing friction batch and aggregate findings on the existing 5-minute `DetectionRunner`. Findings stay in `detected_problems`. Dashboard extends Labs > Problems and Settings.

**Tech Stack:** Dart 3.5, Shelf, PostgreSQL, Flutter Web, `package:test`, `flutter_test`.

**Spec:** `docs/superpowers/specs/2026-12-19-smart-detector-design.md` (same text as `docs/smart-detector-design.md`). Task files named in the spec (`smart-detector-tasks/`) are not in the repo; this plan follows §4, §6 (T1 training UI), §8–§15 for T1 only.

## Global Constraints

- Implement T1 only. Do not start T2 (onboarding scan) or T3 (roles / shared library).
- Branch: `feat/smart-detector-t1` in this checkout. Do not implement on `feat/scout-accuracy-improvements`.
- `PATTERNS_ENABLED=false` by default. Flag off: no pattern code runs; legacy detectors write as today.
- Flag on but `patternsReady` false: skip pattern work until migration 067 is applied.
- No new SDK releases. Infer from events apps already send.
- No LLM. Names/hints are fixed AR+EN templates.
- No outbound alerts. Nothing in this feature calls `NotificationService`.
- No retention change. Session mining is T2.
- Configured expected events never match, count, or hit. Unconfigured failures stay visible.
- Invalid pattern JSON is logged and skipped; the server never crashes.
- Journey evaluation: try/catch per pattern, 20 ms CPU cap per pattern per batch, friction still completes.
- Engine SQL: `SET LOCAL statement_timeout = '5s'`. Timeout skips that pattern and is counted.
- New tables and APIs never return session ids, user/install ids, IPs, emails, or raw messages.
- Response bodies inspected in memory for emptiness/length only.
- Critical-screens PUT accepts only catalog canonical keys. Merge is owner-confirmed. Picker has no free-text field.
- Validator rejects user/install ids, IP, email and message as groupBy or template variables (`message` only inside `where.regex`).
- Caps: 50 patterns/project, 5 steps, last 2,000 events/session.
- Hits PK: `(project_id, pattern_id, session_id, hit_key)`.
- Hits retention 14 d; findings 180 d; added to `ScoutStore.purgeOperationalTables`.
- Commands: `dart analyze` + `dart test` in touched packages; `dart test -t db` against the dev compose DB; `flutter test` for dashboard changes.
- Commit only when the user asks. Suggested messages are listed per task.

---

## Scope of this plan

T1 from spec §15: engine, starter pack, inference, expected gate, screens catalog, Problems training UI.

Out of scope: T2 onboarding scan/report, T3 roles/shared library, alerting, `$role.auth` resolution (validator may accept the token; runtime resolution is T3 — T1 treats unresolved `$role.*` as no match and the Patterns tab shows it only after T3).

## File map

| Path | Responsibility |
|---|---|
| `apps/server/lib/db/migrations/067_smart_detector_engine.sql` | New tables + `detected_problems` episode columns |
| `packages/scout_models/lib/src/screen_key.dart` | `normalizeScreenKey`, merge-suggestion pairs |
| `packages/scout_models/lib/src/session_inference.dart` | Derived session steps from stored events |
| `packages/scout_models/lib/src/pattern.dart` | Pattern model + validator |
| `apps/server/lib/patterns/journey_event.dart` | Normalized `JourneyEvent` + `JourneyContext.isProblemSignal` |
| `apps/server/lib/patterns/journey_matcher.dart` | Generic `journey.sequence` matcher |
| `apps/server/lib/patterns/journey_evaluator.dart` | Per-session hit list |
| `apps/server/lib/patterns/pattern_catalog.dart` | Load starter JSON, merge project overrides |
| `apps/server/lib/patterns/aggregate_evaluator.dart` | Rollup adapters + trigger tests |
| `apps/server/lib/patterns/episode_store.dart` | Open/update/resolve episodes |
| `apps/server/lib/patterns/journey_runner.dart` | Friction-batch hook + screen upsert |
| `apps/server/lib/patterns/capabilities.dart` | Daily `project_capabilities` |
| `apps/server/patterns/*.json` | 16 starter patterns |
| `apps/server/test/patterns/fixtures/<id>/` | ≥2 hit + ≥2 miss fixtures each |
| `apps/server/lib/store/screen_store.dart` | Catalog, merge, critical screens |
| `apps/dashboard/lib/screens/problems_screen.dart` | 5-part cards, feedback labels, Patterns tab |
| `apps/dashboard/lib/screens/critical_screens_panel.dart` | Settings picker, no free text |

Do not change `normalizeRoute` in `packages/scout_models/lib/src/route.dart`. Screen keys use `isDynamicSegment` only.

---

### Task 0: Branch

**Files:** none

- [ ] **Step 1: Confirm working tree**

Run: `git status --short`

Expected: only `.DS_Store` noise, or a clean tree. Do not stash those files.

- [ ] **Step 2: Create the T1 branch**

```bash
git checkout -b feat/smart-detector-t1
```

Expected: `Switched to a new branch 'feat/smart-detector-t1'`

- [ ] **Step 3: Commit** (only if the user asks)

Do not commit yet.

---

### Task 1: Migration 067 + `patternsReady`

**Files:**
- Create: `apps/server/lib/db/migrations/067_smart_detector_engine.sql`
- Modify: `apps/server/lib/db/schema_requirements.dart`
- Test: `apps/server/test/db/smart_detector_migration_test.dart`

**Interfaces:**
- Consumes: existing `runMigrations`, `openTestDb`
- Produces: `SchemaRequirements.patternsReady` (`bool`). True when `pattern_session_hits` and `project_screens` exist.

- [ ] **Step 1: Write the failing test**

```dart
@Tags(['db'])
library;

import 'package:postgres/postgres.dart';
import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();

  test('067 creates pattern_session_hits and project_screens', () async {
    final conn = await db.connect();
    final tables = await conn.execute('''
      SELECT tablename FROM pg_tables
      WHERE schemaname = 'public'
        AND tablename IN ('pattern_session_hits', 'project_screens', 'problem_feedback',
                          'project_patterns', 'project_capabilities')
    ''');
    expect({for (final r in tables) r[0] as String}, {
      'pattern_session_hits',
      'project_screens',
      'problem_feedback',
      'project_patterns',
      'project_capabilities',
    });
    final schema = await db.ensureSchema();
    expect(schema.patternsReady, isTrue);
  });

  test('detected_problems has episode columns and open unique index', () async {
    final conn = await db.connect();
    final cols = await conn.execute('''
      SELECT column_name FROM information_schema.columns
      WHERE table_name = 'detected_problems'
        AND column_name IN ('pattern_id', 'pattern_ver', 'def_hash', 'origin', 'dedupe_key',
                            'first_detected_at', 'last_detected_at', 'resolved_at',
                            'runs', 'clear_runs', 'learning', 'suppressed_by')
    ''');
    expect(cols.length, 12);
  });
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd apps/server && dart test -t db test/db/smart_detector_migration_test.dart`

Expected: FAIL — tables/columns missing, or `patternsReady` undefined.

- [ ] **Step 3: Write the migration and schema flag**

`067_smart_detector_engine.sql`:

```sql
CREATE TABLE IF NOT EXISTS pattern_session_hits (
  project_id   TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  pattern_id   TEXT NOT NULL,
  session_id   TEXT NOT NULL,
  hit_key      TEXT NOT NULL,
  occurred_at  TIMESTAMPTZ NOT NULL,
  received_at  TIMESTAMPTZ NOT NULL,
  payload      JSONB NOT NULL DEFAULT '{}'::jsonb,
  PRIMARY KEY (project_id, pattern_id, session_id, hit_key)
);

CREATE INDEX IF NOT EXISTS pattern_session_hits_project_received
  ON pattern_session_hits (project_id, received_at);

ALTER TABLE detected_problems
  ADD COLUMN IF NOT EXISTS pattern_id TEXT,
  ADD COLUMN IF NOT EXISTS pattern_ver INT,
  ADD COLUMN IF NOT EXISTS def_hash TEXT,
  ADD COLUMN IF NOT EXISTS origin TEXT,
  ADD COLUMN IF NOT EXISTS dedupe_key TEXT,
  ADD COLUMN IF NOT EXISTS first_detected_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS last_detected_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS resolved_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS runs INT NOT NULL DEFAULT 1,
  ADD COLUMN IF NOT EXISTS clear_runs INT NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS learning BOOLEAN NOT NULL DEFAULT FALSE,
  ADD COLUMN IF NOT EXISTS suppressed_by TEXT;

CREATE UNIQUE INDEX IF NOT EXISTS detected_problems_open_episode
  ON detected_problems (project_id, pattern_id, dedupe_key)
  WHERE status = 'open' AND pattern_id IS NOT NULL AND resolved_at IS NULL;

CREATE TABLE IF NOT EXISTS problem_feedback (
  id          TEXT PRIMARY KEY,
  project_id  TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  problem_id  TEXT NOT NULL REFERENCES detected_problems(id) ON DELETE CASCADE,
  pattern_id  TEXT NOT NULL,
  pattern_ver INT NOT NULL,
  label       TEXT NOT NULL,
  reason      TEXT,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS project_patterns (
  project_id  TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  pattern_id  TEXT NOT NULL,
  version     INT NOT NULL,
  status      TEXT NOT NULL,
  origin      TEXT NOT NULL,
  definition  JSONB NOT NULL,
  stats       JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (project_id, pattern_id)
);

CREATE TABLE IF NOT EXISTS project_capabilities (
  project_id   TEXT PRIMARY KEY REFERENCES projects(id) ON DELETE CASCADE,
  caps         JSONB NOT NULL DEFAULT '{}'::jsonb,
  computed_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS project_screens (
  project_id      TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  canonical_key   TEXT NOT NULL,
  display_name    TEXT NOT NULL,
  sources         TEXT[] NOT NULL DEFAULT '{}',
  first_seen      TIMESTAMPTZ NOT NULL DEFAULT now(),
  last_seen       TIMESTAMPTZ NOT NULL DEFAULT now(),
  events          INT NOT NULL DEFAULT 0,
  sessions        INT NOT NULL DEFAULT 0,
  alias_of        TEXT,
  alias_confirmed BOOLEAN NOT NULL DEFAULT FALSE,
  PRIMARY KEY (project_id, canonical_key)
);
```

In `SchemaRequirements`, add `patternsReady` the same way as `frictionReady`: query `information_schema.tables` for `pattern_session_hits` and `project_screens`. Include it on the class; keep `toJson()` unchanged.

- [ ] **Step 4: Run test to verify it passes**

Run: `cd apps/server && dart test -t db test/db/smart_detector_migration_test.dart`

Expected: PASS (or skip if Postgres on 5433 is down — then start `./dev db` and re-run).

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: add smart detector migration 067`

---

### Task 2: `normalizeScreenKey` + merge suggestions

**Files:**
- Create: `packages/scout_models/lib/src/screen_key.dart`
- Modify: `packages/scout_models/lib/scout_models.dart` (add `export 'src/screen_key.dart';`)
- Test: `packages/scout_models/test/screen_key_test.dart`

**Interfaces:**
- Consumes: `isDynamicSegment` from `route.dart`
- Produces:
  - `String normalizeScreenKey(String raw)`
  - `List<({String a, String b})> screenMergeSuggestions(Iterable<String> keys)`

- [ ] **Step 1: Write the failing test**

```dart
import 'package:scout_models/scout_models.dart';
import 'package:test/test.dart';

void main() {
  test('normalizeScreenKey lowercases, strips query, trailing slash, and ids', () {
    expect(normalizeScreenKey('  /Login/  '), '/login');
    expect(normalizeScreenKey('/users/42?x=1'), '/users/:id');
    expect(normalizeScreenKey('/u/550e8400-e29b-41d4-a716-446655440000'), '/u/:id');
    expect(normalizeScreenKey('/login%20screen'), '/login screen');
  });

  test('normalizeScreenKey does not strip EPA/Egypt network prefixes', () {
    expect(
      normalizeScreenKey('/123/EPAMobileAppServices/resources/empCardImageM'),
      '/:id/epamobileappservices/resources/empcardimagem',
    );
  });

  test('merge suggestions: separator, Screen suffix, typo, plural', () {
    final pairs = screenMergeSuggestions(['/login', '/login_screen', '/logins', '/paymnt', '/payment']);
    expect(pairs.any((p) => {p.a, p.b}.containsAll(['/login', '/login_screen'])), isTrue);
    expect(pairs.any((p) => {p.a, p.b}.containsAll(['/login', '/logins'])), isTrue);
    expect(pairs.any((p) => {p.a, p.b}.containsAll(['/payment', '/paymnt'])), isTrue);
  });
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd packages/scout_models && dart test test/screen_key_test.dart`

Expected: FAIL — `normalizeScreenKey` not defined.

- [ ] **Step 3: Implement**

`normalizeScreenKey`:
1. Trim; collapse whitespace including `\u00A0` and `\u2000–\u200A`.
2. Strip `?` query and `#` fragment.
3. Strip trailing `/` unless the whole key is `/`.
4. Percent-decode each path segment (same try/catch as `_decodeSegment`).
5. Replace a segment with `:id` when `isDynamicSegment(segment)` is true, or the segment is `:id` / `{id}`.
6. Lowercase the joined path.
7. Do **not** call `normalizeRoute` or `_stripLeadingContext`.

`screenMergeSuggestions`: compare canonical keys pairwise. Suggest when they differ only by `_`/`-`/space, a trailing `screen`/`page`/`view`, Damerau–Levenshtein distance 1 and both keys length ≥ 6, or singular/plural (`s` / `es`). Return unique unordered pairs.

- [ ] **Step 4: Run test to verify it passes**

Run: `cd packages/scout_models && dart test test/screen_key_test.dart && dart test test/route_test.dart`

Expected: PASS. `normalizeRoute` fixtures unchanged.

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: add normalizeScreenKey and merge suggestions`

---

### Task 3: Session inference

**Files:**
- Create: `packages/scout_models/lib/src/session_inference.dart`
- Modify: `packages/scout_models/lib/scout_models.dart`
- Test: `packages/scout_models/test/session_inference_test.dart`

**Interfaces:**
- Consumes: stored event maps `{type, occurredAt, payload}` plus optional `endedAt`
- Produces:

```dart
class InferenceThresholds {
  const InferenceThresholds({
    this.inactivityGap = const Duration(minutes: 30),
    this.bounceWindow = const Duration(seconds: 20),
    this.repeatRequestWindow = const Duration(seconds: 20),
    this.repeatActionWindow = const Duration(seconds: 10),
    this.stuckMs = 10000,
    this.leaveSec = 30,
    this.emptyBytes = 20,
    this.stuckMarkers = const ['ui_stuck_loading'],
  });
  // fields...
}

class InferredStep {
  const InferredStep({
    required this.type, // screen_view | session_end | bounce | repeat_request | repeat_action | stuck | empty | flow_abandoned | offline
    required this.at,
    this.screen,
    this.method,
    this.route,
    this.inferred = true,
    this.confidence = 'high', // high | low
    this.offline = false,
  });
}

List<InferredStep> inferSessionSteps({
  required List<Map<String, dynamic>> events,
  String? endedAt,
  InferenceThresholds thresholds = const InferenceThresholds(),
  List<String> criticalScreens = const [],
});
```

- [ ] **Step 1: Write the failing tests**

```dart
import 'package:scout_models/scout_models.dart';
import 'package:test/test.dart';

Map<String, dynamic> ev(String type, String at, [Map<String, dynamic> payload = const {}]) =>
    {'type': type, 'occurredAt': at, 'payload': payload};

void main() {
  test('killed app: no end event, endedAt from sweep → session_end kind idle', () {
    final steps = inferSessionSteps(
      events: [ev('network', '2026-12-20T10:00:00Z', {'screen': {'currentRoute': '/home'}})],
      endedAt: '2026-12-20T10:05:00Z',
    );
    final end = steps.singleWhere((s) => s.type == 'session_end');
    expect(end.payloadKind, 'idle');
  });

  test('background_timeout end is not final until inactivityGap', () {
    final steps = inferSessionSteps(
      events: [
        ev('session', '2026-12-20T10:00:00Z', {
          'action': 'end',
          'reason': 'background_timeout',
          'breadcrumbs': [
            {'type': 'lifecycle', 'message': 'App backgrounded'},
          ],
        }),
      ],
    );
    final end = steps.singleWhere((s) => s.type == 'session_end');
    expect(end.payloadKind, 'background');
    expect(end.finalEnd, isFalse);
  });

  test('A-B-A-B within 20s emits bounce', () {
    final trail = [
      {'route': '/a', 'at': '2026-12-20T10:00:00Z'},
      {'route': '/b', 'at': '2026-12-20T10:00:05Z'},
      {'route': '/a', 'at': '2026-12-20T10:00:10Z'},
      {'route': '/b', 'at': '2026-12-20T10:00:15Z'},
    ];
    final steps = inferSessionSteps(events: [
      ev('log', '2026-12-20T10:00:15Z', {'screenTrail': trail, 'screen': {'currentRoute': '/b'}}),
    ]);
    expect(steps.any((s) => s.type == 'bounce' && s.screen == '/a'), isTrue);
  });

  test('three same method+route within 20s emits repeat_request', () {
    Map<String, dynamic> net(String at) => ev('network', at, {
          'network': {'method': 'GET', 'url': '/api/pay', 'statusCode': 200, 'hasResponse': true},
          'screen': {'currentRoute': '/pay'},
        });
    final steps = inferSessionSteps(events: [
      net('2026-12-20T10:00:00Z'),
      net('2026-12-20T10:00:05Z'),
      net('2026-12-20T10:00:10Z'),
    ]);
    expect(steps.any((s) => s.type == 'repeat_request'), isTrue);
  });

  test('timeout then leave within 30s emits stuck high confidence', () {
    final steps = inferSessionSteps(
      events: [
        ev('network', '2026-12-20T10:00:00Z', {
          'network': {
            'method': 'POST',
            'url': '/api/pay',
            'hasResponse': false,
            'errorType': 'receiveTimeout',
            'durationMs': 12000,
          },
          'screen': {'currentRoute': '/pay'},
        }),
      ],
      endedAt: '2026-12-20T10:00:20Z',
    );
    final stuck = steps.singleWhere((s) => s.type == 'stuck');
    expect(stuck.screen, '/pay');
    expect(stuck.confidence, 'high');
  });

  test('empty 2xx body then back emits empty', () {
    final steps = inferSessionSteps(events: [
      ev('network', '2026-12-20T10:00:00Z', {
        'network': {
          'method': 'GET',
          'url': '/api/items',
          'statusCode': 200,
          'hasResponse': true,
          'response': {'statusCode': 200, 'body': '[]'},
        },
        'screen': {'currentRoute': '/items'},
        'screenTrail': [
          {'route': '/items', 'at': '2026-12-20T09:59:50Z'},
          {'route': '/home', 'navigationType': 'pop', 'at': '2026-12-20T10:00:10Z'},
        ],
      }),
    ]);
    expect(steps.any((s) => s.type == 'empty' && s.screen == '/items'), isTrue);
  });
}
```

Add `payloadKind` and `finalEnd` on `InferredStep` for session_end.

- [ ] **Step 2: Run test to verify it fails**

Run: `cd packages/scout_models && dart test test/session_inference_test.dart`

Expected: FAIL — `inferSessionSteps` not defined.

- [ ] **Step 3: Implement spec §4.8 items 1–9**

Rules that must hold:
- Heartbeats excluded.
- Merge `screenTrail` into `screen_view` steps; de-dupe identical navigation.
- Session end: `end` event or `endedAt`. Kind: `closed` | `background` | `idle` | `killed_or_unknown`. Final only after `inactivityGap` with no later events.
- Bounce: A→B→A→B or A→B→A within `bounceWindow`, ≥2 returns → `bounce` on A.
- Repeat request: same method+route ≥3× in 20 s.
- Repeat action: same `action.name` ≥3× in 10 s.
- Stuck: no response / timeout / duration ≥ max(`stuckMs`, project slow threshold) AND leave within `leaveSec`. Marker messages → high. Duration-only → low.
- Empty: 2xx with empty/tiny body or `content-length` ≤ `emptyBytes`, then leave. Inspect body in memory only.
- Flow abandoned: T1 uses picked `criticalScreens`; if none picked, non-terminal last screen (not the most common last screen — T1 fallback: last screen is not `/` and session ended). Weight later in evaluator.
- Offline tag: latest lifecycle crumb `Went offline`, or failure kind `device_offline` / `no_route`.

Do not write derived steps back as events.

- [ ] **Step 4: Run tests**

Run: `cd packages/scout_models && dart test test/session_inference_test.dart`

Expected: PASS.

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: infer session steps from stored events`

---

### Task 4: Pattern model + validator

**Files:**
- Create: `packages/scout_models/lib/src/pattern.dart`
- Modify: `packages/scout_models/lib/scout_models.dart`
- Test: `packages/scout_models/test/pattern_test.dart`

**Interfaces:**
- Produces:
  - `class PatternDef` with fields from spec §4.1
  - `PatternDef parsePattern(Map<String, dynamic> json)` throws `FormatException` with reason
  - `String? validatePattern(Map<String, dynamic> json)` returns null if valid

- [ ] **Step 1: Write the failing test**

```dart
import 'package:scout_models/scout_models.dart';
import 'package:test/test.dart';

void main() {
  final retry = {
    'id': 'retry_loop',
    'version': 1,
    'family': 'journey',
    'kind': 'journey.sequence',
    'status': 'shadow',
    'origin': 'starter',
    'requires': ['sessions'],
    'title': 'Users retrying {{method}} {{route}} after failures',
    'scope': {
      'environments': ['production'],
      'groupBy': ['network.method', 'network.route'],
    },
    'match': {
      'steps': [
        {
          'id': 'fail',
          'where': {'type': 'network', 'isError': true},
          'count': 3,
          'within': '60s',
          'sameKey': ['network.method', 'network.route'],
        },
      ],
    },
  };

  test('parses starter retry_loop', () {
    final p = parsePattern(retry);
    expect(p.id, 'retry_loop');
    expect(p.match.steps.single.count, 3);
  });

  test('rejects user id groupBy and message template var', () {
    expect(
      validatePattern({...retry, 'scope': {'groupBy': ['user_id']}}),
      contains('groupBy'),
    );
    expect(
      validatePattern({...retry, 'hint': 'Saw {{message}}'}),
      contains('message'),
    );
  });

  test('rejects regex longer than 200 or nested quantifiers', () {
    expect(
      validatePattern({
        ...retry,
        'match': {
          'steps': [
            {'id': 'x', 'where': {'regex': 'a' * 201}},
          ],
        },
      }),
      isNotNull,
    );
  });
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd packages/scout_models && dart test test/pattern_test.dart`

Expected: FAIL — `parsePattern` not defined.

- [ ] **Step 3: Implement validator**

Allow-list `groupBy`: `screen`, `network.method`, `network.route`, `network.status`, `network.failureKind`, `release`, `platform`, `country`, `issue`, `role`.

`where` operators: `eq`, `in`, `notIn`, `gte`, `lte`, `exists`, `prefix`, `regex` (≤200, same nested-quantifier guard as `IssueRules._nestedQuantifier`), `any`/`all`, `"$settings.x"`, `"$screen.critical"`, `"$role.<name>"`.

`status` ∈ {disabled, candidate, shadow, eligible}. Reject `live`.

Template whitelist: `method`, `route`, `screen`, `sessions`, `share`, `window`, `baselineShare`, `topFailureKind`, `country`, `release`, `platform`, `role`.

- [ ] **Step 4: Run test**

Run: `cd packages/scout_models && dart test test/pattern_test.dart`

Expected: PASS.

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: add pattern schema validator`

---

### Task 5: JourneyEvent + `isProblemSignal`

**Files:**
- Create: `apps/server/lib/patterns/journey_event.dart`
- Test: `apps/server/test/patterns/journey_event_test.dart`

**Interfaces:**
- Consumes: `classifyNetworkFault`, `matchExpectedNetworkResponse`, `normalizeRoute`, `IssueRules`, `isErrorEvent`, `inferSessionSteps`
- Produces:

```dart
class JourneyContext {
  JourneyContext({
    required this.expected,
    required this.faultOverrides,
    required this.issueRules,
    required this.ignoredIssueIds,
    required this.criticalScreens,
    required this.slowThresholdMs,
  });
  bool isProblemSignal(JourneyEvent e);
}

class JourneyEvent {
  // type, at, receivedAt, screen, method, route, status, failureKind,
  // isError, inferred, confidence, offline, issueId, message (where.regex only)
}

List<JourneyEvent> buildJourney({
  required List<Map<String, dynamic>> events,
  required JourneyContext ctx,
  String? endedAt,
});
```

- [ ] **Step 1: Write the failing test**

```dart
import 'package:scout_models/scout_models.dart';
import 'package:scout_server/patterns/journey_event.dart';
import 'package:scout_server/util/issue_rules.dart';
import 'package:test/test.dart';

void main() {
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

  test('configured 404 is not a problem signal', () {
    final events = buildJourney(
      ctx: ctx,
      events: [
        {
          'type': 'network',
          'occurredAt': '2026-12-20T10:00:00Z',
          'payload': {
            'network': {
              'method': 'GET',
              'url': '/empCardImageM',
              'statusCode': 404,
              'hasResponse': true,
            },
          },
        },
      ],
    );
    expect(events.where(ctx.isProblemSignal), isEmpty);
  });

  test('same route timeout stays a problem signal', () {
    final events = buildJourney(
      ctx: ctx,
      events: [
        {
          'type': 'network',
          'occurredAt': '2026-12-20T10:00:00Z',
          'payload': {
            'network': {
              'method': 'GET',
              'url': '/empCardImageM',
              'hasResponse': false,
              'errorType': 'receiveTimeout',
            },
          },
        },
      ],
    );
    expect(events.where(ctx.isProblemSignal), isNotEmpty);
  });
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd apps/server && dart test test/patterns/journey_event_test.dart`

Expected: FAIL — library missing.

- [ ] **Step 3: Implement**

Drop configured-expected events before they become matcher steps. Apply `IssueRules.ignoreReason` and ignored/muted issue ids. `isProblemSignal` is the single gate used later by matcher, aggregate evaluator, and (T2) tokens.

Load project settings every run (caller responsibility in later tasks).

- [ ] **Step 4: Run test**

Run: `cd apps/server && dart test test/patterns/journey_event_test.dart`

Expected: PASS.

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: gate detector signals on project expected settings`

---

### Task 6: Journey matcher + evaluator

**Files:**
- Create: `apps/server/lib/patterns/journey_matcher.dart`
- Create: `apps/server/lib/patterns/journey_evaluator.dart`
- Test: `apps/server/test/patterns/journey_matcher_test.dart`

**Interfaces:**
- Consumes: `PatternDef`, `JourneyEvent`, `JourneyContext`
- Produces:
  - `List<JourneyHit> matchSequence(PatternDef pattern, List<JourneyEvent> events, JourneyContext ctx)`
  - `List<JourneyHit> evaluateJourneys({required List<PatternDef> patterns, required List<JourneyEvent> events, required JourneyContext ctx})` — max 50 patterns, last 2000 events, try/catch per pattern

```dart
class JourneyHit {
  const JourneyHit({required this.patternId, required this.hitKey, required this.at, required this.scope});
  final String patternId;
  final String hitKey;
  final DateTime at;
  final Map<String, String> scope;
}
```

- [ ] **Step 1: Write the failing test**

```dart
import 'package:scout_models/scout_models.dart';
import 'package:scout_server/patterns/journey_evaluator.dart';
import 'package:scout_server/patterns/journey_event.dart';
import 'package:scout_server/util/issue_rules.dart';
import 'package:test/test.dart';

JourneyEvent fail(String at) => JourneyEvent(
      type: 'network',
      at: DateTime.parse(at).toUtc(),
      method: 'POST',
      route: '/pay',
      isError: true,
      failureKind: 'receive_timeout',
    );

void main() {
  final retry = parsePattern({
    'id': 'retry_loop',
    'version': 1,
    'family': 'journey',
    'kind': 'journey.sequence',
    'status': 'shadow',
    'origin': 'starter',
    'match': {
      'steps': [
        {
          'id': 'fail',
          'where': {'type': 'network', 'isError': true},
          'count': 3,
          'within': '60s',
          'sameKey': ['network.method', 'network.route'],
        },
      ],
    },
    'exclude': {
      'clientSideFailureKinds': ['request_cancelled', 'device_offline'],
    },
    'scope': {'groupBy': ['network.method', 'network.route']},
  });

  final ctx = JourneyContext(
    expected: const [],
    faultOverrides: const {},
    issueRules: IssueRules(),
    ignoredIssueIds: const {},
    criticalScreens: const [],
    slowThresholdMs: 3000,
  );

  test('three timeouts on the same route hit retry_loop', () {
    final hits = evaluateJourneys(
      patterns: [retry],
      ctx: ctx,
      events: [fail('2026-12-20T10:00:00Z'), fail('2026-12-20T10:00:10Z'), fail('2026-12-20T10:00:20Z')],
    );
    expect(hits, hasLength(1));
    expect(hits.single.patternId, 'retry_loop');
  });

  test('two timeouts miss', () {
    final hits = evaluateJourneys(
      patterns: [retry],
      ctx: ctx,
      events: [fail('2026-12-20T10:00:00Z'), fail('2026-12-20T10:00:10Z')],
    );
    expect(hits, isEmpty);
  });

  test('evaluator is deterministic', () {
    final events = [fail('2026-12-20T10:00:00Z'), fail('2026-12-20T10:00:10Z'), fail('2026-12-20T10:00:20Z')];
    final a = evaluateJourneys(patterns: [retry], ctx: ctx, events: events);
    final b = evaluateJourneys(patterns: [retry], ctx: ctx, events: events);
    expect(a.single.hitKey, b.single.hitKey);
  });
}
```

Fill `JourneyEvent` constructor to match Task 5.

- [ ] **Step 2: Run test to verify it fails**

Run: `cd apps/server && dart test test/patterns/journey_matcher_test.dart`

Expected: FAIL.

- [ ] **Step 3: Implement matcher**

Support `count`, `within`, `sameKey`, `after`, `absent`, `then: session_end`. `"$screen.critical"` resolves to `ctx.criticalScreens`. Max 5 steps. `hitKey` = pattern id + groupBy values + first/last step times truncated to seconds (stable).

Catch per pattern; continue.

- [ ] **Step 4: Run test**

Run: `cd apps/server && dart test test/patterns/journey_matcher_test.dart`

Expected: PASS.

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: add journey sequence matcher`

---

### Task 7: Starter pack JSON + catalog loader

**Files:**
- Create: `apps/server/patterns/crash_after_screen.json` … 16 files listed below
- Create: `apps/server/lib/patterns/pattern_catalog.dart`
- Test: `apps/server/test/patterns/catalog_test.dart`

**Interfaces:**
- Produces: `List<PatternDef> loadStarterPatterns({Directory? dir})` — invalid files logged and skipped. Default dir: `PATTERNS_DIR` env, else `patterns`, else `/app/patterns`.

Starter ids and kinds (spec §4.2):

| id | kind |
|---|---|
| `crash_after_screen` | journey.sequence |
| `retry_loop` | journey.sequence |
| `failure_then_exit` | journey.sequence |
| `slow_screen` | journey.sequence |
| `endpoint_broken` | aggregate.ratio |
| `new_error_type` | aggregate.new_key |
| `traffic_drop` | aggregate.count |
| `error_rate_spike` | aggregate.ratio |
| `latency_regression` | aggregate.quantile |
| `release_crash_cluster` | plugin (`release_health`) |
| `country_failures` | aggregate.ratio |
| `stuck_loading` | journey.sequence |
| `empty_after_success` | journey.sequence |
| `repeat_request` | journey.sequence |
| `screen_bounce` | journey.sequence |
| `flow_abandoned` | journey.sequence |

Each JSON: `version: 1`, `status: shadow`, `origin: starter`, bilingual `title_en`/`title_ar`, `hint_*`, `action_*`, `fixtures` path. Journey patterns that depend on inference match derived types (`stuck`, `empty`, `repeat_request`, `bounce`, `flow_abandoned`, `session_end`).

`retry_loop.json` — copy spec §4.1 example, add `title_en`, `title_ar`, `hint_en`, `hint_ar`, `action_en`, `action_ar`.

`endpoint_broken.json` — copy spec A1 fields; `source.table` = `route_hour`; `exclude.expectedResponses` = true.

Plugin `release_crash_cluster.json`:

```json
{
  "id": "release_crash_cluster",
  "version": 1,
  "family": "aggregate",
  "kind": "plugin",
  "plugin": "release_health",
  "status": "shadow",
  "origin": "starter",
  "requires": ["sessions"],
  "title_en": "New release crash-free drop",
  "title_ar": "انخفاض الجلسات بلا أعطال في الإصدار الجديد"
}
```

- [ ] **Step 1: Write the failing test**

```dart
import 'dart:io';

import 'package:scout_server/patterns/pattern_catalog.dart';
import 'package:test/test.dart';

void main() {
  test('loads 16 valid starter patterns', () {
    final dir = Directory('patterns');
    final loaded = loadStarterPatterns(dir: dir);
    expect(loaded, hasLength(16));
    expect(loaded.map((p) => p.id).toSet(), containsAll([
      'crash_after_screen',
      'retry_loop',
      'failure_then_exit',
      'slow_screen',
      'endpoint_broken',
      'new_error_type',
      'traffic_drop',
      'error_rate_spike',
      'latency_regression',
      'release_crash_cluster',
      'country_failures',
      'stuck_loading',
      'empty_after_success',
      'repeat_request',
      'screen_bounce',
      'flow_abandoned',
    ]));
  });

  test('bad JSON is skipped', () {
    final tmp = Directory.systemTemp.createTempSync('patterns');
    File('${tmp.path}/bad.json').writeAsStringSync('{');
    expect(loadStarterPatterns(dir: tmp), isEmpty);
    tmp.deleteSync(recursive: true);
  });
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd apps/server && dart test test/patterns/catalog_test.dart`

Expected: FAIL.

- [ ] **Step 3: Write the 16 JSON files and loader**

On parse error: `stderr.writeln('pattern skip $name: $e')` and continue.

- [ ] **Step 4: Run test**

Run: `cd apps/server && dart test test/patterns/catalog_test.dart`

Expected: PASS.

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: add starter detector pattern pack`

---

### Task 8: Starter fixtures

**Files:**
- Create: `apps/server/test/patterns/fixtures/<id>/hit-1.json`, `hit-2.json`, `miss-1.json`, `miss-2.json` for each of the 16 ids
- Create: `apps/server/test/patterns/fixtures_test.dart`

Fixture JSON shape:

```json
{
  "events": [],
  "endedAt": null,
  "expected": [],
  "rollups": {},
  "wantHit": true
}
```

Required cases:
- `retry_loop` miss: three configured-expected 404s on `empCardImageM`
- `retry_loop` hit: three no-response/timeouts on `empCardImageM` with no expected rule
- Each journey pattern: ≥2 hit + ≥2 miss
- Each aggregate/plugin: ≥2 hit + ≥2 miss using rollup fixtures (no DB)

- [ ] **Step 1: Write the failing test**

```dart
import 'dart:convert';
import 'dart:io';

import 'package:scout_server/patterns/pattern_catalog.dart';
import 'package:test/test.dart';

void main() {
  final patterns = {for (final p in loadStarterPatterns(dir: Directory('patterns'))) p.id: p};
  for (final id in patterns.keys) {
    final dir = Directory('test/patterns/fixtures/$id');
    test('$id has ≥2 hit and ≥2 miss fixtures', () {
      final files = dir.listSync().whereType<File>().map((f) => f.uri.pathSegments.last).toList();
      expect(files.where((n) => n.startsWith('hit-')).length, greaterThanOrEqualTo(2));
      expect(files.where((n) => n.startsWith('miss-')).length, greaterThanOrEqualTo(2));
    });
    for (final file in dir.listSync().whereType<File>()) {
      test('$id ${file.uri.pathSegments.last}', () {
        final fx = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
        final hit = replayFixture(patterns[id]!, fx);
        expect(hit, fx['wantHit'] == true);
      });
    }
  }
}
```

Implement `replayFixture` in the test file: journey → `buildJourney` + `evaluateJourneys`; aggregate/plugin → Task 10 evaluators. Until Task 10 lands, aggregate fixtures may call the existing `detect*` functions wrapped by plugin ids.

- [ ] **Step 2: Run test to verify it fails**

Run: `cd apps/server && dart test test/patterns/fixtures_test.dart`

Expected: FAIL — fixture dirs missing.

- [ ] **Step 3: Add fixtures and `replayFixture`**

- [ ] **Step 4: Run test**

Run: `cd apps/server && dart test test/patterns/fixtures_test.dart`

Expected: PASS. EPA expected 404 = miss; timeout ×3 = hit.

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `test: add starter pattern fixtures`

---

### Task 9: Hit store + journey runner on friction batch

**Files:**
- Create: `apps/server/lib/patterns/hit_store.dart`
- Create: `apps/server/lib/patterns/journey_runner.dart`
- Modify: `apps/server/lib/store/analytics_store.dart` (`_recomputeSessionFriction` after `detectFrictionSignals`, ~L536)
- Modify: `apps/server/bin/server.dart` (pass flag; no behavior change while false)
- Test: `apps/server/test/db/pattern_hits_test.dart`

**Interfaces:**
- Produces: `Future<void> HitStore.upsertHits(...)` idempotent on PK
- Produces: `Future<void> JourneyRunner.runBatch(...)` — no-op when `patternsEnabled` is false or `patternsReady` is false

- [ ] **Step 1: Write the failing DB test**

```dart
@Tags(['db'])
library;

import 'package:test/test.dart';
import 'test_db.dart';
// ingest helpers: reuse the project's existing event ingest in other db tests

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();

  test('re-evaluating the same session does not double-count hits', () async {
    // insert project + session with 3 failing POSTs to /pay
    // run JourneyRunner twice with patternsEnabled true
    // SELECT count(*) FROM pattern_session_hits WHERE pattern_id = 'retry_loop'
    // expect 1
  });

  test('one session with 3 failing calls + end writes retry_loop and failure_then_exit', () async {
    // expect both pattern_ids present
  });

  test('flag off writes zero hits', () async {
    // patternsEnabled false → count 0
  });
}
```

Fill ingest using the same helpers as `apps/server/test/db/detection_runner_test.dart`.

- [ ] **Step 2: Run test to verify it fails**

Run: `cd apps/server && dart test -t db test/db/pattern_hits_test.dart`

Expected: FAIL.

- [ ] **Step 3: Implement runner**

Inside `_recomputeSessionFriction`, after friction UPDATE, if enabled:
1. Reuse `eventsById` already loaded (zero extra event reads).
2. Load project settings, expected rules, issue rules, critical screens, capabilities.
3. Skip patterns whose `requires` are unmet.
4. `evaluateJourneys` with 20 ms cap (`Stopwatch` per pattern).
5. Upsert hits. `session_id` stored in hits only.
6. Collect `screen.currentRoute`, trail routes, navigation crumbs; one upsert into `project_screens`.
7. Any throw: log, count, continue. Friction result still returned.

Also upsert screens from `app_sessions.route_trail` for those session ids in the same batch (one extra query, not per event).

- [ ] **Step 4: Run tests**

Run: `cd apps/server && dart test -t db test/db/pattern_hits_test.dart`

Expected: PASS.

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: record journey pattern hits from friction batches`

---

### Task 10: Aggregate evaluator + episode findings

**Files:**
- Create: `apps/server/lib/patterns/aggregate_evaluator.dart`
- Create: `apps/server/lib/patterns/episode_store.dart`
- Modify: `apps/server/lib/detectors/runner.dart`
- Modify: `apps/server/lib/store/problem_store.dart` (list hides `learning=true` by default; hide `suppressed_by` set)
- Modify: `apps/server/lib/config/server_config.dart` (`patternsEnabled`, `patternsDir`)
- Test: `apps/server/test/patterns/aggregate_evaluator_test.dart`
- Test: `apps/server/test/db/pattern_episodes_test.dart`

**Interfaces:**
- Consumes: `twoProportionP`, `poissonTail`, `hourOfWeekBaseline` from `stats.dart`
- Produces: `List<Detection> evaluateAggregate(PatternDef p, AggregateInput input, JourneyContext ctx)`
- Produces: `EpisodeStore.apply(projectId, detection, pattern)` — one open row per pattern+dedupe_key; resolve after `resolveAfterClearRuns`; cooldown; `supersedes`

When `config.patternsEnabled` is false, `DetectionRunner.runProject` stays exactly as today (legacy detectors + `ProblemStore.upsert`).

When true and `patternsReady`:
1. Keep legacy detectors (they become plugin-kind starter patterns). Avoid double-writing the same finding: plugin patterns write through `EpisodeStore` with `pattern_id`; skip the old upsert for those five detector names.
2. Run journey findings from `pattern_session_hits` (share = hit sessions / exposure). Hits with `received_at` > 30 min late feed history, not a "now" finding. Windows use receive time.
3. Run aggregate patterns on rollup adapters only: `project_minute`, `project_hour`, `route_hour`, `issue_hour`, `pattern_hits`.
4. Correct route error counts with `rollup_route_hour.expected` at read time.
5. Cold start (<7 d baseline): only `coldStart` thresholds; store `learning=true`.
6. `SET LOCAL statement_timeout = '5s'` per pattern query.
7. Open finding fully explained by expected settings → resolve `expected_by_settings`.

Finding payload (spec §4.4): `signal`, `impact`, `scope`, `breakdown` (slice only if ≥5 sessions), `examples` (≤3 event ids), `hint`, `action`, `defHash`, `title_en`, `title_ar`, `hint_en`, `hint_ar`, `action_en`, `action_ar`.

- [ ] **Step 1: Write failing unit + db tests**

Unit: `endpoint_broken` fires when 1h failure share ≥0.2, lift ≥3, denominator ≥50.

DB: same fingerprint across two runner ticks updates `runs` and does not insert a second open row. After 3 clear runs, `status=resolved`. New episode blocked until cooldown.

Flag-off db test: `detection_runner_test.dart` still passes unchanged.

- [ ] **Step 2: Run tests to verify fail**

Run: `cd apps/server && dart test test/patterns/aggregate_evaluator_test.dart test/db/detection_runner_test.dart`

- [ ] **Step 3: Implement**

`ServerConfig.patternsEnabled` from `PATTERNS_ENABLED`, default false (`_bool(..., defaultValue: false)`). `patternsDir` from `PATTERNS_DIR`.

- [ ] **Step 4: Run tests**

Run: `cd apps/server && dart test test/patterns/aggregate_evaluator_test.dart && dart test -t db test/db/pattern_episodes_test.dart test/db/detection_runner_test.dart`

Expected: PASS. Flag off leaves legacy detectors unchanged.

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: write pattern findings as episodes`

---

### Task 11: Capabilities job

**Files:**
- Create: `apps/server/lib/patterns/capabilities.dart`
- Create: `apps/server/lib/retention/capabilities_scheduler.dart`
- Modify: `apps/server/bin/server.dart` (start scheduler only when `patternsEnabled`)
- Test: `apps/server/test/patterns/capabilities_test.dart`

**Interfaces:**
- Produces: `Map<String, bool> computeCapabilities(...)` keys: `sessions`, `screens`, `actions`, `network_all`, `slow_calls`, `success_body`, `content_length`, `screen_trail`, `route_trail`, `lifecycle_crumbs`, `failure_kind_v11`
- `sessions` true when ≥80% of sampled events have `session_id`

Missing `requires` → pattern does not run; API returns `needs: "Needs: …"` copy from spec §4.5.

- [ ] **Step 1: Failing test** — sample with 50% session ids → `sessions` false; pattern requiring `sessions` skipped.

- [ ] **Step 2: Run** `cd apps/server && dart test test/patterns/capabilities_test.dart` — FAIL

- [ ] **Step 3: Implement daily job**, lock name `pattern-capabilities`. Sample last 24 h rollups + ≤200 events.

- [ ] **Step 4: PASS**

- [ ] **Step 5: Commit** only if asked. Suggested: `feat: compute project detector capabilities`

---

### Task 12: Screens catalog API + critical screens

**Files:**
- Create: `apps/server/lib/store/screen_store.dart`
- Modify: `apps/server/lib/routes/api_routes.dart` (after problems routes ~L436)
- Test: `apps/server/test/db/screens_api_test.dart`

**APIs:**
- `GET /projects/<id>/screens?q=` → `{screens: [...], suggestions: [{a, b, label}]}`
- `POST /projects/<id>/screens/merge` body `{keep, alias}` — owner confirm
- `POST /projects/<id>/screens/unmerge` body `{alias}`
- `GET /projects/<id>/patterns/critical-screens` → `{criticalScreens: [...]}`
- `PUT /projects/<id>/patterns/critical-screens` body `{criticalScreens: ["..."]}` — 400 if any key missing from catalog

Responses omit session ids. Display names ≤120 chars, run through existing redaction (`apps/server/lib/util/redaction.dart`).

- [ ] **Step 1: Failing db test** — PUT unknown key → 400; GET after ingest shows catalog; merge then unmerge.

- [ ] **Step 2: Run** `cd apps/server && dart test -t db test/db/screens_api_test.dart` — FAIL

- [ ] **Step 3: Implement store + routes** using `_projectGuard(..., write: true)` on mutations.

- [ ] **Step 4: PASS**

- [ ] **Step 5: Commit** only if asked. Suggested: `feat: add discovered screens catalog API`

---

### Task 13: Feedback, precision, eligible badge

**Files:**
- Modify: `apps/server/lib/store/problem_store.dart` (`label` also inserts `problem_feedback`; optional `reason` ≤200, redacted)
- Modify: `apps/server/lib/routes/api_routes.dart` PATCH problems accepts `reason`
- Create: `apps/server/lib/patterns/precision.dart`
- Test: `apps/server/test/patterns/precision_test.dart`
- Test: `apps/server/test/db/problems_test.dart` (extend)

**Rules (spec §6):**
- Useful=`real`, Not useful=`false_alarm`, Not actionable=`not_actionable`, Duplicate=`duplicate`
- Precision = useful ÷ (useful + not useful + not actionable); duplicates excluded
- Eligible badge: precision ≥0.8 AND ≥10 labeled findings AND ≥14 days on the same version. No alerts. Version bump resets.
- Noisy: >20 findings/day (3-day average) — include on Patterns tab payload

- [ ] **Step 1: Failing tests** for precision math and PATCH with reason.

```dart
test('not_actionable counts as a miss', () {
  expect(patternPrecision(useful: 8, notUseful: 1, notActionable: 1, duplicate: 5), closeTo(0.8, 0.001));
});
```

- [ ] **Step 2–4: TDD cycle**

- [ ] **Step 5: Commit** only if asked. Suggested: `feat: train shadow patterns from problem feedback`

---

### Task 14: Dashboard Problems cards, Patterns tab, Critical screens

**Files:**
- Modify: `apps/dashboard/lib/screens/problems_screen.dart`
- Modify: `apps/dashboard/lib/services/api_client.dart`
- Modify: `apps/dashboard/lib/screens/project_settings_screen.dart` (`_labsTab` and settings nav)
- Create: `apps/dashboard/lib/screens/critical_screens_panel.dart`
- Modify: `apps/dashboard/test/problems_screen_test.dart`
- Create: `apps/dashboard/test/critical_screens_panel_test.dart`

**UI:**
- Relabel buttons: Useful / Not useful / Not actionable / Duplicate (API values unchanged).
- Card shows 5-part format: title + severity · signal before→after + window · where · likely cause · action. Use locale for `title_ar` vs `title_en`.
- Patterns tab: each starter id, status, `Needs: …`, eligible badge, noisy hint.
- Settings > Critical screens: searchable multi-select from catalog (name, last seen, sessions). Merge suggestions Confirm/Dismiss. Copy: `The tool never decides this for you`. No `TextField` for screen names.
- Proxy cards (`repeat_request`, `screen_bounce`): `inferred from repeated requests/navigation, not taps`.

- [ ] **Step 1: Failing widget tests**

```dart
testWidgets('critical screens picker has no free-text field', (tester) async {
  await tester.pumpWidget(MaterialApp(
    home: CriticalScreensPanel(
      screens: const [
        {'canonicalKey': '/login', 'displayName': 'Login', 'sessions': 12, 'lastSeen': '2026-12-20T00:00:00Z'},
      ],
      selected: {},
      suggestions: const [],
      onSave: (_) {},
      onMerge: (_, __) {},
      onUnmerge: (_) {},
    ),
  ));
  expect(find.byType(TextField), findsNothing);
  expect(find.text('The tool never decides this for you'), findsOneWidget);
});
```

Keep existing `ProblemLabelBar` test passing, or update labels and assert the same API values.

- [ ] **Step 2: Run** `cd apps/dashboard && flutter test test/problems_screen_test.dart test/critical_screens_panel_test.dart` — FAIL

- [ ] **Step 3: Implement UI** using existing `AppTheme` / `DashboardPanel`. Do not add a new card system.

- [ ] **Step 4: PASS**, then `flutter test` for the dashboard package.

- [ ] **Step 5: Browser check** (when implementing): Labs > Problems cards + Settings Critical screens. Confirm no free-text screen field.

- [ ] **Step 6: Commit** only if asked. Suggested: `feat: train detections and pick critical screens in Labs`

---

### Task 15: Retention, Docker image, flag wiring, purge

**Files:**
- Modify: `apps/server/lib/store/scout_store.dart` `purgeOperationalTables` — hits older than 14 d; resolved findings older than 180 d
- Modify: `apps/server/Dockerfile` — `COPY apps/server/patterns /app/patterns`
- Modify: `apps/server/lib/retention/detection_scheduler.dart` only if runner needs config (prefer passing `ServerConfig` into `DetectionRunner`)
- Test: `apps/server/test/db/table_retention_test.dart` (add hit purge case)

- [ ] **Step 1: Failing retention test** for 14 d hits.

- [ ] **Step 2–4: TDD**

- [ ] **Step 5: Full verification**

```bash
cd packages/scout_models && dart analyze && dart test
cd apps/server && dart analyze && dart test && dart test -t db
cd apps/dashboard && flutter test
```

Expected: all green. `PATTERNS_ENABLED` unset/false.

- [ ] **Step 6: Commit** only if asked. Suggested: `feat: ship smart detector T1 behind PATTERNS_ENABLED`

---

## Spec coverage (T1)

| Spec | Task |
|---|---|
| §4.1 pattern JSON + validator | 4, 7 |
| §4.2 16 starter patterns | 7, 8 |
| §4.3 journey on friction batch; 5 min runner | 9, 10 |
| §4.4 episodes + 5-part payload | 10, 14 |
| §4.5 capabilities | 11 |
| §4.6 screens catalog + critical screens | 2, 12, 14 |
| §4.7 expected settings win | 5, 8, 10 |
| §4.8 inference T1 (flows learned in T2) | 3 |
| §6 feedback / precision / eligible badge | 13, 14 |
| §8 AR/EN templates | 7, 10, 14 |
| §9 migration 067 + retention | 1, 15 |
| §10 privacy | 9, 12, 14 |
| §11 `PATTERNS_ENABLED=false` | 10, 15 |
| §13 error handling | 4, 6, 7, 9, 10 |
| §14 T1 tests | 1–15 |
| T2/T3 | not in this plan |

## Execution notes

- `smart-detector-tasks/` is missing; do not block on it.
- Migration number is 067 (064 unused; 065 and 066 exist).
- After code changes, `graft build` is not required for queries (graph refreshes itself).
- Dashboard verification needs a running local stack (`./dev`) if UI is in scope for the session.
