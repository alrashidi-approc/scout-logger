# Scout accuracy improvements — STATUS

> **Resume:** say `go` in a new session. Agent: read this file + the plan, continue at `next`, update this file after each task. **Delete this file when all in-repo tasks are done.**

| Field | Value |
|-------|--------|
| Plan | `docs/superpowers/plans/2026-12-10-scout-accuracy-improvements.md` |
| Branch | `feat/scout-accuracy-improvements` |
| Order | 1 → 3 → 2 → 4 → 5 → 6 (Task 7 = other repo, skip) |
| next | **Task 1** |
| Mode | No subagents; commit after each task |

## Tasks

| # | Task | Status | Commit |
|---|------|--------|--------|
| 1 | Normalize error/crash fingerprints | in_progress | |
| 3 | Crash filter = real crashes | pending | |
| 2 | Severity doesn’t inflate network transport | pending | |
| 4 | Network level / severity display | pending | |
| 5 | Engineering report ranking | pending | |
| 6 | Default signal vs All views | pending | |
| 7 | SDK fingerprint parity (scout_logger_plus) | skipped | out of repo |

## Notes

- Prefer extending `eventFingerprint` / `normalizeMessage` / `computeIssueSeverity` / `classifyNetworkFault`.
- Keep `v2:` fingerprint quiet-old-row behavior; only bump to `v3:` if hash inputs change incompatibly.
- Validation after deploy: EPA kuwait + Egypt Consualte (see plan).
