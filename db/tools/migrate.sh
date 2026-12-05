#!/usr/bin/env bash
# Applies new database migrations as rakub_owner - the Linux counterpart of migrate.ps1
# (spec 48, used by the Railway "migrate" service).
#
# Runs db/migrations/*.sql in filename order. Files already recorded in
# hr.schema_migrations are skipped. If an applied file has changed since it was applied
# (SHA-256 differs), the script stops before applying anything.
#
# Connection: the standard libpq variables PGHOST, PGPORT, PGUSER (rakub_owner),
# PGPASSWORD and PGDATABASE. The password is never printed.
#
#   db/tools/migrate.sh           migrations only
#   db/tools/migrate.sh --seed    also runs db/seed/*.sql in filename order (first setup)
#
# RAKUB_MIGRATE_SEED=1 in the environment has the same effect as --seed.
# Sample data (db/seed/sample) is never loaded by this script.
set -euo pipefail

DB_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MIGRATIONS_DIR="$DB_ROOT/migrations"
SEED_DIR="$DB_ROOT/seed"

SEED=0
[ "${RAKUB_MIGRATE_SEED:-0}" = "1" ] && SEED=1
for arg in "$@"; do
  case "$arg" in
    --seed) SEED=1 ;;
    *) echo "ERROR: unknown option $arg (use --seed)" >&2; exit 2 ;;
  esac
done

for name in PGHOST PGUSER PGDATABASE; do
  if [ -z "${!name:-}" ]; then
    echo "ERROR: $name is not set." >&2
    exit 1
  fi
done

export PGCLIENTENCODING=UTF8
PSQL=(psql -X -w -v ON_ERROR_STOP=1)

fail() { echo "ERROR: $1" >&2; exit 1; }

table_exists="$("${PSQL[@]}" -A -t -c "SELECT to_regclass('hr.schema_migrations') IS NOT NULL")" \
  || fail "Cannot connect to $PGDATABASE as $PGUSER. Check PGHOST/PGPORT/PGPASSWORD."

declare -A applied=()
if [ "$(echo "$table_exists" | tr -d '[:space:]')" = "t" ]; then
  while IFS=',' read -r fname checksum; do
    [ -n "$fname" ] && applied["$fname"]="$checksum"
  done < <("${PSQL[@]}" -A -t -F ',' -c "SELECT filename, checksum_sha256 FROM hr.schema_migrations ORDER BY filename") \
    || fail "Cannot read hr.schema_migrations."
fi

mapfile -t files < <(find "$MIGRATIONS_DIR" -maxdepth 1 -type f -name '*.sql' -printf '%f\n' | LC_ALL=C sort)

# Validate names and checksums before applying anything.
declare -A hashes=()
for f in "${files[@]}"; do
  [[ "$f" =~ ^[0-9]{3}_[a-z0-9_]+\.sql$ ]] || fail "Migration file name must look like 001_name.sql: $f"
  hash="$(sha256sum "$MIGRATIONS_DIR/$f" | cut -d' ' -f1)"
  hashes["$f"]="$hash"
  if [ -n "${applied[$f]:-}" ] && [ "${applied[$f]}" != "$hash" ]; then
    fail "Migration $f was changed after it was applied (checksum differs). Add a new migration instead of editing an applied one."
  fi
done

for f in "${files[@]}"; do
  if [ -n "${applied[$f]:-}" ]; then
    echo "SKIPPED  $f"
    continue
  fi
  if ! "${PSQL[@]}" -q -1 -f "$MIGRATIONS_DIR/$f"; then
    echo "FAILED   $f"
    fail "Migration $f failed. Nothing from this file was applied."
  fi
  if ! "${PSQL[@]}" -q -c "INSERT INTO hr.schema_migrations (filename, checksum_sha256) VALUES ('$f', '${hashes[$f]}')"; then
    echo "FAILED   $f"
    fail "Migration $f was applied but could not be recorded in hr.schema_migrations."
  fi
  echo "APPLIED  $f"
done

if [ "$SEED" = "1" ]; then
  mapfile -t seeds < <(find "$SEED_DIR" -maxdepth 1 -type f -name '*.sql' -printf '%f\n' | LC_ALL=C sort)
  for f in "${seeds[@]}"; do
    if ! "${PSQL[@]}" -q -1 -f "$SEED_DIR/$f"; then
      echo "FAILED   seed/$f"
      fail "Seed file $f failed."
    fi
    echo "SEEDED   seed/$f"
  done
fi

echo "Migrations complete."
