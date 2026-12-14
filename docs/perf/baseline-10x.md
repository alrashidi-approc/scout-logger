# Scout perf baseline — 10×

- generated: 2026-12-13T17:53:33.615281Z
- rate: 10× (5.0 events/s; 1× = 0.5/s ≈ 45k/day)
- duration: 180s
- batch size: 20
- projects: 4b0dcd59468e9d54342078055054bb7d, f11804af5b4f082a7be4069960230691
- mix: 70% network / 20% session / 10% error; countries KW/EG

## Ingest

| metric | value |
|---|---|
| batches | 45 |
| events sent | 900 |
| events accepted | 900 |
| rows/s | 5.00 |
| p50 | 582 ms |
| p95 | 1141 ms |
| p99 | 1793 ms |
| 4xx batches | 0 |
| 5xx batches | 0 |
| DB size before | 11.05 MiB |
| DB size after | 15.68 MiB |
| DB growth/hour | 92.42 MiB |

## Dashboard p95

| endpoint | p95 ms | samples |
|---|---|---|
| projects | 29 | 16 |
| overview | 27 | 16 |
| events | 24 | 16 |
| search | 44 | 16 |
| issues | 12 | 16 |
| facets | 12 | 16 |
| sdk-health | 1 | 16 |
| stats | 48 | 16 |
| api-hits | 76 | 16 |
| waf | 21 | 16 |

Gate for later S2 tasks: no regression vs this baseline; target improvement on ingest p95 and the dashboard p95s above.
