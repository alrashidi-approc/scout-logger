# Load generator (S2-3)

`apps/server/bin/loadgen.dart` sends SDK-shaped batches at 1× / 10× / 100×.

| rate | events/s | meaning |
|---|---|---|
| 1× | 0.5 | today's ~45k events/day |
| 10× | 5 | ~0.5M/day |
| 100× | 50 | later S2 ingest gate |

Mix: 70% network, 20% session, 10% error. Two projects, `CF-IPCountry` KW/EG, repeated hot error fingerprints, realistic payload size (screen trail, breadcrumbs, network bodies).

## Run

Stack must be up (`./dev docker` or `./dev server`). Needs `DASHBOARD_API_KEY`.

```bash
./dev loadgen --dry-run --events 1000
./dev loadgen --rate 1 --duration 180 --out ../../docs/perf/baseline-1x.md
./dev loadgen --rate 10 --duration 180 --out ../../docs/perf/baseline-10x.md
./dev loadgen --rate 100 --duration 60 --out ../../docs/perf/baseline-100x.md
```

Reports land in `docs/perf/`. Later S2 tasks use those numbers as the gate: no regression, target improvement.

## Report fields

- ingest p50 / p95 / p99 (batch HTTP latency)
- 4xx / 5xx batch counts
- rows/s accepted
- DB size growth/hour (`pg_database_size`)
- p95 of the 10 heaviest dashboard reads from the Stage 2 audit (`projects`, `overview`, `events`, `search`, `issues`, `facets`, `sdk-health`, `stats`, `api-hits`, `waf`)
