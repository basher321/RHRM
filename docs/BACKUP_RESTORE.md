# Backup and restore

## What is backed up

| Item | How | Where |
|---|---|---|
| The whole database (all schemas: `hr`, `audit`, `archive`) | `pg_dump -Fc --no-owner`, as `rakub_owner` | `RAKUB_BACKUP_DIR\<kind>\rakub_<yyyymmdd_HHMM>\rakub_<yyyymmdd_HHMM>.dump` |
| A checksum and file list | `manifest.json` (sha256 of the dump, list of stored files) | same folder |
| Uploaded documents and report files (`RAKUB_FILE_STORE_DIR`) | incremental copy: new and changed files only, nothing ever deleted | `RAKUB_BACKUP_DIR\files\` |

Every run is recorded in `hr.backup_runs` (Backup page, `GET /api/v1/ops/backups`).
The encryption key `RAKUB_ENC_KEY` is **not** in any backup: keep a sealed copy offline.
Without it the encrypted NID, E-TIN and bank account numbers in a backup cannot be read.

## Schedule and retention

| When | What | Kind |
|---|---|---|
| Every night 23:30 | `python -m app.backup run` | 1st of month: monthly; Sunday: weekly; otherwise daily |
| Sunday 05:00 | `python -m app.backup verify --latest` | |
| Any time | `backend\tools\backup_now.ps1` | manual (followed by a verification) |

Kept: 14 daily, 8 weekly, 12 monthly, 10 manual (settings `RAKUB_BACKUP_KEEP_*`). Only
backup folders inside `RAKUB_BACKUP_DIR` are ever deleted, and the most recent successful
backup is never deleted. Copy `RAKUB_BACKUP_DIR` to a second site (tape, another
building, the DR server) at least weekly.

## Settings

```
RAKUB_BACKUP_DIR=F:\rakub_backups
RAKUB_BACKUP_DB_DSN=postgresql://rakub_owner@localhost:5432/rakub_hr
RAKUB_PG_BIN=C:\Program Files\PostgreSQL\16\bin
```

The DSN has **no password**: `pg_dump` reads it from `pgpass.conf` of the account that
runs the task. The tool never prints the DSN.

## Verification

`python -m app.backup verify [--latest | --id N]` checks that:

1. `manifest.json` still has the checksum recorded in `hr.backup_runs`;
2. the dump still has the checksum in the manifest;
3. every file in the manifest is present in `RAKUB_BACKUP_DIR\files`;
4. `pg_restore --list` can read the dump and it contains `hr.employees` and `hr.pf_ledger`.

The result is stored in `hr.backup_runs.verify_status` (`ok` / `failed`). Verification
does not restore anything.

## Monthly test restore (DBA)

Once a month a DBA proves that a backup can really be restored. The restore always goes
into a **separate** database, `rakub_restore_test`, never over the live database.

```powershell
$bin  = 'C:\Program Files\PostgreSQL\16\bin'
$dump = 'F:\rakub_backups\monthly\rakub_20261201_2330\rakub_20261201_2330.dump'

# 1. A fresh, empty test database (as the postgres superuser).
& "$bin\psql.exe" -U postgres -c "CREATE DATABASE rakub_restore_test OWNER rakub_owner ENCODING 'UTF8' TEMPLATE template0"

# 2. Extensions used by the schema (pgcrypto, btree_gist) are created by the dump itself
#    when the restoring role may create them; otherwise create them first as postgres.

# 3. Restore into the test database only.
& "$bin\pg_restore.exe" -U rakub_owner -d rakub_restore_test --no-owner --exit-on-error $dump

# 4. Check it.
& "$bin\psql.exe" -U rakub_owner -d rakub_restore_test -c "SELECT count(*) FROM hr.employees"
& "$bin\psql.exe" -U rakub_owner -d rakub_restore_test -c "SELECT max(filename) FROM hr.schema_migrations"
```

Compare the counts with the live database, record the date and result in the operations
log, then remove the test database when it is no longer needed (a DBA decision, never done
by the application or its scripts).

Uploaded documents: copy the needed files back from `RAKUB_BACKUP_DIR\files` to the file
store with `robocopy` (without `/MIR` or `/PURGE`, so nothing in the store is deleted).

## Real recovery after a disaster

1. Prefer the DR replica (`DR_REPLICATION.md`): it is minutes behind, a backup is up to a
   day behind.
2. Otherwise a DBA restores the newest verified backup into a new database on the
   repaired or replacement server, as above, checks it, and points `RAKUB_DB_DSN` /
   `RAKUB_BACKUP_DB_DSN` at it.
3. Restore `RAKUB_ENC_KEY` from the sealed copy.
4. Copy the file store back from `RAKUB_BACKUP_DIR\files`.
