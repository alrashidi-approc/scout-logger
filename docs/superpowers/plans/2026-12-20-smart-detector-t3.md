# Smart Detector T3 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship Layer 4 of the smart detector: heuristic semantic roles the owner confirms, `$role.*` runtime resolution, generalization of eligible project patterns into shape-only shared patterns, automatic shadow trials on other projects, promotion at ≥3 eligible projects, demotion, bilingual templates, and Settings > Labs > Roles. `PATTERNS_ENABLED` stays false.

**Architecture:** Pure Dart in `packages/scout_models` holds the fixed role list, EN+AR-transliteration heuristics, `$role` token parse, shared-shape validation, and AR/EN templates. Server stores mappings in `project_roles`, loads confirmed roles into `JourneyContext`, resolves `$role.X` at match time against that project’s confirmed screens/endpoints, and runs a 5-minute `SharedLibraryJob` that generalizes eligible patterns, opens trials, updates trial precision, promotes, and demotes. Dashboard adds a Roles panel with dropdowns only (no free-text keys).

**Tech Stack:** Dart 3.5, Shelf, PostgreSQL, Flutter Web, `package:test`, `flutter_test`.

**Spec:** `docs/superpowers/specs/2026-12-19-smart-detector-design.md` (same text as `docs/smart-detector-design.md`). T3 is spec §4.1 (`$role.*`), §4.6 (roles over canonical keys), §4.7 (shared trial uses the trial project’s expected settings), §7, §8, §9 T3 migration, §10, §13 T3 rules, §14 T3 tests, §15 step 4. `smart-detector-tasks/` is not in the repo; this plan follows those sections.

## Global Constraints

- Implement T3 only. Do not change T1/T2 behavior except the wiring T3 needs (`$role.*` resolution, catalog load of shared trials/promoted patterns, `daysOnVersion` so eligible can become true, `JourneyContext` role maps).
- Branch: `feat/smart-detector-t3` from `feat/smart-detector-t2` after T1+T2 files are committed. Do not implement T3 on a dirty T2 tree mixed with unrelated WIP.
- `PATTERNS_ENABLED=false` by default. Flag off: no role job, no shared-library job, no T3 writes, T1/T2 pattern code stays off, legacy detectors write as today.
- Flag on but `rolesReady` false: skip T3 work until migration 069 is applied. Flag on but `patternsReady` false: skip T3 too (T1 tables required).
- No new SDK releases. Infer from events apps already send.
- No LLM. Role suggestions are heuristic only. Names/hints stay fixed AR+EN templates.
- No outbound alerts. Nothing in this feature calls `NotificationService`.
- No retention change. Shared library tables are catalog data, not operational logs; do not purge `project_roles`, `shared_patterns`, or `shared_pattern_trials`.
- Configured expected events never match, count, hit, or appear as a problem on any project, including shared trials. A shared shape carries no origin-project settings.
- Shared shapes are rejected if they contain origin routes, screens, ids, or messages.
- Heuristics never overwrite an owner-confirmed role. Owner confirm is required before a mapping is used for `$role.*` resolution, generalization, or trial gating.
- Screen role keys are T1 catalog canonical keys with aliases resolved. Endpoint role keys come from `rollup_route_hour.route`. PUT accepts only those keys. Roles UI has no free-text key field.
- No opt-in toggle. Shared trials run on every other project that has the needed confirmed roles + capabilities.
- Promotion requires eligible on ≥3 projects (each: precision ≥0.8 AND ≥10 labeled findings AND ≥14 days on the same version). Two projects is not enough (today EPA + Egypt).
- Demotion when precision drops below 0.6 on ≥2 projects.
- Engine SQL: `SET LOCAL statement_timeout = '5s'` via `ScoutDb.timed('5s', ...)`. Timeout skips that pattern/job step and is counted.
- New tables and APIs never return session ids, user/install ids, IPs, emails, or raw messages.
- Commands: `dart analyze` + `dart test` in touched packages; `dart test -t db` against the dev compose DB; `flutter test` for dashboard changes.
- Commit only when the user asks. Suggested messages are listed per task.

---

## Scope of this plan

T3 from spec §15: roles + shared library.

Out of scope: alerting, LLM naming, new SDK, retention change, auto-confirming roles, auto-applying expected rules, writing origin routes into `shared_patterns.shape`.

## File map

| Path | Responsibility |
|---|---|
| `apps/server/lib/db/migrations/069_semantic_roles.sql` | `project_roles`, `shared_patterns`, `shared_pattern_trials` |
| `apps/server/lib/db/schema_requirements.dart` | `rolesReady` |
| `packages/scout_models/lib/src/semantic_role.dart` | Fixed role list, heuristics, `$role` token, confirmed-map helpers |
| `packages/scout_models/lib/src/shared_shape.dart` | Shape validator, generalizer, AR/EN templates |
| `apps/server/lib/patterns/journey_event.dart` | `JourneyContext.roleScreens` / `roleEndpoints` |
| `apps/server/lib/patterns/journey_matcher.dart` | Resolve `$role.X` instead of always returning false |
| `apps/server/lib/patterns/pattern_catalog.dart` | Load trial + promoted shared shapes for a project |
| `apps/server/lib/patterns/journey_runner.dart` | Load confirmed roles into journey context |
| `apps/server/lib/detectors/runner.dart` | Same role load; group aggregate routes by role when `groupBy` contains `role` |
| `apps/server/lib/scan/onboarding_scan.dart` | Load confirmed roles so scan replay can match `$role` shapes |
| `apps/server/lib/store/role_store.dart` | List/suggest/confirm roles; endpoint keys from rollups |
| `apps/server/lib/patterns/shared_library.dart` | Generalize, trial, backtest, precision, promote, demote |
| `apps/server/lib/retention/shared_library_scheduler.dart` | 5 min job, lock `shared-library` |
| `apps/server/bin/export_shared_patterns.dart` | Write promoted shapes as JSON for a repo PR |
| `apps/dashboard/lib/screens/roles_panel.dart` | Settings Roles picker, dropdowns only |
| `apps/dashboard/lib/screens/project_settings_screen.dart` | Labs > Roles panel |

Do not change `normalizeRoute`. Screen keys keep using `normalizeScreenKey`.

Locked decisions (spec left these as implementation):

