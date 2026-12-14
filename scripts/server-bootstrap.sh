#!/usr/bin/env bash
# First-time Hetzner setup (run once on the server via deploy, or manually over SSH).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

echo "==> Checking container runtime..."
if command -v podman >/dev/null 2>&1; then
  podman --version
  systemctl enable --now podman.socket 2>/dev/null || true
elif command -v docker >/dev/null 2>&1; then
  docker --version
else
  echo "Installing podman..."
  apt-get update -qq
  apt-get install -y podman podman-compose
  systemctl enable --now podman.socket
fi

if [[ ! -f .env ]]; then
  echo "Missing .env — deploy uploads it from your Mac."
  exit 1
fi

chmod +x "${ROOT}/scripts/pg-tune.sh" "${ROOT}/scripts/backup-db.sh" "${ROOT}/scripts/restore-db-test.sh"
bash "${ROOT}/scripts/pg-tune.sh"

# Podman publishes ports via FORWARD (routed), not INPUT — both rules are required.
if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
  # shellcheck disable=SC1091
  set -a && source .env && set +a
  PORT="${PORT:-8080}"
  ufw allow "${PORT}/tcp" 2>/dev/null || true
  ufw route allow "${PORT}/tcp" 2>/dev/null || true
  echo "==> UFW allow + route allow for tcp/${PORT}"
fi

# Host watchdog: probes published PORT from the host (catches dead Podman conmon forward).
if command -v systemctl >/dev/null 2>&1 && [[ -d /etc/systemd/system ]]; then
  chmod +x "${ROOT}/scripts/watchdog-scout.sh"
  mkdir -p /var/lib/scout-logger
  UNIT_SRC="${ROOT}/infra/systemd"
  if [[ -f "${UNIT_SRC}/scout-watchdog.service" && -f "${UNIT_SRC}/scout-watchdog.timer" ]]; then
    sed "s|/opt/scout-logger|${ROOT}|g" "${UNIT_SRC}/scout-watchdog.service" \
      >/etc/systemd/system/scout-watchdog.service
    cp "${UNIT_SRC}/scout-watchdog.timer" /etc/systemd/system/scout-watchdog.timer
    systemctl daemon-reload
    systemctl enable --now scout-watchdog.timer
    echo "==> scout-watchdog.timer enabled (host /health every 1m)"
  fi
  for unit in scout-backup scout-restore-test; do
    if [[ -f "${UNIT_SRC}/${unit}.service" && -f "${UNIT_SRC}/${unit}.timer" ]]; then
      sed "s|/opt/scout-logger|${ROOT}|g" "${UNIT_SRC}/${unit}.service" \
        >/etc/systemd/system/${unit}.service
      cp "${UNIT_SRC}/${unit}.timer" /etc/systemd/system/${unit}.timer
      systemctl enable --now ${unit}.timer
      echo "==> ${unit}.timer enabled"
      # scout-backup.timer nightly dump; scout-restore-test.timer monthly restore.
    fi
  done
  systemctl daemon-reload
fi

echo "==> Server bootstrap OK ($(pwd))"
