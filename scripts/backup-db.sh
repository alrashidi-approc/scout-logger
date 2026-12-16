#!/usr/bin/env bash
# Nightly custom-format dump + 7 daily / 4 weekly rotation.
# Off-box copy when BACKUP_DEST is set (rsync path, or rclone remote like r2:bucket).
#
#   bash scripts/backup-db.sh
#
# Pre-deploy: set BACKUP_REUSE_MAX_AGE_HOURS=24 to hardlink the newest dump
# when it is still fresh, instead of another full pg_dump.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BACKUP_DIR="${BACKUP_DIR:-/var/lib/scout-logger/backups}"
DAY="${BACKUP_DATE:-$(date +%Y%m%d)}"

weekday() {
  if date -d "${DAY:0:4}-${DAY:4:2}-${DAY:6:2}" +%u >/dev/null 2>&1; then
    date -d "${DAY:0:4}-${DAY:4:2}-${DAY:6:2}" +%u
  else
    date -j -f %Y%m%d "$DAY" +%u
  fi
}

file_mtime() {
  # GNU stat (Linux) then BSD (macOS).
  stat -c %Y "$1" 2>/dev/null || stat -f %m "$1"
}

rotate() {
  local dir="$1" keep="$2"
  local files=()
  while IFS= read -r f; do
    files+=("$f")
  done < <(ls -1 "$dir"/scout-*.dump 2>/dev/null | sort)
  local extra=$(( ${#files[@]} - keep ))
  if (( extra > 0 )); then
    local i
    for ((i = 0; i < extra; i++)); do
      rm -f "${files[$i]}"
    done
  fi
}

# Newest dump under daily/ younger than HOURS, or empty.
freshest_dump() {
  local hours="$1"
  local latest=""
  local now max_age age mtime
  now="$(date +%s)"
  max_age=$((hours * 3600))
  latest="$(ls -1t "${BACKUP_DIR}/daily"/scout-*.dump 2>/dev/null | head -n 1 || true)"
  if [[ -z "$latest" || ! -f "$latest" ]]; then
    return 0
  fi
  mtime="$(file_mtime "$latest")"
  age=$((now - mtime))
  if (( age <= max_age )); then
    printf '%s\n' "$latest"
  fi
}

mkdir -p "${BACKUP_DIR}/daily" "${BACKUP_DIR}/weekly"
# Optional label (e.g. pre-deploy-<sha>) replaces the date in the dump name.
LABEL="${BACKUP_LABEL:-$DAY}"
OUT="${BACKUP_DIR}/daily/scout-${LABEL}.dump"

REUSED=0
REUSE_HOURS="${BACKUP_REUSE_MAX_AGE_HOURS:-}"
if [[ -n "$REUSE_HOURS" ]]; then
  FRESH="$(freshest_dump "$REUSE_HOURS" || true)"
  if [[ -n "$FRESH" ]]; then
    if [[ "$FRESH" == "$OUT" ]]; then
      echo "backup-db: reusing existing ${OUT} (within ${REUSE_HOURS}h)"
    else
      rm -f "$OUT"
      if ln "$FRESH" "$OUT" 2>/dev/null; then
        echo "backup-db: hardlinked ${FRESH} -> ${OUT} (within ${REUSE_HOURS}h)"
      else
        cp -f "$FRESH" "$OUT"
        echo "backup-db: copied ${FRESH} -> ${OUT} (within ${REUSE_HOURS}h)"
      fi
    fi
    REUSED=1
  fi
fi

if [[ "$REUSED" != "1" ]]; then
  if [[ -n "${BACKUP_DUMP_CMD:-}" ]]; then
    "$BACKUP_DUMP_CMD" "$OUT"
  else
    # shellcheck source=lib/load-env.sh
    source "${ROOT}/scripts/lib/load-env.sh"
    load_env "$ROOT"
    DB_USER="${POSTGRES_USER:-scout}"
    DB_NAME="${POSTGRES_DB:-scout}"
    if [[ "${BACKUP_SKIP_COMPOSE:-0}" == "1" ]]; then
      echo "BACKUP_SKIP_COMPOSE=1 requires BACKUP_DUMP_CMD"
      exit 1
    fi
    # </dev/null: podman exec would otherwise drain caller stdin (breaks
    # `ssh bash -s` deploy heredocs — migrate/up never ran after backup).
    bash "${ROOT}/scripts/compose.sh" exec -T db \
      pg_dump -U "$DB_USER" -Fc --no-owner --no-acl "$DB_NAME" </dev/null >"$OUT"
  fi
fi

if [[ "$(weekday)" == "7" ]]; then
  cp "$OUT" "${BACKUP_DIR}/weekly/scout-${DAY}.dump"
fi

rotate "${BACKUP_DIR}/daily" 7
rotate "${BACKUP_DIR}/weekly" 4

DEST="${BACKUP_DEST:-}"
if [[ -n "$DEST" ]]; then
  if command -v rclone >/dev/null 2>&1 && [[ "$DEST" == *:* ]]; then
    rclone copy "$BACKUP_DIR" "$DEST"
  else
    rsync -az "${BACKUP_DIR}/" "$DEST"
  fi
else
  echo "!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!"
  echo "WARNING: BACKUP_DEST is empty — backup is LOCAL-ONLY at:"
  echo "  ${BACKUP_DIR}"
  echo "Set BACKUP_DEST (rsync path or rclone remote) for an off-box copy."
  echo "!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!"
fi

echo "backup-db: ${OUT}"