- `$role.auth` on `screen` matches confirmed screen keys for that role. On `network.route` / `route` it matches confirmed endpoint keys. On any other field it is a no-match.
- Heuristic confidence: token hit `0.8`; position-only (first screen after launch is `home` or `auth`) `0.6`. Unmatched keys get no row (owner can still assign).
- Starter patterns with no literal screens/routes generalize with `$role` unused; they still cannot be promoted until ≥3 projects are eligible. T3 still generalizes **eligible** patterns (`project_patterns` rows and starter patterns that meet the §6 rule on that project).
- Trial backtest: for each new trial, replay the shared shape over the last 14 d of that project’s raw sessions (all sessions if ≤500, else 500 most recent), using that project’s `JourneyContext` (expected settings + confirmed roles). Store `hits` and `sessions` on the trial row. Do not store event ids on `shared_patterns`.
- `daysOnVersion` for a pattern@version is whole days since `MIN(first_detected_at)` of that pattern’s findings. T1 currently hardcodes `0`, which would make promotion impossible; T3 fixes that in `GET /projects/<id>/patterns` and in the shared-library eligibility check.
- GET `/projects/<id>/roles` refreshes heuristic suggestions for unconfirmed keys, then returns the list. PUT confirms owner mappings.

---

### Task 0: Branch

**Files:** none

- [ ] **Step 1: Confirm T1+T2 are saved**

Run: `git status --short` and `git branch --show-current`

Expected: T1+T2 work is committed on `feat/smart-detector-t2`. If T1 or T2 is still uncommitted, stop and ask the user to commit first. Do not start T3 on top of an uncommitted T2 mix.

- [ ] **Step 2: Create the T3 branch**

```bash
git checkout feat/smart-detector-t2
git checkout -b feat/smart-detector-t3
```

Expected: `Switched to a new branch 'feat/smart-detector-t3'`

- [ ] **Step 3: Commit** (only if the user asks)

Do not commit yet.

---

### Task 1: Migration 069 + `rolesReady`

**Files:**
- Create: `apps/server/lib/db/migrations/069_semantic_roles.sql`
- Modify: `apps/server/lib/db/schema_requirements.dart`
- Test: `apps/server/test/db/semantic_roles_migration_test.dart`

**Interfaces:**
- Consumes: existing `runMigrations`, `openTestDb`
- Produces: `SchemaRequirements.rolesReady` (`bool`). True when `project_roles` and `shared_patterns` exist. Keep `toJson()` unchanged.

- [ ] **Step 1: Write the failing test**

```dart
@Tags(['db'])
library;

import 'package:test/test.dart';

import 'test_db.dart';

Future<void> main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();

  test('069 creates role and shared-library tables', () async {
    final conn = await db.connect();
    final tables = await conn.execute('''
      SELECT tablename FROM pg_tables
      WHERE schemaname = 'public'
        AND tablename IN ('project_roles', 'shared_patterns', 'shared_pattern_trials')
    ''');
    expect({for (final r in tables) r[0] as String}, {
      'project_roles',
      'shared_patterns',
      'shared_pattern_trials',
    });
    final cols = await conn.execute('''
      SELECT column_name FROM information_schema.columns
      WHERE table_name = 'shared_patterns'
        AND column_name IN ('id', 'version', 'shape', 'origin_project_count', 'status', 'created_at')
    ''');
    expect(cols.length, 6);
    final schema = await db.ensureSchema();
    expect(schema.rolesReady, isTrue);
  });
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd apps/server && dart test -t db test/db/semantic_roles_migration_test.dart`

Expected: FAIL (`rolesReady` missing and/or tables missing)

- [ ] **Step 3: Write the migration and schema flag**

`apps/server/lib/db/migrations/069_semantic_roles.sql`:

```sql
-- T3: semantic roles + shared library. Shapes only; no origin project data.
-- Rollback: DROP TABLE IF EXISTS shared_pattern_trials, shared_patterns, project_roles;

CREATE TABLE IF NOT EXISTS project_roles (
  project_id  TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  kind        TEXT NOT NULL CHECK (kind IN ('screen', 'endpoint')),
  key         TEXT NOT NULL,
  role        TEXT NOT NULL,
  source      TEXT NOT NULL CHECK (source IN ('heuristic', 'owner')),
  confidence  DOUBLE PRECISION NOT NULL DEFAULT 0,
  confirmed   BOOLEAN NOT NULL DEFAULT FALSE,
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (project_id, kind, key)
);

CREATE TABLE IF NOT EXISTS shared_patterns (
  id                    TEXT PRIMARY KEY,
  version               INT NOT NULL,
  shape                 JSONB NOT NULL,
  origin_project_count  INT NOT NULL DEFAULT 1,
  status                TEXT NOT NULL CHECK (status IN ('candidate', 'trial', 'promoted', 'demoted')),
  created_at            TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS shared_pattern_trials (
  shared_id    TEXT NOT NULL REFERENCES shared_patterns(id) ON DELETE CASCADE,
  project_id   TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
  status       TEXT NOT NULL,
  precision    DOUBLE PRECISION,
  labeled      INT NOT NULL DEFAULT 0,
  eligible_at  TIMESTAMPTZ,
  stats        JSONB NOT NULL DEFAULT '{}'::jsonb,
  PRIMARY KEY (shared_id, project_id)
);
```

In `schema_requirements.dart`:

- Add `required this.rolesReady` and `final bool rolesReady;`
- Query `pg_tables` for `project_roles`, `shared_patterns`
- Set `rolesReady: rolesHave.containsAll({'project_roles', 'shared_patterns'})`
- Do not add `rolesReady` to `toJson()`

- [ ] **Step 4: Run test to verify it passes**

Run: `cd apps/server && dart test -t db test/db/semantic_roles_migration_test.dart`

Expected: PASS

Also run: `cd apps/server && dart test -t db test/db/onboarding_scan_migration_test.dart test/db/smart_detector_migration_test.dart`

Expected: PASS (068/067 still apply)

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: add T3 roles and shared library tables`

---

### Task 2: Role list + heuristics (pure)

**Files:**
- Create: `packages/scout_models/lib/src/semantic_role.dart`
- Modify: `packages/scout_models/lib/scout_models.dart` (export)
- Test: `packages/scout_models/test/semantic_role_test.dart`

**Interfaces:**
- Produces:
  - `const semanticRoles` = `auth, onboarding, home, search, listing, detail, booking, payment, checkout, upload, profile, settings, notifications, support, other`
  - `class RoleGuess { final String role; final double confidence; }`
  - `RoleGuess? guessRole(String key, {bool firstAfterLaunch = false})`
  - `String? roleToken(dynamic value)` — returns `auth` for `"$role.auth"`, else null
  - `String canonicalRoleKey(String kind, String key, Map<String, String> aliasToCanonical)` — screen keys go through `normalizeScreenKey`; if the key is an alias, return the keep key

- [ ] **Step 1: Write the failing test**

```dart
import 'package:scout_models/scout_models.dart';
import 'package:test/test.dart';

