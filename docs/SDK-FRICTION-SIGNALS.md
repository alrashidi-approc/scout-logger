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
| `payload.screenTrail[]` with `route`, `navigationType`, `durationMs`, `at` | Navigation loops and stuck-loading reactions |
| `payload.network.durationMs` | Slow requests (project `networkSlowThresholdMs`, default 3000) |
| `payload.network.traceId` | Ties a slow/failed call to backend logs |
| `payload.network.hasResponse` / `statusCode` / `error` | Silent failures and drop-off after a failed call |
| Session `action: start` / `end` / `heartbeat` | Knows whether the visit ended |

Redact request/response bodies and query strings **before** the event leaves the device. Scout stores `payload` as JSON.

Honor remote **`trackNavigation`**. If navigation tracking is off, do not send trail-based friction (`nav_loop`, `stuck_loading`, rage/dead click routes that depend on the trail).

Keep using the existing batch endpoint: `POST {DSN}/v1/events/batch`. No new ingest path.

---

## 2. Server-derived kinds (no extra SDK events)

When the fields above are present, Scout derives friction only when a trigger **and** a user reaction are both present. Expected/ignored network rules, client-offline/cancelled calls, and image fetches never produce a signal. No SDK change is required.

Detector version **4**. Background/sleep durations over 180s, or a lifecycle pause during the call, are ignored. Image/media endpoints (`image`, `photo`, `avatar`, `picture`, `thumbnail`, `logo` path tokens) never produce network friction. Project `settings.friction.ignoredEndpoints` and expected-network rules always win.

| `kind` | Rule |
|--------|------|
| `nav_loop` | Named, non-hub screens: `A→B→A→B` within 30s only when a failure, error, or same-endpoint retry sits between the visits. `A→B→A` (one visit + Back) is not a loop. The same screen ≥ 3 times still needs a `pop`, no successful progress, and no successful network call. Unnamed/system/obfuscated routes are ignored, including lowercased `instance of '…'` names. |
| `stuck_loading` | Failed calls (no response, timeout, 4xx/5xx) followed by leaving **that** screen or ending the session. A 2xx/3xx is flagged only when the user went back or left **before** the response arrived. Forward navigation after HTTP 200 is progress, not friction. Unknown failures under 5s after Back are treated as cancelled requests. |
| `slow_request` | Duration ≥ `max(5s, 3 × typical latency)` for that endpoint (or ≥ `max(project slow threshold, 8s)` when the endpoint has < 30 samples), **and** the user retried, left, or ended the session. A slow 2xx/3xx with no reaction is omitted unless duration is ≥ 5× the endpoint baseline **and** ≥ 30s. Typical latency is looked up after mapping rollup `host/path` keys onto `normalizeRoute`. |
| `silent_failure` | No HTTP response or a timeout, not excluded by project settings, no `error`/`crash` in the next 30s, **and** the user retried, popped back, or ended the session within 30s. Unknown failures under 5s after retry or Back are ignored. Specific network errors (`connect_timeout`, `connection_refused`, …) still flag immediately. A slow 2xx/3xx is never `silent_failure`. |
| `drop_off` | Session ended and the last non-session event is `error`, `crash`, or an operational network failure after expected rules and fault overrides. Image/media fetches and background durations are ignored. Unnamed screens are not used as the group route. |
| `rate_anomaly` | The same `METHOD + route` is called ≥ 5 times within 15s. Image/media endpoints are ignored. |
| `long_dwell` | No longer emitted. Kept so older stored rows still render as **Long wait**. |

Dashboard labels: Navigation loop, Stuck loading, Long wait, Slow request, No response, user gave up, Left the flow, Repeated same request.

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
2. A 4s HTTP 200 with no user reaction shows neither **Slow request** nor **Silent failure**. A no-response timeout followed by a retry shows **No response, user gave up**.
3. Five taps on Pay shows **Rage click** with `target=PayButton` and no field values in the payload.
4. Turning off **Track navigation** stops trail-based signals.
