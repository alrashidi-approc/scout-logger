#!/usr/bin/env bash
# One-command deploy: build dashboard locally → rsync → Podman/Docker on Hetzner.
#
#   ./deploy
#
# Local server compile uses standalone Dart 3.14.5 from
# ~/.local/dart-sdks/3.14.5/dart-sdk when that SDK is installed.
# SKIP_SERVER_BUILD=1 still skips the local compile; the VPS then needs Dart 3.14.5.
#
# Requires in .env:
#   HETZNER_HOST=root@YOUR_IP
#   HETZNER_DIR=/opt/scout-logger
#   PUBLIC_URL=https://your-domain-or-http://IP:8080
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if [[ "${DRY_RUN:-0}" == "1" ]]; then
  echo "Deploy order:"
  echo "  1. build dashboard + Linux server/migrate binaries"
  echo "  2. rsync to the VPS"
  echo "  3. rsync; ssh bash scripts/deploy-on-server.sh"
  echo "  4. compose build server"
  echo "  5. compose down; compose up -d db"
  echo "  6. backup-db.sh pre-deploy-<sha>          # reuse dump ≤24h; full pg_dump otherwise (SKIP_PREDEPLOY_BACKUP=1 to skip)"
  echo "  7. compose run --rm server /app/migrate   # schema + concurrent indexes; abort on failure"
  echo "  8. compose down"
  echo "  9. compose.sh up -d                       # restart only after migrate succeeds"
  echo " 10. wait for /health"
  echo " 11. compose exec server /app/migrate --backfills; compose up -d"
  exit 0
fi

# shellcheck source=lib/load-env.sh
source "${ROOT}/scripts/lib/load-env.sh"
# shellcheck source=lib/ssh-opts.sh
source "${ROOT}/scripts/lib/ssh-opts.sh"

load_env "$ROOT"
init_ssh_opts

HETZNER_HOST="${HETZNER_HOST:-}"
HETZNER_DIR="${HETZNER_DIR:-/opt/scout-logger}"
PORT="${PORT:-8080}"
DASHBOARD_WEB_PATH="${DASHBOARD_WEB_PATH:-scout/dashboard}"
DASHBOARD_WEB_PATH="${DASHBOARD_WEB_PATH#/}"
DASHBOARD_WEB_PATH="${DASHBOARD_WEB_PATH%/}"
RSYNC_SSH="$(rsync_ssh_shell)"

if [[ -z "$HETZNER_HOST" ]]; then
  echo "Set HETZNER_HOST in .env (e.g. HETZNER_HOST=root@46.62.217.25)"
  exit 1
fi

trap 'ssh_close_master "$HETZNER_HOST"' EXIT

if ! command -v rsync >/dev/null 2>&1; then
  echo "rsync required (macOS: xcode-select --install)"
  exit 1
fi

check_ssh "$HETZNER_HOST"
check_server_port "$HETZNER_HOST" "$PORT" "$HETZNER_DIR"

if [[ "${SKIP_DASHBOARD_BUILD:-0}" != "1" ]]; then
  if ! command -v flutter >/dev/null 2>&1; then
    echo "Flutter not found. Install Flutter or set SKIP_DASHBOARD_BUILD=1"
    exit 1
  fi
  if [[ "${SKIP_BUILD_BUMP:-0}" != "1" ]]; then
    bash "${ROOT}/scripts/bump-build.sh"
  fi
  echo "==> Building dashboard (flutter web)..."
  # Production bootstrap.json comes from PUBLIC_URL inside build-dashboard.sh
  # (sync-dashboard-bootstrap.sh is for local flutter run only).
  bash "${ROOT}/scripts/build-dashboard.sh"
  DASHBOARD_WEB_PATH="${DASHBOARD_WEB_PATH:-scout/dashboard}"
  DASHBOARD_WEB_PATH="${DASHBOARD_WEB_PATH#/}"
  DASHBOARD_WEB_PATH="${DASHBOARD_WEB_PATH%/}"
  INDEX="${ROOT}/apps/dashboard/build/web/index.html"
  if [[ -f "$INDEX" ]]; then
    sed -i '' "s|<base href=\"[^\"]*\">|<base href=\"/${DASHBOARD_WEB_PATH}/\">|" "$INDEX"
  fi
else
  echo "==> Skipping dashboard build (SKIP_DASHBOARD_BUILD=1)"
fi

if [[ ! -f "${ROOT}/apps/dashboard/build/web/index.html" ]]; then
  echo "Missing apps/dashboard/build/web — run without SKIP_DASHBOARD_BUILD=1"
  exit 1
fi

bash "${ROOT}/scripts/prepare-ca-certs.sh"

