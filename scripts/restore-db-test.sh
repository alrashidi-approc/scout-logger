#!/usr/bin/env bash
# Restore the newest dump into a scratch database and drop it.
# Does not touch the live scout database.
#
#   bash scripts/restore-db-test.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BACKUP_DIR="${BACKUP_DIR:-/var/lib/scout-logger/backups}"
TARGET_DB="${RESTORE_TEST_DB:-scout_restore_test}"

latest="$(ls -1t "${BACKUP_DIR}/daily"/scout-*.dump 2>/dev/null | head -n 1 || true)"
if [[ -z "$latest" ]]; then
  echo "No dumps in ${BACKUP_DIR}/daily"
  exit 1
fi

if [[ -n "${RESTORE_PSQL:-}" ]]; then
  "$RESTORE_PSQL" "$latest" "$TARGET_DB"
  echo "restore-db-test: restored ${latest} into ${TARGET_DB}"
  exit 0
fi

# shellcheck source=lib/load-env.sh
source "${ROOT}/scripts/lib/load-env.sh"
load_env "$ROOT"
DB_USER="${POSTGRES_USER:-scout}"

compose() { bash "${ROOT}/scripts/compose.sh" "$@"; }

compose exec -T db psql -U "$DB_USER" -d postgres -v ON_ERROR_STOP=1 \
  -c "DROP DATABASE IF EXISTS ${TARGET_DB};"
compose exec -T db psql -U "$DB_USER" -d postgres -v ON_ERROR_STOP=1 \
  -c "CREATE DATABASE ${TARGET_DB};"
compose exec -T db pg_restore -U "$DB_USER" -d "$TARGET_DB" --no-owner --no-acl <"$latest"
rows="$(compose exec -T db psql -U "$DB_USER" -d "$TARGET_DB" -tAc "SELECT count(*) FROM schema_migrations")"
if [[ "${rows// /}" -lt 1 ]]; then
  echo "restore-db-test: schema_migrations empty after restore"
  exit 1
fi
compose exec -T db psql -U "$DB_USER" -d postgres -v ON_ERROR_STOP=1 \
  -c "DROP DATABASE IF EXISTS ${TARGET_DB};"
echo "restore-db-test: ${latest} restored (${rows} migrations)"
