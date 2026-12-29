# Scout feature value review

Read-only review of current dashboard features after Stage 3. Each row is the question the feature answers, where the numbers come from, which conflicts still apply, and the keep / merge / remove decision for follow-up work.

Conflict numbers refer to the locked plan (`detection-audit-and-plan.md` §3).

| Feature | Question it answers | Data source | Conflicts | Decision |
|---|---|---|---|---|
| Overview | Is the app healthy right now, and which signal issues need a look? | `daily_stats` / `rollup_project_hour` for volume; `issues` for open/known counts; 24h default window. | #5 stored raw vs period totals; #9 Signal vs all; #13 known noise in rates; #15 log scope changes denominators. Overview now labels the active `networkLogScope`, counts known issues separately, and follows the Signal toggle. Error-rate numerator still uses event `is_error`, not the known bucket. | **Keep.** Next PR: exclude known-issue events from the error-rate numerator the same way spike monitors already skip ignored/expected. |
| Issues | Which groups are real problems, how bad, and who is affected? | `issues` plus signal columns (`priority`, `noise_reason`, `priority_reasons`). Period lists still join `events` when a search/facet is on. | #1–#4 grouping, expected rules, 404 critical, new-in-release. Signal now hides noise, device loops, expected, and ignored. | **Keep** as the triage surface. Follow-up: one fingerprint history after regroup, and expected rules that match transport failures. |
| Events | What happened on this call, screen, or crash, with enough context to reproduce it? | Raw `events` + `event_details`. Keyset cursor paging. Network detail is rebuilt from the stored payload. | #6 lifetime issue counts vs purged raw rows; #8 bodies/PII; #12 settings changes rewrite only a partial reclassify. Focus/All/Grouped already splits signal from volume. | **Keep.** Follow-up: never imply a purged event is still browsable from the issue count. |
| Sessions / friction | Which visits were painful, and what sequence caused it? | `app_sessions` for the list; friction kinds from session rows after backfill; timeline still reads raw events. | #7 friction columns on deploy; overview friction count is a second request. Sessions and Friction are two lists of the same visit. | **Merge** Friction into Sessions as a filter. Keep the timeline. Do not add a third visit list. |
| Users / devices | Who or which install is hitting problems, and can we find them? | `user_stats` / `device_stats` rollups for lists; detail pages still scan events. | Identity mode hashed/off no longer stores email/phone/name. Guest identity is a random install id. | **Keep.** Default hashed. Full identity is opt-in per project. |
| WAF | Which responses look like a WAF block, with enough body to hand to the edge team? | Raw event JSON / promoted network columns, capped export. | #8 All-scope bodies made Egypt WAF time out. Privacy defaults and failed-only bodies shrink that payload. | **Keep** behind the existing visibility toggle. Do not use WAF rejects as the app error rate. |
| API hits | Which endpoints are busy, slow, or failing, including healthy traffic the SDK no longer uploads? | `rollup_route_hour`, fed by network events and 60s SDK aggregates. Falls back to raw events if rollups are off. | #15 scope used to change the denominator overnight. Aggregates keep healthy-call counts when scope is errors+slow. | **Keep.** This is the rate surface. Overview error rate should eventually read the same rollup, not raw event counts. |
| Uptime | Is the customer's server reachable from Scout's probe location? | `uptime_probes`. | #16 probe region can show DOWN for a geo-restricted host. | **Keep**, labelled as probe-location reachability. Expected (region) hosts use employee 5XX / no-response traffic to detect a real outage; overnight silence stays Expected. |
| Health checks | Did the project's own check script pass against the servers the app depends on? | Script runs on the Scout server; results in `health_check_runs`. | Same geo/network caveat as uptime. Timeouts are often path, not app bugs. | **Keep.** Show last successful run beside uptime; do not merge the two statuses into one red/green. |
| Reports | What should an owner read without opening every screen? | Same stores as overview, issues, and stats. | Inherits overview/issues conflicts. | **Keep** as a snapshot. Do not invent a second definition of open issues. |
| Share links | Can someone outside the project see one issue, event, or uptime report? | Share token plus the same issue/event/uptime reads. | Shared issue detail still loads insights; expiry is the access control. | **Keep.** |
| Notifications | Who should be told, and when a spike or new issue is not just known noise? | `notification_deliveries`, issue signals, incident counts. Spike counts already drop ignored issues; expected issues are now dropped too. | #13, #18 later alert storms. Alerts stay off until Stage 4. | **Keep** configuration. Do not turn delivery on until signal hygiene is trusted. |

## Follow-up order

1. Overview error rate uses the same known-issue exclusion as spike monitors.
2. Merge Friction into Sessions.
3. API-hits rollup becomes the shared network denominator for overview rates.
4. Issue counts label lifetime vs browsable window after retention.
5. Uptime and health-check status stay separate, with probe location visible.
