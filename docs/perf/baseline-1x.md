# Scout perf baseline — 1×

- generated: 2026-12-13T17:50:27.911393Z
- rate: 1× (0.5 events/s; 1× = 0.5/s ≈ 45k/day)
- duration: 240s
- batch size: 20
- projects: 4b0dcd59468e9d54342078055054bb7d, f11804af5b4f082a7be4069960230691
- mix: 70% network / 20% session / 10% error; countries KW/EG

## Ingest

| metric | value |
|---|---|
| batches | 6 |
| events sent | 120 |
| events accepted | 120 |
| rows/s | 0.50 |
| p50 | 1003 ms |
| p95 | 2391 ms |
| p99 | 2391 ms |
| 4xx batches | 0 |
| 5xx batches | 0 |
| DB size before | 9.68 MiB |
| DB size after | 11.05 MiB |
| DB growth/hour | 20.62 MiB |

## Dashboard p95

| endpoint | p95 ms | samples |
|---|---|---|
| projects | 41 | 16 |
| overview | 69 | 16 |
| events | 283 | 16 |
| search | 23 | 16 |
| issues | 8 | 16 |
| facets | 13 | 16 |
| sdk-health | 4 | 16 |
| stats | 89 | 16 |
| api-hits | 124 | 16 |
| waf | 35 | 16 |

Gate for later S2 tasks: no regression vs this baseline; target improvement on ingest p95 and the dashboard p95s above.
