# Friction signals — SDK requirements

What **`scout_logger_plus`** (and apps using it) should send so Scout can show session friction. Platform ingest, detection, and dashboard UI live in **scout-logger**. This file is the client contract for later SDK work.

**Related:** [SDK ↔ dashboard compatibility](./SDK-DASHBOARD-COMPAT.md) · [Scout Diagnosis](./SCOUT-DIAGNOSIS.md)

Scout watches **session and system state**, not the person using the app. Do not send field text, screenshots, clipboard, or other PII.

---

## 1. Keep sending (already required for useful detection)

These fields already feed server-side friction detection. Do not drop them.

| Field | Why Scout needs it |
|-------|--------------------|
| `payload.user.sessionId` or `payload.sessionId` | Groups events into one visit |
| `payload.screenTrail[]` with `route`, `navigationType`, `durationMs`, `at` | Navigation loops and long waits |
| `payload.network.durationMs` | Slow requests (project `networkSlowThresholdMs`, default 3000) |
| `payload.network.traceId` | Ties a slow/failed call to backend logs |
| `payload.network.hasResponse` / `statusCode` / `error` | Silent failures and drop-off after a failed call |
| Session `action: start` / `end` / `heartbeat` | Knows whether the visit ended |

Redact request/response bodies and query strings **before** the event leaves the device. Scout stores `payload` as JSON.

Honor remote **`trackNavigation`**. If navigation tracking is off, do not send trail-based friction (`nav_loop`, `long_dwell`, rage/dead click routes that depend on the trail).

Keep using the existing batch endpoint: `POST {DSN}/v1/events/batch`. No new ingest path.

---

## 2. Server-derived kinds (no extra SDK events)

When the fields above are present, Scout derives:

| `kind` | Rule |
|--------|------|
| `nav_loop` | Same normalized route appears 3+ times, or `A,B,A,B` |
| `long_dwell` | Trail step `durationMs >= 15000` |
| `slow_request` | Network `durationMs` ≥ project slow threshold |
| `silent_failure` | No HTTP response, or a slow 2xx/3xx, and no `error`/`crash` in the same session within 30s |
| `drop_off` | Session ended and the last non-session event is `error`, `crash`, or an operational network failure |
| `rate_anomaly` | Session has 20+ network events |

Dashboard labels: Navigation loop, Long wait, Slow request, Silent failure, Drop-off, High request rate.

---

## 3. On-device kinds (SDK later)

Rage and dead clicks cannot be inferred from current payloads. Detect them in the Flutter SDK, then send a normal log event.

| Kind | Rule |
|------|------|
| `rage_click` | 5 taps on the same widget/key within 2 seconds |
| `dead_click` | A tap with no navigation, network call, or meaningful state change within 1 second |

### Wire format

Send `type: log`, `level: warning`, `category: ui`:

```json
{
  "type": "log",
  "timestamp": "2026-12-13T10:00:00.000Z",
  "payload": {
    "message": "Rage click on PayButton",
    "level": "warning",
    "category": "ui",
    "environment": "production",
    "user": { "sessionId": "sess-abc" },
    "screen": { "currentRoute": "/checkout" },
    "friction": {
      "kind": "rage_click",
      "target": "PayButton",
      "count": 5,
      "route": "/checkout"
    }
  }
}
```

| Field | Required | Notes |
|-------|----------|--------|
| `friction.kind` | Yes | `rage_click` or `dead_click` |
| `friction.target` | Yes | Widget type or key only (`PayButton`, `checkout_submit`). Never the visible label if it can contain user data |
| `friction.count` | Rage only | Tap count in the window |
| `friction.route` | Recommended | Current route |

Scout already reads `payload.friction` when present and shows it on the session.

---

## 4. Privacy and performance

- Target names only. No text field values, no screenshots, no accessibility labels that echo user input.
- Keep detection cheap: ring buffers, no extra network except the friction event itself.
- Batch with other events. Respect existing flush interval and offline queue.
- Future remote flag (not in this platform MVP): `trackFriction`, default `false`, so apps opt in without a store release once the dashboard setting exists.

---

## 5. Verify after the SDK ships

1. Session with `/pay → /otp → /pay → /otp → /pay` shows **Navigation loop**.
2. A 4s HTTP 200 with no following error shows **Slow request** and **Silent failure**.
3. Five taps on Pay shows **Rage click** with `target=PayButton` and no field values in the payload.
4. Turning off **Track navigation** stops trail-based signals.
