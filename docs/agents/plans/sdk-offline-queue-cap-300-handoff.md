# SDK handoff: offline queue — old retry behavior + cap 300

**Target repo:** `scout_logger_plus` (separate from this mono)  
**Requested by:** Scout Logger product  
**Goal:** Restore pre-1.1.0 “keep events in memory and retry until Scout is reachable” for **all** event types, with a hard cap of **300** and **drop oldest first** when full.

---

## 1. Verify current SDK (do this first)

In `scout_logger_plus`, confirm these are still true before changing anything:

| Check | Where | Expected today (1.1.x) |
|--------|--------|-------------------------|
| In-memory queue + periodic flush | `lib/src/event_queue.dart` | Yes |
| Disk store | `lib/src/event_store.dart` + `FileEventQueueStore` wired in `scout.dart` | Yes on mobile; no-op on web |
| What is persisted to disk | `isPersistedScoutEvent` | **Only** `crash` and `error` — **not** `network` / log / session |
| Cap | `maxPending` (default) | **200** |
| Drop policy when over cap | `_trim()` | Drops **non-persisted first** (network/logs before crash/error), then oldest |
| Backoff after failed ingest | `_backoff` / `_nextFlushAt` | Yes — flush no-ops until backoff window ends |
| Timestamp kept for later send | `IngestEvent.timestamp` set at enqueue in `scout.dart` `_enqueue` | Device time kept; server uses it as `occurred_at` |
| Connectivity flush | `Scout._watchConnectivity` | Flushes when back online; VPN often does **not** flip connectivity |

**Regression note (why product asked):** Before 1.1.0 the queue was unbounded, requeued **all** types on failure, and had no preferential trim. After 1.1.0, under VPN / unreachable Scout, `network` events are trimmed or lost across process death, so the dashboard no longer shows delayed calls with their real times.

---

## 2. Change to implement

### Behavior (required)

1. **Memory retry for every event type** (including `network`, logs, sessions, aggregates) — same as old way while the process is alive.
2. **`maxPending` default = 300** (was 200).
3. **When `_pending.length > maxPending`:** drop from the **front** (oldest first).  
   - Do **not** prefer dropping `network` over `crash`/`error`.  
   - FIFO: remove index `0` until length ≤ 300.
4. Keep existing: requeue full batch on failed/non-2xx send, periodic flush, urgent flush, hydrate on start, `from_cached` marking for disk-backed types.

### Keep as-is (unless product says otherwise)

| Piece | Decision |
|--------|----------|
| Disk persist scope | Keep **crash + error only** for now (survives kill). Memory holds the rest until cap. |
| Backoff + Retry-After | Keep (good for server load). |
| Server / dashboard | No change — already stores `occurred_at` from event `timestamp`. |
| Project remote config | No new project setting; behavior is always on in the SDK. |

### Optional follow-up (out of scope unless asked)

- Persist failed `network` events to disk as well (true offline across app kill).
- Raise or make `maxPending` configurable via `ScoutOptions` / remote config.

---

## 3. Suggested code touch points

```
lib/src/event_queue.dart
  - maxPending default: 200 → 300
  - _trim(): while (length > maxPending) removeAt(0);  // FIFO, no type filter

test/event_queue_test.dart
  - Cap at 300
  - When over cap, oldest gone first even if they are network and newest are crash
  - Failed flush still requeues network + crash together
```

`scout.dart` / `event_store.dart` — no change required for this ticket.

---

## 4. Acceptance checklist

- [ ] Default `maxPending` is **300**.
- [ ] Adding a 301st event drops the **oldest** pending event (any type).
- [ ] Failed ingest still requeues **network** events (not only crash/error).
- [ ] While app stays alive and Scout becomes reachable again (VPN off / network back), queued events flush with **original** `timestamp`s.
- [ ] Disk hydrate still restores crash/error after process restart.
- [ ] Existing event_queue unit tests updated; suite green.
- [ ] Changelog entry under next SDK version (e.g. 1.1.2 or 1.2.0).

---

## 5. Manual smoke (VPN / offline Scout)

1. Point app DSN at Scout; generate traffic.
2. Block Scout host (VPN / firewall) with app **still running**.
3. Generate >300 events of mixed types if testing trim; otherwise a handful of network failures.
4. Unblock Scout; wait ≤ flush interval (+ backoff if mid-window).
5. Dashboard: events appear with **Occurred** ≈ device time when they happened, not only receive time.
6. (Optional) Kill app while blocked: only crash/error should survive restart until disk scope is widened.

---

## 6. Out of scope for this handoff

- Scout server / dashboard code in this mono.
- New Project Settings toggle for the queue.
- Changing which levels/network scope are logged (remote SDK config).
)