void main() {
  test('fixed role list v1', () {
    expect(semanticRoles, [
      'auth',
      'onboarding',
      'home',
      'search',
      'listing',
      'detail',
      'booking',
      'payment',
      'checkout',
      'upload',
      'profile',
      'settings',
      'notifications',
      'support',
      'other',
    ]);
  });

  test('EN and AR-transliteration tokens map to roles', () {
    expect(guessRole('/login')!.role, 'auth');
    expect(guessRole('/tasjeel')!.role, 'auth');
    expect(guessRole('/mawid')!.role, 'booking');
    expect(guessRole('/pay')!.role, 'payment');
    expect(guessRole('/checkout')!.role, 'checkout');
    expect(guessRole('GET /search')!.role, 'search');
    expect(guessRole('/upload-photo')!.role, 'upload');
    expect(guessRole('/profile')!.role, 'profile');
    expect(guessRole('/home')!.role, 'home');
  });

  test('first screen after launch is home or auth', () {
    expect(guessRole('/splash', firstAfterLaunch: true)!.role, anyOf('home', 'auth'));
    expect(guessRole('/unknown-xyz'), isNull);
  });

  test('roleToken parses $role.auth and rejects others', () {
    expect(roleToken(r'$role.auth'), 'auth');
    expect(roleToken(r'$role.not_a_role'), isNull);
    expect(roleToken('/login'), isNull);
  });
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd packages/scout_models && dart test test/semantic_role_test.dart`

Expected: FAIL (`semanticRoles` not defined)

- [ ] **Step 3: Implement**

Create `packages/scout_models/lib/src/semantic_role.dart` with:

- Token dictionaries (lowercase, match on path segments and whole key after stripping `/`):
  - auth: `login|signin|sign-in|auth|otp|verify|tasjeel|dkhul`
  - onboarding: `onboarding|welcome|intro|start`
  - home: `home|dashboard|main|root`
  - search: `search|find|query|bahth`
  - listing: `list|listing|index|catalog`
  - detail: `detail|details|item|show`
  - booking: `book|appointment|reserve|slot|mawid|hajz`
  - payment: `pay|payment|invoice|daf`
  - checkout: `checkout|cart|basket`
  - upload: `upload|image|photo|attachment|scan|ocr`
  - profile: `profile|account|me|user|hesab`
  - settings: `settings|setting|preferences`
  - notifications: `notification|notifications|alerts`
  - support: `support|help|contact|faq`
- `guessRole`: score token hits at confidence `0.8`. If none and `firstAfterLaunch`, return `auth` when the key contains an auth token otherwise `home`, confidence `0.6`. Else null.
- `roleToken`: if value is a String starting with `$role.`, take the suffix; return it only if it is in `semanticRoles`.
- Export the new file from `scout_models.dart`.

- [ ] **Step 4: Run test**

Run: `cd packages/scout_models && dart analyze && dart test test/semantic_role_test.dart`

Expected: PASS

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: add semantic role heuristics`

---

### Task 3: Shared shape validator, generalizer, templates (pure)

**Files:**
- Create: `packages/scout_models/lib/src/shared_shape.dart`
- Modify: `packages/scout_models/lib/scout_models.dart` (export)
- Test: `packages/scout_models/test/shared_shape_test.dart`

**Interfaces:**
- Produces:
  - `String? validateSharedShape(Map<String, dynamic> shape)` — null if ok
  - `Map<String, dynamic>? generalizePattern({required Map<String, dynamic> definition, required Map<String, String> confirmedRoles})` — `confirmedRoles` keys are `screen:/login` or `endpoint:/pay`. Returns null when a literal screen/route has no confirmed role, or the result fails `validateSharedShape`.
  - `Map<String, String> sharedTemplates(Map<String, dynamic> shape)` with keys `title_en`, `title_ar`, `hint_en`, `hint_ar`, `action_en`, `action_ar`

- [ ] **Step 1: Write the failing test**

```dart
import 'package:scout_models/scout_models.dart';
import 'package:test/test.dart';

void main() {
  final local = {
    'id': 'pay_retry',
    'version': 1,
    'family': 'journey',
    'kind': 'journey.sequence',
    'status': 'eligible',
    'origin': 'project',
    'title': 'Users retrying POST /pay after failures',
    'hint': 'Timeouts on /pay',
    'action': 'Check /pay',
    'scope': {
      'groupBy': ['network.method', 'network.route'],
    },
    'match': {
      'steps': [
        {
          'id': 'fail',
          'where': {'type': 'network', 'isError': true, 'network.route': '/pay', 'screen': '/checkout'},
          'count': 3,
          'within': '60s',
        },
      ],
    },
    'minSample': {'sessions': 10, 'exposure': 50},
    'coldStart': {'minSessions': 10, 'minShare': 0.03},
  };

  test('generalizer replaces confirmed literals and drops counts/regex/messages', () {
    final shape = generalizePattern(
      definition: {
        ...local,
        'match': {
          'steps': [
            {
              'id': 'fail',
              'where': {
                'type': 'network',
                'isError': true,
                'network.route': '/pay',
                'screen': '/checkout',
                'regex': 'timeout on empCard',
              },
              'count': 3,
              'within': '60s',
            },
          ],
        },
      },
      confirmedRoles: {'endpoint:/pay': 'payment', 'screen:/checkout': 'checkout'},
    );
    expect(shape, isNotNull);
    final encoded = shape.toString();
    expect(encoded.contains('/pay'), isFalse);
    expect(encoded.contains('/checkout'), isFalse);
    expect(encoded.contains('empCard'), isFalse);
    expect(shape!['origin'], 'shared');
    expect((shape['minSample'] as Map).containsKey('sessions'), isFalse);
    expect(validateSharedShape(shape), isNull);
  });

  test('generalizer returns null when a literal has no confirmed role', () {
    expect(
      generalizePattern(definition: local, confirmedRoles: {'endpoint:/pay': 'payment'}),
      isNull,
    );
  });

  test('shape validator rejects origin routes, screens, ids, messages', () {
    expect(validateSharedShape({...local, 'origin': 'shared'}), isNotNull);
    expect(
      validateSharedShape({
        'id': 'shared_x',
        'version': 1,
        'kind': 'journey.sequence',
        'origin': 'shared',
        'status': 'shadow',
        'match': {
          'steps': [
            {'id': 'a', 'where': {'message': 'boom'}},
          ],
        },
      }),
      isNotNull,
    );
  });

  test('templates are bilingual and use roles not origin routes', () {
    final t = sharedTemplates({
      'id': 'shared_retry',
      'kind': 'journey.sequence',
      'match': {
        'steps': [
          {
            'id': 'fail',
            'where': {'network.route': r'$role.payment'},
          },
        ],
      },
    });
    expect(t['title_en'], isNotEmpty);
    expect(t['title_ar'], isNotEmpty);
    expect(t['title_en']!.contains('/pay'), isFalse);
    expect(t['hint_ar'], isNotEmpty);
    expect(t['action_en'], isNotEmpty);
  });
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd packages/scout_models && dart test test/shared_shape_test.dart`

Expected: FAIL (`generalizePattern` not defined)

- [ ] **Step 3: Implement**

`validateSharedShape` walks the JSON and returns an error when:

- any string value equals an origin-looking path (`/` followed by a non-`$` segment, or `GET `/`POST ` + path) except `$role.*`, `$screen.critical`, `$settings.*`
- any map key is `message`, `session_id`, `sessionId`, `user_id`, `install_id`, `email`, `ip`
- `origin` is present and not `shared`
- `validatePattern` on the shape (with `origin: shared`, `status: shadow`) is non-null

`generalizePattern`:

1. Deep-copy the definition.
2. Walk every `where` / `exclude.where` map. For `screen` literals, look up `screen:<normalizeScreenKey(value)>`. For `network.route` / `route` literals, look up `endpoint:<value>`. Replace with `$role.<role>`. If lookup misses, return null.
3. Delete `regex` keys, `fixtures`, `message` fields.
4. Remove count-like keys from `minSample` (`sessions`, `exposure`, `denominator`) and keep `minShare` / relative fields. Same for `coldStart` (`minSessions`, `minDenominator` dropped; `minShare` / `minValue` kept).
5. Set `origin` to `shared`, `status` to `shadow`, `id` to `shared_<originalId>`.
6. Fill missing `title_en/ar`, `hint_en/ar`, `action_en/ar` from `sharedTemplates`.
7. Return null if `validateSharedShape` fails.

`sharedTemplates`: pick the first `$role.X` found in the shape, else the pattern `kind`. English + Arabic strings, no origin routes.

- [ ] **Step 4: Run test**

Run: `cd packages/scout_models && dart analyze && dart test`

Expected: PASS

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: generalize eligible patterns into shared shapes`

---

### Task 4: Promotion and demotion rules (pure)

**Files:**
- Modify: `apps/server/lib/patterns/precision.dart`
- Test: `apps/server/test/patterns/precision_test.dart`

**Interfaces:**
- Produces:
  - `bool sharedPromote({required int eligibleProjects})` → true only when `eligibleProjects >= 3`
  - `bool sharedDemote({required List<double> projectPrecisions})` → true when at least two values are `< 0.6`

- [ ] **Step 1: Write the failing test** (append to existing precision tests)

```dart
  test('promotion requires 3 eligible projects, not 2', () {
    expect(sharedPromote(eligibleProjects: 2), isFalse);
    expect(sharedPromote(eligibleProjects: 3), isTrue);
  });

  test('demotion when precision drops below 0.6 on 2 projects', () {
    expect(sharedDemote(projectPrecisions: [0.9, 0.5]), isFalse);
    expect(sharedDemote(projectPrecisions: [0.5, 0.4, 0.9]), isTrue);
  });
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd apps/server && dart test test/patterns/precision_test.dart`

Expected: FAIL (`sharedPromote` not defined)

- [ ] **Step 3: Implement**

```dart
bool sharedPromote({required int eligibleProjects}) => eligibleProjects >= 3;

bool sharedDemote({required List<double> projectPrecisions}) =>
    projectPrecisions.where((p) => p < 0.6).length >= 2;
```

- [ ] **Step 4: Run test**

Run: `cd apps/server && dart test test/patterns/precision_test.dart`

Expected: PASS

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: promote shared patterns at 3 projects`

---

### Task 5: `$role.*` runtime resolution

**Files:**
- Modify: `apps/server/lib/patterns/journey_event.dart` (`JourneyContext`)
- Modify: `apps/server/lib/patterns/journey_matcher.dart` (`_where`)
- Modify: `apps/server/lib/patterns/journey_runner.dart` (`_context`)
- Modify: `apps/server/lib/detectors/runner.dart` (`_patternContext`)
- Modify: `apps/server/lib/scan/onboarding_scan.dart` (`_context`)
- Test: `apps/server/test/patterns/journey_matcher_test.dart`
- Test: `apps/server/test/patterns/role_resolve_test.dart` (create)

**Interfaces:**
- Consumes: `roleToken` from Task 2
- Produces: `JourneyContext.roleScreens` (`Map<String, Set<String>>`) and `roleEndpoints` (`Map<String, Set<String>>`). Unresolved `$role.*` stays a no-match.

- [ ] **Step 1: Write the failing test**

```dart
import 'package:scout_models/scout_models.dart';
import 'package:scout_server/patterns/journey_evaluator.dart';
import 'package:scout_server/patterns/journey_event.dart';
import 'package:scout_server/util/issue_rules.dart';
import 'package:test/test.dart';

JourneyContext ctx({
  Map<String, Set<String>> screens = const {},
  Map<String, Set<String>> endpoints = const {},
  List<ExpectedNetworkResponse> expected = const [],
}) =>
    JourneyContext(
      expected: expected,
      faultOverrides: const {},
      issueRules: IssueRules(),
      ignoredIssueIds: const {},
      criticalScreens: const [],
      slowThresholdMs: 3000,
      roleScreens: screens,
      roleEndpoints: endpoints,
    );

void main() {
  final pattern = parsePattern({
    'id': 'shared_pay_fail',
    'version': 1,
    'family': 'journey',
    'kind': 'journey.sequence',
    'status': 'shadow',
    'origin': 'shared',
    'match': {
      'steps': [
        {
          'id': 'fail',
          'where': {'type': 'network', 'isError': true, 'network.route': r'$role.payment'},
        },
      ],
    },
    'exclude': {'expectedResponses': true},
  });

  test(r'$role.payment matches a confirmed endpoint', () {
    final hits = evaluateJourneys(
      patterns: [pattern],
      ctx: ctx(endpoints: {
        'payment': {'/pay'},
      }),
      events: [
        JourneyEvent(
          type: 'network',
          at: DateTime.parse('2026-12-20T10:00:00Z').toUtc(),
          method: 'POST',
          route: '/pay',
          isError: true,
        ),
      ],
    );
    expect(hits, hasLength(1));
  });

  test(r'unresolved $role.payment is a no-match', () {
    final hits = evaluateJourneys(
      patterns: [pattern],
      ctx: ctx(),
      events: [
        JourneyEvent(
          type: 'network',
          at: DateTime.parse('2026-12-20T10:00:00Z').toUtc(),
          method: 'POST',
          route: '/pay',
          isError: true,
        ),
      ],
    );
    expect(hits, isEmpty);
  });

  test('shared trial respects the trial project expected settings', () {
    final hits = evaluateJourneys(
      patterns: [pattern],
      ctx: ctx(
        endpoints: {
          'payment': {'/empCardImageM'},
        },
        expected: [
          ExpectedNetworkResponse(method: 'GET', path: '/empCardImageM', statusCodes: [404]),
        ],
      ),
      events: [
        JourneyEvent(
          type: 'network',
          at: DateTime.parse('2026-12-20T10:00:00Z').toUtc(),
          method: 'GET',
          route: '/empCardImageM',
          status: 404,
          isError: true,
        ),
      ],
    );
    expect(hits, isEmpty);
  });
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd apps/server && dart test test/patterns/role_resolve_test.dart`

Expected: FAIL (`roleScreens` named argument missing, or `$role` still no-match)

- [ ] **Step 3: Implement**

Add to `JourneyContext`:

```dart
this.roleScreens = const {},
this.roleEndpoints = const {},
```

```dart
final Map<String, Set<String>> roleScreens;
final Map<String, Set<String>> roleEndpoints;
```

In `_where`, replace `if (v is String && v.startsWith(r'$role.')) return false;` with:

```dart
final role = roleToken(v);
if (role != null) {
  if (k == 'screen') {
    final key = e.screen == null ? null : normalizeScreenKey(e.screen!);
    if (key == null || !(ctx.roleScreens[role]?.contains(key) ?? false)) return false;
    continue;
  }
  if (k == 'network.route' || k == 'route') {
    if (e.route == null || !(ctx.roleEndpoints[role]?.contains(e.route) ?? false)) return false;
    continue;
  }
  return false;
}
```

Add a helper used by journey runner, detection runner, and onboarding scan:

```dart
Future<({Map<String, Set<String>> screens, Map<String, Set<String>> endpoints})> loadConfirmedRoles(
  Session conn,
  String projectId,
) async {
  final screens = <String, Set<String>>{};
  final endpoints = <String, Set<String>>{};
  try {
    final rows = await conn.execute(
      Sql.named('''
        SELECT r.kind, r.key, r.role, s.alias_of, s.alias_confirmed
        FROM project_roles r
        LEFT JOIN project_screens s
          ON s.project_id = r.project_id AND s.canonical_key = r.key
        WHERE r.project_id = @pid AND r.confirmed = TRUE
      '''),
      parameters: {'pid': projectId},
    );
    for (final r in rows) {
      final kind = r[0] as String;
      var key = r[1] as String;
      final role = r[2] as String;
      if (kind == 'screen') {
        if (r[4] == true && r[3] != null) key = r[3] as String;
        screens.putIfAbsent(role, () => {}).add(normalizeScreenKey(key));
      } else if (kind == 'endpoint') {
        endpoints.putIfAbsent(role, () => {}).add(key);
      }
    }
  } catch (_) {}
  return (screens: screens, endpoints: endpoints);
}
```

Put `loadConfirmedRoles` in `apps/server/lib/store/role_store.dart` (created fully in Task 7). For this task, a top-level function in `role_store.dart` is enough; Task 7 adds the class.

Call it from the three `_context` methods and pass the maps into `JourneyContext`. If `project_roles` is missing, catch and use empty maps.

- [ ] **Step 4: Run test**

Run: `cd apps/server && dart test test/patterns/role_resolve_test.dart test/patterns/journey_matcher_test.dart`

Expected: PASS

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: resolve $role tokens from confirmed project roles`

---

### Task 6: Catalog loads shared trial and promoted patterns

**Files:**
- Modify: `apps/server/lib/patterns/pattern_catalog.dart`
- Create: `apps/server/test/db/catalog_shared_test.dart`

**Interfaces:**
- Consumes: `parsePattern`, `validateSharedShape`, `rolesReady` tables
- Produces: `loadEffectivePatterns` returns starters + project shadow/eligible rows + shared shapes whose trial row for this project is `trial` or whose `shared_patterns.status` is `promoted`. Shared ids that collide replace the starter of the same id only when the shared row is `promoted`. Trial shapes keep their `shared_*` id.

- [ ] **Step 1: Write the failing test**

```dart
@Tags(['db'])
library;

import 'dart:convert';

import 'package:postgres/postgres.dart';
import 'package:scout_server/patterns/pattern_catalog.dart';
import 'package:scout_server/store/scout_store.dart';
import 'package:test/test.dart';

import 'test_db.dart';

void main() async {
  final db = await openTestDb();
  if (db == null) return skipDbTests();
  final store = ScoutStore(db);

  final shape = {
    'id': 'shared_pay_fail',
    'version': 1,
    'family': 'journey',
    'kind': 'journey.sequence',
    'status': 'shadow',
    'origin': 'shared',
    'title_en': 'Failures on payment',
    'title_ar': 'إخفاقات على الدفع',
    'match': {
      'steps': [
        {
          'id': 'fail',
          'where': {'type': 'network', 'isError': true, 'network.route': r'$role.payment'},
        },
      ],
    },
  };

  test('trial loads only on the trial project; promoted loads everywhere; bad shape skipped', () async {
    final a = await store.createProject(name: 'shared-a', publicUrl: 'http://localhost');
    final b = await store.createProject(name: 'shared-b', publicUrl: 'http://localhost');
    final aid = a['id'] as String;
    final bid = b['id'] as String;
    final conn = await db.connect();
    await conn.execute(
      Sql.named('''
        INSERT INTO shared_patterns (id, version, shape, origin_project_count, status)
        VALUES ('shared_pay_fail', 1, @shape::jsonb, 1, 'trial')
      '''),
      parameters: {'shape': jsonEncode(shape)},
    );
    await conn.execute(
      Sql.named('''
        INSERT INTO shared_pattern_trials (shared_id, project_id, status)
        VALUES ('shared_pay_fail', @pid, 'trial')
      '''),
      parameters: {'pid': aid},
    );

    expect((await loadEffectivePatterns(db, aid)).map((p) => p.id), contains('shared_pay_fail'));
    expect((await loadEffectivePatterns(db, bid)).map((p) => p.id), isNot(contains('shared_pay_fail')));

    await conn.execute("UPDATE shared_patterns SET status = 'promoted' WHERE id = 'shared_pay_fail'");
    expect((await loadEffectivePatterns(db, bid)).map((p) => p.id), contains('shared_pay_fail'));

    await conn.execute(
      Sql.named('''
        INSERT INTO shared_patterns (id, version, shape, origin_project_count, status)
        VALUES ('shared_bad', 1, @shape::jsonb, 1, 'promoted')
      '''),
      parameters: {
        'shape': jsonEncode({
          ...shape,
          'id': 'shared_bad',
          'match': {
            'steps': [
              {'id': 'fail', 'where': {'network.route': '/pay'}},
            ],
          },
        }),
      },
    );
    expect((await loadEffectivePatterns(db, aid)).map((p) => p.id), isNot(contains('shared_bad')));
  });
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd apps/server && dart test -t db test/db/catalog_shared_test.dart`

Expected: FAIL (shared id not loaded)

- [ ] **Step 3: Implement**

After loading `project_patterns`, query:

```sql
SELECT sp.id, sp.shape, sp.status, t.status
FROM shared_patterns sp
LEFT JOIN shared_pattern_trials t
  ON t.shared_id = sp.id AND t.project_id = @pid
WHERE sp.status = 'promoted'
   OR (sp.status = 'trial' AND t.project_id = @pid AND t.status = 'trial')
```

Parse each shape with `parsePattern`. Skip invalid shapes. Catch missing-table errors (flag on, migration pending).

- [ ] **Step 4: Run test**

Run: `cd apps/server && dart test -t db test/db/catalog_shared_test.dart && dart test test/patterns/catalog_test.dart`

Expected: PASS

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: load shared trial and promoted patterns`

---

### Task 7: Role store, suggest, confirm API

**Files:**
- Create: `apps/server/lib/store/role_store.dart`
- Modify: `apps/server/lib/routes/api_routes.dart`
- Test: `apps/server/test/db/roles_api_test.dart`

**Interfaces:**
- Produces:
  - `GET /projects/<id>/roles` → `{ok, roles: [{kind, key, displayName?, role, source, confidence, confirmed}], roleList: semanticRoles}`
  - `PUT /projects/<id>/roles` body `{roles: [{kind, key, role}]}` confirms owner mappings
  - Unknown screen key, unknown endpoint key, or unknown role → 400
  - `PATTERNS_ENABLED` false → 404 (same as scan routes)
  - Response JSON contains no session ids

- [ ] **Step 1: Write the failing test**

Follow `apps/server/test/db/onboarding_scan_api_test.dart` for `ServerConfig(..., patternsEnabled: true/false)` and `createApp`.

Create the project, ingest a `/login` session the same way `screens_api_test.dart` does, backfill friction with `AnalyticsStore(db, patternsEnabled: true)`, then:

```dart
final conn = await db.connect();
final hour = DateTime.now().toUtc();
await conn.execute(
  Sql.named('''
    INSERT INTO rollup_route_hour (project_id, receive_hour, device_hour, route, calls)
    VALUES (@pid, @hr, @hr, '/pay', 3)
  '''),
  parameters: {'pid': pid, 'hr': DateTime.utc(hour.year, hour.month, hour.day, hour.hour)},
);

final listed = await api(on, 'GET', '/api/projects/$pid/roles');
expect(listed.statusCode, 200);
final body = jsonDecode(await listed.readAsString()) as Map<String, dynamic>;
expect(jsonEncode(body).contains('session'), isFalse);
final roles = (body['roles'] as List).cast<Map>();
expect(roles.any((r) => r['key'] == '/login' && r['role'] == 'auth'), isTrue);
expect(roles.any((r) => r['kind'] == 'endpoint' && r['key'] == '/pay' && r['role'] == 'payment'), isTrue);

final bad = await api(on, 'PUT', '/api/projects/$pid/roles', body: {
  'roles': [
    {'kind': 'screen', 'key': '/not-in-catalog', 'role': 'auth'},
  ],
});
expect(bad.statusCode, 400);

final ok = await api(on, 'PUT', '/api/projects/$pid/roles', body: {
  'roles': [
    {'kind': 'screen', 'key': '/login', 'role': 'auth'},
  ],
});
expect(ok.statusCode, 200);

final offRes = await api(off, 'GET', '/api/projects/$pid/roles');
expect(offRes.statusCode, 404);
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd apps/server && dart test -t db test/db/roles_api_test.dart`

Expected: FAIL (404 on GET roles)

- [ ] **Step 3: Implement store + routes**

`RoleStore.list`:

1. Load catalog screens where `alias_of IS NULL` (canonical). Resolve aliases: if a confirmed mapping exists on the keep key, aliases inherit it in the GET payload as the keep key only (one row per canonical screen).
2. Load distinct `route` from `rollup_route_hour` for the project (limit 500).
3. For each key with no `confirmed=true` row, upsert a heuristic guess from `guessRole`. First screen by `first_seen` uses `firstAfterLaunch: true`. Do not overwrite `source=owner` or `confirmed=true`.
4. Return rows.

`RoleStore.confirm`:

- Each item: `kind` in `screen|endpoint`, `role` in `semanticRoles`, screen key must exist in catalog as canonical (alias keys 400; client sends the keep key), endpoint key must exist in rollup routes.
- Upsert `source=owner`, `confirmed=true`, `confidence=1`.

Routes sit next to critical-screens. Use `scanGuard` (patterns flag) plus `_projectGuard`. PUT is write.

- [ ] **Step 4: Run test**

Run: `cd apps/server && dart test -t db test/db/roles_api_test.dart`

Expected: PASS

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: add project roles API`

---

### Task 8: Shared library job — generalize, trial, backtest

**Files:**
- Create: `apps/server/lib/patterns/shared_library.dart`
- Create: `apps/server/lib/retention/shared_library_scheduler.dart`
- Modify: `apps/server/bin/server.dart` (start scheduler when `patternsEnabled`)
- Test: `apps/server/test/db/shared_library_job_test.dart`

**Interfaces:**
- Consumes: `generalizePattern`, `loadConfirmedRoles`, `patternEligible`, `evaluateJourneys`, `buildJourney`
- Produces: `SharedLibraryJob.runAll()` which:
  1. For each project, computes eligibility of each effective pattern the same way Task 9 will (`patternPrecision` + `labeled` + `daysOnVersion`).
  2. For each eligible pattern, builds `confirmedRoles` from `project_roles`. Calls `generalizePattern`. On success, upserts `shared_patterns` with `status=trial` (or keeps `promoted`), `origin_project_count` = number of origin projects that generalized to this id.
  3. For every other project with needed confirmed roles + capabilities, inserts `shared_pattern_trials` `status=trial` if missing. Needed roles = every `$role.X` in the shape. Capabilities = the pattern `requires` list via `patternRunnable`.
  4. Runs the trial backtest described in Locked decisions; writes `stats: {hits, sessions}` only.
  5. Does not copy origin routes into `shape`. Rejected shapes are skipped.

- [ ] **Step 1: Write the failing test**

```dart
test('eligible pattern generalizes and trials on projects with confirmed roles', () async {
  // Create projects A, B, C via store.createProject.
  // Insert project_screens rows for /checkout on A and B.
  // Insert project_roles confirmed: A+B screen /checkout → checkout, endpoint /pay → payment.
  // Insert project_patterns on A with the Task 3 `local` definition, status eligible.
  // Insert 10 problem_feedback rows label=real for pay_retry@version 1 on A.
  // Insert one detected_problems row pattern_id=pay_retry, pattern_ver=1,
  //   first_detected_at = now() - interval '15 days'.
  await SharedLibraryJob(db).runAll();
  final conn = await db.connect();
  final shapes = await conn.execute("SELECT shape::text FROM shared_patterns");
  expect(shapes, isNotEmpty);
  expect(shapes.first[0].toString().contains('/pay'), isFalse);
  expect(shapes.first[0].toString().contains('/checkout'), isFalse);
  expect(shapes.first[0].toString().contains('session_id'), isFalse);
  final trialsB = await conn.execute(
    Sql.named('SELECT 1 FROM shared_pattern_trials WHERE project_id = @pid'),
    parameters: {'pid': bid},
  );
  expect(trialsB, isNotEmpty);
  final trialsC = await conn.execute(
    Sql.named('SELECT 1 FROM shared_pattern_trials WHERE project_id = @pid'),
    parameters: {'pid': cid},
  );
  expect(trialsC, isEmpty);
});
```

Use the real table columns from migrations 061/067 for `detected_problems` and `problem_feedback` (`id`, `project_id`, `problem_id`, `pattern_id`, `pattern_ver`, `label`).

- [ ] **Step 2: Run test to verify it fails**

Run: `cd apps/server && dart test -t db test/db/shared_library_job_test.dart`

Expected: FAIL (`SharedLibraryJob` missing)

- [ ] **Step 3: Implement job + scheduler**

Scheduler copies `CapabilitiesScheduler`: interval 5 minutes, lock `shared-library`, start only when `config.patternsEnabled` in `bin/server.dart`. Skip when `!(await db.ensureSchema()).rolesReady`.

Eligibility SQL (per project, pattern id, version):

```sql
SELECT
  count(*) FILTER (WHERE label = 'real')::int AS useful,
  count(*) FILTER (WHERE label = 'false_alarm')::int AS not_useful,
  count(*) FILTER (WHERE label = 'not_actionable')::int AS not_actionable
FROM problem_feedback
WHERE project_id = @pid AND pattern_id = @pat AND pattern_ver = @ver
```

```sql
SELECT MIN(first_detected_at)
FROM detected_problems
WHERE project_id = @pid AND pattern_id = @pat AND pattern_ver = @ver
```

`daysOnVersion` = `now - min` in whole days, or 0 if null.

Backtest: load last 14 d sessions (cap 500), `buildJourney` + `evaluateJourneys` with that project’s context. Count hits. Use `db.timed('5s', ...)`.

- [ ] **Step 4: Run test**

Run: `cd apps/server && dart test -t db test/db/shared_library_job_test.dart`

Expected: PASS

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: trial shared patterns on other projects`

---

### Task 9: Trial precision, promotion, demotion, promoted catalog

**Files:**
- Modify: `apps/server/lib/patterns/shared_library.dart`
- Modify: `apps/server/lib/routes/api_routes.dart` (`GET /projects/<id>/patterns` includes shared rows; `daysOnVersion` real)
- Test: `apps/server/test/db/shared_library_promote_test.dart`

**Interfaces:**
- After trials exist, each job run updates `shared_pattern_trials.precision`, `labeled`, and `eligible_at` from that project’s feedback on the shared pattern id.
- `sharedPromote` when ≥3 trial projects (including origin) have `eligible_at` set → `shared_patterns.status = promoted`.
- `sharedDemote` when ≥2 projects have precision `< 0.6` (and `labeled >= 10`) → `status = demoted`. Demoted shapes are not loaded by `loadEffectivePatterns`.
- Two eligible projects leave status `trial`.

- [ ] **Step 1: Write the failing test**

1. Insert a shared pattern in `trial`.
2. Insert trial rows for projects A, B with eligible feedback (precision 1.0, labeled 10, `eligible_at` set). Run job. Status stays `trial`.
3. Add project C eligible. Run job. Status `promoted`.
4. Set A and B precision to 0.5 with labeled 10. Run job. Status `demoted`.

- [ ] **Step 2: Run test to verify it fails**

Run: `cd apps/server && dart test -t db test/db/shared_library_promote_test.dart`

Expected: FAIL (status never becomes `promoted`)

- [ ] **Step 3: Implement**

In `SharedLibraryJob.runAll`, after opening trials:

- Refresh each trial’s precision from `problem_feedback` for that `shared_id`.
- Set `eligible_at = now()` when `patternEligible(...)` first becomes true; leave it once set unless version changes.
- Count projects with non-null `eligible_at`. If `sharedPromote`, set `promoted`.
- If `sharedDemote`, set `demoted`.

`GET /projects/<id>/patterns`:

- Replace `daysOnVersion: 0` with the Task 8 query.
- Append shared patterns loaded for this project (`origin: shared`, status trial/promoted).
- If a shared pattern needs a role the project has not confirmed, set `needs` to `Needs: confirm role <role>` (capabilities `needs` still wins if present).

- [ ] **Step 4: Run test**

Run: `cd apps/server && dart test -t db test/db/shared_library_promote_test.dart`

Expected: PASS

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: promote and demote shared patterns`

---

### Task 10: Export promoted shapes

**Files:**
- Create: `apps/server/bin/export_shared_patterns.dart`
- Test: `apps/server/test/db/export_shared_patterns_test.dart`

**Interfaces:**
- `dart run bin/export_shared_patterns.dart --out <dir>` writes one JSON file per `status=promoted` row, named `<id>.json`, containing only the shape (plus `title_en/ar` etc.). Files contain no project ids.

- [ ] **Step 1: Write the failing test**

Insert a promoted row whose shape is valid. Run the export function `exportSharedPatterns(db, outDir)` (extract from `main` so the test can call it). Expect `<id>.json` exists and `validateSharedShape` passes. Expect file text has no `project_id`.

- [ ] **Step 2: Run test to verify it fails**

Run: `cd apps/server && dart test -t db test/db/export_shared_patterns_test.dart`

Expected: FAIL (library missing)

- [ ] **Step 3: Implement** the bin + exported function. `main` loads `ServerConfig`, connects, writes files, prints the count.

- [ ] **Step 4: Run test**

Run: `cd apps/server && dart test -t db test/db/export_shared_patterns_test.dart`

Expected: PASS

- [ ] **Step 5: Commit** (only if the user asks)

Suggested: `feat: export promoted shared patterns as JSON`

---

### Task 11: Roles UI

**Files:**
- Create: `apps/dashboard/lib/screens/roles_panel.dart`
- Modify: `apps/dashboard/lib/services/api_client.dart`
- Modify: `apps/dashboard/lib/screens/project_settings_screen.dart` (Labs, under Critical screens)
- Test: `apps/dashboard/test/roles_panel_test.dart`

**Interfaces:**
- `fetchRoles(projectId)` GET `/api/projects/$projectId/roles`
- `saveRoles(projectId, roles)` PUT `{roles: [...]}`
- Panel lists screen and endpoint keys from the API. Each row has a `DropdownButton` of `semanticRoles`. Confirm button saves. No `TextField` for keys.
- Copy: `Suggestions only. Confirm a role before shared patterns can use it.`

- [ ] **Step 1: Write the failing widget test**

```dart
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scout_dashboard/screens/roles_panel.dart';

void main() {
  testWidgets('roles picker has no free-text key field', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: RolesPanel(
          roles: const [
            {
              'kind': 'screen',
              'key': '/login',
              'role': 'auth',
              'source': 'heuristic',
              'confidence': 0.8,
              'confirmed': false,
            },
          ],
          roleList: const ['auth', 'home', 'other'],
          onConfirm: (_) {},
        ),
      ),
    ));
    expect(find.byType(TextField), findsNothing);
    expect(find.text('/login'), findsOneWidget);
    expect(find.textContaining('Confirm a role'), findsOneWidget);
  });
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd apps/dashboard && flutter test test/roles_panel_test.dart`

Expected: FAIL (library missing)

- [ ] **Step 3: Implement UI** matching `CriticalScreensPanel` (panel, muted subtitle, no new card system). Wire `RolesSettings` like `CriticalScreensSettings`. Show the panel on the Labs tab under Critical screens, always (roles are project settings, not gated on the Problems flag).

- [ ] **Step 4: Run test**

Run: `cd apps/dashboard && flutter test test/roles_panel_test.dart test/critical_screens_panel_test.dart`

Expected: PASS

- [ ] **Step 5: Browser check** when implementing: Settings > Labs > Roles. Confirm a suggested `/login` → `auth`. Confirm there is no free-text key box.

- [ ] **Step 6: Commit** (only if the user asks)

Suggested: `feat: confirm semantic roles in Labs settings`

---

### Task 12: Flag wiring and full verification

**Files:**
- Modify: `apps/server/bin/server.dart` if Task 8 did not already start the scheduler
- Modify: `apps/server/lib/detectors/runner.dart` `_aggregateGroups` so a shared aggregate pattern with `source.groupBy` containing `role` buckets routes by confirmed endpoint role (unmapped routes stay ungrouped / skipped)
- Test: existing `apps/server/test/db/detection_runner_test.dart` still passes with flag off
- Test: `apps/server/test/db/roles_api_test.dart` already covers flag off 404

- [ ] **Step 1: Confirm flag off**

`PATTERNS_ENABLED` unset. `DetectionScheduler` still runs legacy detectors. `SharedLibraryScheduler` is not started.

- [ ] **Step 2: Full verification**

```bash
cd packages/scout_models && dart analyze && dart test
cd apps/server && dart analyze && dart test && dart test -t db
cd apps/dashboard && flutter test
```

Expected: all green. `PATTERNS_ENABLED` unset/false.

- [ ] **Step 3: Commit** (only if the user asks)

Suggested: `feat: ship smart detector T3 roles and shared library`

---

## Spec coverage (T3)

| Spec | Task |
|---|---|
| §4.1 `$role.*` validator already accepts; runtime resolution | 5 |
| §4.6 roles over canonical keys, aliases resolved | 2, 7 |
| §4.7 shared trial uses trial project expected settings | 5, 8 |
| §7 role list, heuristics, owner confirm | 2, 7, 11 |
| §7 generalize eligible patterns, drop literals | 3, 8 |
| §7 trial on every other project, no opt-in | 6, 8 |
| §7 promotion ≥3, demotion, export JSON | 4, 9, 10 |
| §7 shapes only cross projects | 3, 8 |
| §8 AR/EN templates | 3 |
| §9 migration 069 | 1 |
| §10 privacy | 3, 7, 8, 10 |
| §11 T3 after T2, flag default false | 0, 12 |
| §13 shapes rejected if origin data present | 3 |
| §14 T3 tests | 2–12 |
| T4 / alerts / LLM / new SDK | not in this plan |

## Execution notes

- T1+T2 on this checkout are still uncommitted on `feat/smart-detector-t2`. Task 0 blocks until that is saved.
- Migration number is 069. Next after 068.
- T1 matcher currently treats every `$role.*` as no match (`journey_matcher.dart` ~L181). Task 5 replaces that.
- `GET /patterns` currently hardcodes `daysOnVersion: 0`, so `eligible` is always false. Task 9 fixes that; promotion depends on it.
- `loadEffectivePatterns` today loads starters + `project_patterns` shadow/eligible only. Task 6 adds shared rows.
- Query `events`, not `events_p`.
- After code changes, `graft build` is not required for queries (graph refreshes itself).
- Dashboard verification needs a running local stack (`./dev`) if UI is in scope for the session.
- Promotion cannot fire in production until a third app (Mowassel/Mawid) is eligible; the code still implements the ≥3 rule and tests it with three fixture projects.
