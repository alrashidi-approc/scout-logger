#!/usr/bin/env bash
# Host-side Scout watchdog — catches dead Podman port publish (conmon wedge).
# Probes http://127.0.0.1:$PORT/health from the host. After repeated failure:
# restart only `server` when Postgres is healthy; full compose down + up -d
# only when Postgres itself is down. Never down -v.
#
# Status / test on the VPS:
#   systemctl status scout-watchdog.timer
#   journalctl -u scout-watchdog.service -n 50 --no-pager
#   # Simulate outage: cd /opt/scout-logger && bash scripts/compose.sh stop
#   # Wait ~2 minutes; then: curl -sS http://127.0.0.1:8081/health
#
# Installed by scripts/server-bootstrap.sh (systemd timer every 1 minute).
set -euo pipefail

ROOT="${SCOUT_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
STATE_DIR="${SCOUT_WATCHDOG_STATE:-/var/lib/scout-logger}"
FAIL_FILE="${STATE_DIR}/watchdog-fails"
COOLDOWN_FILE="${STATE_DIR}/watchdog-last-recreate"
FAIL_THRESHOLD="${SCOUT_WATCHDOG_FAILS:-2}"
COOLDOWN_SECS="${SCOUT_WATCHDOG_COOLDOWN_SECS:-600}"
WAIT_SECS="${SCOUT_WATCHDOG_WAIT_SECS:-30}"
ENV_FILE="${SCOUT_ENV_FILE:-${ROOT}/.env}"

log() {
  echo "scout-watchdog: $*"
  logger -t scout-watchdog "$*" 2>/dev/null || true
}

compose() {
  if [[ -n "${SCOUT_COMPOSE:-}" ]]; then
    "$SCOUT_COMPOSE" "$@"
  else
    bash "${ROOT}/scripts/compose.sh" "$@"
  fi
}

mkdir -p "$STATE_DIR"

if [[ ! -f "$ENV_FILE" ]]; then
  log "missing ${ENV_FILE} — skip"
  exit 0
fi

# shellcheck disable=SC1090
set -a && source "$ENV_FILE" && set +a
PORT="${PORT:-8080}"

if curl -fsS --connect-timeout 3 --max-time 5 "http://127.0.0.1:${PORT}/health" >/dev/null 2>&1; then
  rm -f "$FAIL_FILE"
  exit 0
fi

fails=0
if [[ -f "$FAIL_FILE" ]]; then
  fails="$(cat "$FAIL_FILE" 2>/dev/null || echo 0)"
fi
fails=$((fails + 1))
echo "$fails" >"$FAIL_FILE"
log "health failed on :${PORT} (fail ${fails}/${FAIL_THRESHOLD})"

if [[ "$fails" -lt "$FAIL_THRESHOLD" ]]; then
  exit 0
fi

now="$(date +%s)"
if [[ -f "$COOLDOWN_FILE" ]]; then
  last="$(cat "$COOLDOWN_FILE" 2>/dev/null || echo 0)"
  if [[ "$last" =~ ^[0-9]+$ ]] && (( now - last < COOLDOWN_SECS )); then
    log "recreate skipped (cooldown ${COOLDOWN_SECS}s, last $((now - last))s ago)"
    exit 0
  fi
fi

cd "$ROOT"
if compose exec -T db pg_isready -U "${POSTGRES_USER:-scout}" -d "${POSTGRES_DB:-scout}" >/dev/null 2>&1; then
  log "restarting server only — postgres is healthy on :${PORT}"
  compose restart server
else
  log "recreating stack (compose down + up -d) — postgres unreachable"
  compose down
  compose up -d
fi
echo "$now" >"$COOLDOWN_FILE"
rm -f "$FAIL_FILE"

# Brief wait then report
for _ in $(seq 1 "$WAIT_SECS"); do
  if curl -fsS --connect-timeout 2 --max-time 3 "http://127.0.0.1:${PORT}/health" >/dev/null 2>&1; then
    log "recovered — http://127.0.0.1:${PORT}/health ok"
    exit 0
  fi
  sleep 1
done
log "recovery finished but health still failing on :${PORT}"
exit 1
