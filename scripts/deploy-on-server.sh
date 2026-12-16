#!/usr/bin/env bash
# Runs on the VPS (invoked by scripts/deploy.sh over SSH).
# Must not be driven via `ssh bash -s <<EOF` — any child that reads stdin
# (pg_dump / podman exec) would consume the rest of the script and skip
# migrate + compose up -d.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

PORT="${PORT:-8080}"
DASHBOARD_WEB_PATH="${DASHBOARD_WEB_PATH:-scout/dashboard}"
DASHBOARD_WEB_PATH="${DASHBOARD_WEB_PATH#/}"
DASHBOARD_WEB_PATH="${DASHBOARD_WEB_PATH%/}"
PREDEPLOY_SHA="${PREDEPLOY_SHA:-unknown}"

bash scripts/server-bootstrap.sh
bash scripts/pg-tune.sh
# The watchdog would recreate the stack (killing migrations) while /health is down.
systemctl stop scout-watchdog.timer 2>/dev/null || true
trap 'systemctl start scout-watchdog.timer 2>/dev/null || true' EXIT

if [[ "${RESET_DB:-0}" == "1" ]]; then
  bash scripts/compose.sh down -v 2>/dev/null || true
fi

# Migrate with the new image; a failed migration aborts before the new server starts.
# podman-compose can't recreate db while the old server container depends on it, so stop all first.
bash scripts/compose.sh build server
bash scripts/compose.sh down 2>/dev/null || true
bash scripts/compose.sh up -d db

if [[ "${SKIP_PREDEPLOY_BACKUP:-0}" == "1" ]]; then
  echo "==> Skipping pre-deploy backup (SKIP_PREDEPLOY_BACKUP=1)"
else
  # Full dump only when nothing fresh exists; otherwise hardlink the latest dump.
  echo "==> Pre-deploy backup (pre-deploy-${PREDEPLOY_SHA})..."
  BACKUP_LABEL="pre-deploy-${PREDEPLOY_SHA}" \
    BACKUP_REUSE_MAX_AGE_HOURS="${BACKUP_REUSE_MAX_AGE_HOURS:-24}" \
    bash scripts/backup-db.sh </dev/null
fi

bash scripts/compose.sh run --rm server /app/migrate </dev/null
bash scripts/compose.sh down 2>/dev/null || true
bash scripts/compose.sh up -d
podman image prune -af >/dev/null 2>&1 || docker image prune -af >/dev/null 2>&1 || true

for i in $(seq 1 60); do
  if curl -fsS "http://127.0.0.1:${PORT}/health" >/dev/null 2>&1; then
    curl -fsS -o /dev/null -w "dashboard:%{http_code}\n" "http://127.0.0.1:${PORT}/${DASHBOARD_WEB_PATH}/"
    # Use exec — NOT compose run. podman-compose run --rm with
    # network_mode: service:db tears down the live server container.
    bash scripts/compose.sh exec -T server /app/migrate --backfills </dev/null \
      || echo "Warning: backfills failed — rerun: bash scripts/compose.sh exec -T server /app/migrate --backfills"
    bash scripts/compose.sh up -d
    if curl -fsS "http://127.0.0.1:${PORT}/health" >/dev/null 2>&1; then
      exit 0
    fi
    echo "Server lost health after backfills"
    break
  fi
  sleep 1
done

echo "Server did not become healthy within 60s"
bash scripts/compose.sh ps
bash scripts/compose.sh logs --tail=60 server
if bash scripts/compose.sh logs --tail=20 server 2>&1 | grep -q 'password authentication failed'; then
  echo ""
  echo "Postgres password mismatch — the data volume was initialized with a different POSTGRES_PASSWORD."
  echo "Fresh deploy (wipes scout data): RESET_DB=1 ./deploy"
fi
exit 1
