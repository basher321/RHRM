#!/usr/bin/env bash
# Database setup for Railway (spec 48): the start command of the "migrate" service.
# Runs on every deploy and is safe to repeat:
#   1. roles rakub_owner/rakub_app/rakub_report and the database (010_cloud_roles_and_db.sql)
#      as Railway's postgres superuser; existing roles get the given passwords again;
#   2. new migrations as rakub_owner (db/tools/migrate.sh);
#   3. first install only (no migration applied before): starter data db/seed/*.sql and an
#      active Head Office (deploy/first_setup.sql);
#   4. when RAKUB_SUPERADMIN_PASSWORD is set and superadmin has no password yet: sets it
#      (superadmin must change it at first sign-in).
#
# Variables (Railway service variables; values are never printed):
#   RAKUB_SUPERUSER_URL   postgres superuser URL           (${{Postgres.DATABASE_URL}})
#   PGHOST, PGPORT        database private host and port   (${{Postgres.PGHOST}}, PGPORT)
#   RAKUB_DB_NAME         database name, default rakub_hr
#   RAKUB_OWNER_PW, RAKUB_APP_PW, RAKUB_REPORT_PW   role passwords
#   RAKUB_SUPERADMIN_PASSWORD   optional, first superadmin password
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
db_root="$(cd "$here/../db" && pwd)"

for name in RAKUB_SUPERUSER_URL PGHOST RAKUB_OWNER_PW RAKUB_APP_PW RAKUB_REPORT_PW; do
  if [ -z "${!name:-}" ]; then
    echo "ERROR: $name is not set." >&2
    exit 1
  fi
done
export PGPORT="${PGPORT:-5432}"
export PGDATABASE="${RAKUB_DB_NAME:-rakub_hr}"
export PGCLIENTENCODING=UTF8

echo "== 1. Roles and database"
psql -X -q -v ON_ERROR_STOP=1 "$RAKUB_SUPERUSER_URL" \
  -v db_name="$PGDATABASE" \
  -v owner_pw="$RAKUB_OWNER_PW" -v app_pw="$RAKUB_APP_PW" -v report_pw="$RAKUB_REPORT_PW" \
  -f "$db_root/bootstrap/010_cloud_roles_and_db.sql"

echo "== 2. Migrations"
export PGUSER=rakub_owner
export PGPASSWORD="$RAKUB_OWNER_PW"
fresh="$(psql -X -w -A -t -v ON_ERROR_STOP=1 -c "SELECT to_regclass('hr.schema_migrations') IS NULL")"
if [ "$(echo "$fresh" | tr -d '[:space:]')" = "t" ]; then
  echo "First install: starter data will be loaded."
  "$db_root/tools/migrate.sh" --seed
  echo "== 3. Head Office"
  psql -X -w -q -v ON_ERROR_STOP=1 -1 -f "$here/first_setup.sql"
else
  "$db_root/tools/migrate.sh"
fi
unset PGPASSWORD

if [ -n "${RAKUB_SUPERADMIN_PASSWORD:-}" ]; then
  echo "== 4. superadmin"
  export RAKUB_SETUP_APP_DSN="postgresql://rakub_app@${PGHOST}:${PGPORT}/${PGDATABASE}"
  PGPASSWORD="$RAKUB_APP_PW" python "$here/set_superadmin.py"
fi

echo "Railway database setup complete."