if [[ "${SKIP_SERVER_BUILD:-0}" != "1" ]]; then
  PINNED_DART_BIN="${HOME}/.local/dart-sdks/3.14.5/dart-sdk/bin"
  if [[ -x "${PINNED_DART_BIN}/dart" ]]; then
    PATH="${PINNED_DART_BIN}:${PATH}"
  fi
  if ! command -v dart >/dev/null 2>&1; then
    echo "Dart not found. Install Flutter/Dart or set SKIP_SERVER_BUILD=1 (builds on VPS — slow)"
    exit 1
  fi
  echo "==> Building server binary for Linux (local cross-compile)..."
  "${ROOT}/scripts/build-server.sh"
else
  echo "==> Skipping local server build (SKIP_SERVER_BUILD=1 — VPS will compile; may hang on pub get)"
  if [[ ! -f "${ROOT}/apps/server/server" || ! -f "${ROOT}/apps/server/migrate" ]]; then
    echo "Missing apps/server/server or apps/server/migrate — run without SKIP_SERVER_BUILD=1"
    exit 1
  fi
fi

echo "==> Fetching Linux Dart SDK for health-check scripts..."
bash "${ROOT}/scripts/fetch-dart-sdk.sh"

RSYNC_EXCLUDES=(
  --exclude .git
  --exclude .ship
  --exclude .dart_tool
  --exclude apps/dashboard/.dart_tool
  --exclude apps/server/.dart_tool
  --exclude packages/scout_models/.dart_tool
  --exclude packages/scout_logger_plus
  --exclude node_modules
  --exclude agent-transcripts
  # Tests + golden fixtures/failure dumps — not needed on the VPS
  --exclude apps/dashboard/test
  --exclude apps/server/test
  --exclude packages/scout_models/test
)

echo "==> Uploading to ${HETZNER_HOST}:${HETZNER_DIR}..."
ssh "${SSH_OPTS[@]}" "$HETZNER_HOST" "mkdir -p ${HETZNER_DIR}"
# shellcheck disable=SC2086
rsync -az --delete -e "${RSYNC_SSH}" "${RSYNC_EXCLUDES[@]}" "${ROOT}/" "${HETZNER_HOST}:${HETZNER_DIR}/"

echo "==> Uploading .env..."
# shellcheck disable=SC2086
rsync -az -e "${RSYNC_SSH}" "${ROOT}/.env" "${HETZNER_HOST}:${HETZNER_DIR}/.env"

if [[ "${RESET_DB:-0}" == "1" ]]; then
  echo "==> RESET_DB=1 — will wipe Postgres volume on server (all scout data lost)"
fi

PREDEPLOY_SHA="$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
echo "==> Bootstrap + build + start on server..."
# Run a real script file (rsynced above) — never `ssh bash -s <<EOF`.
# pg_dump/podman exec inherit stdin and would eat the rest of a heredoc,
# so migrate + compose up -d never ran after backup.
# Pass env via ssh env= so we avoid nested quote bugs on bash 3.2 / macOS.
ssh "${SSH_OPTS[@]}" "$HETZNER_HOST" \
  "export RESET_DB=${RESET_DB:-0} SKIP_PREDEPLOY_BACKUP=${SKIP_PREDEPLOY_BACKUP:-0} PREDEPLOY_SHA=${PREDEPLOY_SHA} PORT=${PORT} DASHBOARD_WEB_PATH=${DASHBOARD_WEB_PATH}; cd ${HETZNER_DIR} && bash scripts/deploy-on-server.sh"

IP="${HETZNER_HOST#*@}"
PUBLIC="${PUBLIC_URL:-http://${IP}:${PORT}}"

echo ""
echo "Deploy finished."
echo "  Health     ${PUBLIC}/health"
echo "  Dashboard  ${PUBLIC}/${DASHBOARD_WEB_PATH}/"
echo "  Logs       ssh ${HETZNER_HOST} \"cd ${HETZNER_DIR} && bash scripts/compose.sh logs -f server\""
echo "  Restart    ssh ${HETZNER_HOST} \"cd ${HETZNER_DIR} && bash scripts/compose.sh restart server\""
echo "  Watchdog   ssh ${HETZNER_HOST} \"systemctl status scout-watchdog.timer\""

HEALTH="$(ssh "${SSH_OPTS[@]}" "$HETZNER_HOST" "curl -sf -o /dev/null -w %{http_code} http://127.0.0.1:${PORT}/health" || true)"
HEALTH="${HEALTH:-000}"
if [[ "$HEALTH" != "200" ]]; then
  echo ""
  echo "Health check failed (${HEALTH}). Logs:"
  ssh "${SSH_OPTS[@]}" "$HETZNER_HOST" "cd ${HETZNER_DIR} && bash scripts/compose.sh logs --tail=40 server" || true
  exit 1
fi
