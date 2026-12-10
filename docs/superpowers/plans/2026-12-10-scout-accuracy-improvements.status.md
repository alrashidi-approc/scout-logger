# Scout accuracy improvements — STATUS

> **Resume:** say `go` in a new session. Agent: read this file + the plan, continue at `next`, update this file after each task. **Delete this file when all in-repo tasks are done.**

| Field | Value |
|-------|--------|
| Plan | `docs/superpowers/plans/2026-12-10-scout-accuracy-improvements.md` |
| Branch | `feat/scout-accuracy-improvements` |
| Order | 1 → 3 → 2 → 4 → 5 → 6 (Task 7 = other repo, skip) |
| next | **Task 5** |
| Mode | No subagents; commit after each task |

## Tasks

| # | Task | Status | Commit |
|---|------|--------|--------|
| 1 | Normalize error/crash fingerprints | done | `b906c4b` |
| 3 | Crash filter = real crashes | done | `e274800` |
| 2 | Severity doesn’t inflate network transport | done | `6ceab89` |
| 4 | Network level / severity display | done | (pending commit) |
| 5 | Engineering report ranking | in_progress | |
| 6 | Default signal vs All views | pending | |
| 7 | SDK fingerprint parity (scout_logger_plus) | skipped | out of repo |

## Notes

- Task 1: PlatformException → type+code; Invalid image data → stable sig, no stack in hash.
- Task 3: `canonicalIssueEventType` demotes soft crash+ERROR; Crash chip = Fatal crashes; issueLevel → fatal.
- Task 2: transport/network volume capped below HIGH; server_error can still be high.
- Task 4: network `issueLevel` prefers fault/title/severity over calm payload INFO.
