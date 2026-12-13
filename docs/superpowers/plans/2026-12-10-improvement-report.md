# Per-app improvement report — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a Reports tab that outputs a ranked P0–P2 fix backlog for the app team (same shape as the EPA/Egypt handoff MDs), using engineering-weighted issues — not transport volume.

**Architecture:** New `ReportType.improvement` reuses `digestData` + existing `balancedTopIssues` engineering ranking. Server assigns P0/P1/P2 from type + event count; sections = Overview KPIs + Action backlog table + optional Network/ops appendix. Dashboard picks it up via `ReportType.values`. Markdown export helper for copy/paste handoff.

**Tech Stack:** `packages/scout_models`, `apps/server` ReportService, `apps/dashboard` reports screen (no new routes).

## Global Constraints

- Extend existing Report model/sections — no new API path if `/api/.../reports` already takes `type`.
- Engineering ranking weights already land crashes/errors before network.
- YAGNI: no email/Telegram digest in this plan (rank #5 later).

---

### Task 1: ReportType.improvement + priority helper tests

**Files:**
- Modify: `packages/scout_models/lib/src/report.dart`
- Modify: `packages/scout_models/test/report_test.dart`
- Modify: `apps/server/lib/reports/report_service.dart` (static `improvementPriority`)
- Modify: `apps/server/test/report_service_test.dart`

- [x] Add `improvement('improvement', 'Improvement Report')` to `ReportType`
- [x] `improvementPriority(type, count)` → `P0`|`P1`|`P2` with tests
- [x] `_improvementSections` + wire in `build`
- [x] `Report.toMarkdownBacklog()` for handoff copy
- [x] Dashboard: Improvement Report chip + copy handoff markdown button

**Priority rules (locked):**
- `crash` + count ≥ 50 → P0; else crash → P1
- `error` + count ≥ 500 → P0; ≥ 50 → P1; else P2
- `network` → P2 (appendix), never P0 in improvement backlog
- other → P2

**Backlog table columns:** Priority · Signal · Type · Version · Events
