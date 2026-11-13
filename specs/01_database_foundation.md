# 01 - Database foundation

Purpose
Lay the base that every later database step builds on: roles, the local database,
schemas, extensions, shared helper functions, the audit trail, system parameters,
document number sequences, fiscal-year helpers and a migration runner. No HR business
tables are created in this step.

Scope
Exactly these files:
1. db/bootstrap/000_create_roles_and_db.sql - run once by the user as the postgres
   superuser. Creates roles rakub_owner, rakub_app, rakub_report (LOGIN, passwords
   taken from psql variables :'owner_pw', :'app_pw', :'report_pw', never written in
   the file), creates database rakub_hr_dev owned by rakub_owner with UTF8 encoding,
   and revokes CONNECT on it from PUBLIC, then grants CONNECT to the three roles.
2. db/migrations/001_foundation.sql - run as rakub_owner. Creates everything listed
   in Contract.
3. db/seed/001_parameters_and_sequences.sql - starter rows for hr.system_parameters
   and hr.number_sequences listed in Contract.
4. db/tools/migrate.ps1 - PowerShell runner (see Contract).
5. db/tools/run_tests.ps1 - PowerShell test runner (see Contract).
6. db/tests/t01..t08 - one file per acceptance criterion.
Nothing else: no employee, office, user or payroll table.

Contract
Extensions (created by rakub_owner in rakub_hr_dev): pgcrypto, pg_trgm, btree_gist.

Schemas: hr and audit, owned by rakub_owner. REVOKE CREATE ON SCHEMA public FROM PUBLIC.
rakub_app and rakub_report get USAGE on hr and audit, never CREATE.
ALTER ROLE rakub_app and rakub_report SET search_path = hr, public.

Table hr.schema_migrations
  filename TEXT PRIMARY KEY, checksum_sha256 TEXT NOT NULL,
  applied_at timestamptz NOT NULL DEFAULT now(), applied_by TEXT NOT NULL DEFAULT current_user.
  rakub_app and rakub_report: SELECT only.

Table audit.log
  id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  occurred_at timestamptz NOT NULL DEFAULT now(),
  user_id uuid NULL, client_ip TEXT NULL, request_id TEXT NULL,
  db_role TEXT NOT NULL DEFAULT current_user,
  table_name TEXT NOT NULL, row_id uuid NULL,
  action TEXT NOT NULL CHECK (action IN ('insert','update','delete')),
  old_data jsonb NULL, new_data jsonb NULL, changed_columns TEXT[] NULL.
  Indexes: BRIN on occurred_at; btree on (table_name, row_id); btree on user_id.
  rakub_app and rakub_report: SELECT only. No INSERT, UPDATE or DELETE for anyone
  except through the audit trigger function.

Table hr.system_parameters
  id uuid PK DEFAULT gen_random_uuid(),
  param_key TEXT NOT NULL,
  category TEXT NOT NULL CHECK (category IN ('functional','financial','security','system')),
  value_type TEXT NOT NULL CHECK (value_type IN ('text','integer','boolean','date','bps','poisha')),
  param_value TEXT NOT NULL,
  effective_from DATE NOT NULL DEFAULT current_date,
  description_en TEXT NOT NULL, description_bn TEXT NULL,
  is_editable BOOLEAN NOT NULL DEFAULT true,
  created_at, updated_at as per CLAUDE.md.
  UNIQUE (param_key, effective_from).
  rakub_app: SELECT, INSERT, UPDATE (no DELETE). rakub_report: SELECT.

Table hr.number_sequences
  id uuid PK, seq_key TEXT NOT NULL UNIQUE, prefix TEXT NOT NULL DEFAULT '',
  next_value BIGINT NOT NULL DEFAULT 1 CHECK (next_value >= 1),
  pad_width SMALLINT NOT NULL DEFAULT 6 CHECK (pad_width BETWEEN 1 AND 12),
  description_en TEXT NOT NULL, created_at, updated_at.
  rakub_app: SELECT only (numbers are taken only through hr.next_number).

Functions (all owned by rakub_owner, all with SET search_path = hr, pg_temp):
- hr.current_user_id() RETURNS uuid - reads current_setting('app.user_id', true);
  returns NULL when missing or empty; raises an error when set but not a valid uuid.
- hr.set_updated_at() RETURNS trigger - sets NEW.updated_at = now().
- audit.log_change() RETURNS trigger - SECURITY DEFINER. Writes one audit.log row per
  changed row with user_id from hr.current_user_id(), client_ip and request_id from
  session settings (NULL if missing), row_id from the row's id column when it is a
  uuid (else NULL), old_data / new_data as jsonb, and for updates changed_columns =
  the keys whose values differ.
- hr.attach_standard_triggers(p_table regclass) RETURNS void - adds a BEFORE UPDATE
  trigger calling hr.set_updated_at() if the table has an updated_at column, and an
  AFTER INSERT OR UPDATE OR DELETE FOR EACH ROW trigger calling audit.log_change().
  Safe to call twice (does not create duplicate triggers). EXECUTE revoked from
  PUBLIC; only rakub_owner may call it.
- hr.param(p_key TEXT, p_as_of DATE DEFAULT current_date) RETURNS TEXT - returns
  param_value of the row with the latest effective_from <= p_as_of. Raises an error
  that names the key when no row exists.
- hr.next_number(p_seq_key TEXT) RETURNS TEXT - SECURITY DEFINER. Locks the sequence
  row, returns prefix || lpad(next_value, pad_width, '0'), and increments next_value
  in the same statement. Raises an error naming the key when it does not exist.
  EXECUTE granted to rakub_app.
- hr.fiscal_year_of(p_date DATE) RETURNS SMALLINT - July-June year start
  (2026-06-30 -> 2025, 2026-07-01 -> 2026). IMMUTABLE.
- hr.fiscal_year_label(p_fy SMALLINT) RETURNS TEXT - 2025 -> '2025-26'. IMMUTABLE.
- hr.pf_half_of(p_date DATE) RETURNS TEXT - 'jul_dec' or 'jan_jun'. IMMUTABLE.

Attach standard triggers to hr.system_parameters and hr.number_sequences.

Default privileges: ALTER DEFAULT PRIVILEGES FOR ROLE rakub_owner IN SCHEMA hr
  GRANT SELECT, INSERT, UPDATE ON TABLES TO rakub_app; GRANT SELECT ON TABLES TO
  rakub_report; GRANT USAGE, SELECT ON SEQUENCES TO rakub_app. Revoke EXECUTE on
  functions from PUBLIC by default; grant per function as stated above.
  (hr.param, hr.current_user_id, fiscal helpers: EXECUTE to rakub_app and rakub_report.)

Seed (db/seed/001_parameters_and_sequences.sql), all effective_from 2000-01-01:
  security: session_timeout_minutes=15 (integer), password_min_length=10 (integer),
            password_expiry_days=90 (integer), max_failed_logins=5 (integer)
  functional: retirement_age_years=59 (integer, CONFIRM WITH RAKUB),
              prl_months=12 (integer, CONFIRM WITH RAKUB),
              fiscal_year_start_month=7 (integer)
  financial: pf_contribution_min_bps=500 (bps), pf_contribution_max_bps=2500 (bps),
             pf_interest_rate_bps=1300 (bps, CONFIRM WITH RAKUB),
             base_currency=BDT (text)
  number_sequences: personal_file_no (pad 4), pf_index_no (pad 5),
             authorised_signature_no (pad 5), office_order_no (prefix 'HRD-', pad 6).
  The seed is safe to run twice (ON CONFLICT DO NOTHING).

db/tools/migrate.ps1
  Connects as rakub_owner to rakub_hr_dev on localhost (password from pgpass, never
  asked or printed). Lists db/migrations/*.sql in filename order; skips files already
  in hr.schema_migrations (for 001 itself, the table does not exist yet - handle that);
  if an applied file's SHA-256 differs from the recorded checksum, stops with an error
  naming the file; applies each new file with psql -v ON_ERROR_STOP=1 -1, then records
  filename and checksum. Prints one line per file: APPLIED, SKIPPED or FAILED.
  Option -Seed also runs db/seed/*.sql in order after migrations.

db/tools/run_tests.ps1
  Runs db/tests/t*.sql in filename order as rakub_app with ON_ERROR_STOP=1. Stops at
  the first failure and names the file. Prints ALL TESTS PASSED at the end.

Functional rules
- rakub_app can never create, alter or drop any object (the spec's "no database-level
  modification from the front end" requirement).
- Every insert, update and delete on a table that has standard triggers produces
  exactly one audit.log row per affected row.
- The audit trail cannot be changed through rakub_app or rakub_report.
- hr.next_number never returns the same number twice, even under concurrent calls.
- A parameter change is a new row with a later effective_from; old values stay for
  history. hr.param returns the value valid on the date asked.

Edge cases
- app.user_id not set or set to '' -> audit row is written with user_id NULL; no error.
- app.user_id set to 'abc' -> the statement fails with a clear error.
- hr.param for a date before the first effective_from -> error naming the key.
- Future-dated parameter row -> not returned for today, returned for that date.
- migrate.ps1 run twice -> second run prints SKIPPED for every file and changes nothing.

Non-functional rules
- PostgreSQL 16 or newer. Every migration in one transaction.
- No sample HR data. No hard-coded passwords anywhere in the repository.
- Each test file leaves no data behind (wrap changes in BEGIN ... ROLLBACK).

Acceptance criteria (one test file each, run as rakub_app)
t01_roles        rakub_app is not superuser, owns no object in hr or audit, and
                 CREATE TABLE hr.x (...) fails with permission denied.
t02_extensions   pgcrypto, pg_trgm and btree_gist are installed; schemas hr and audit exist.
t03_updated_at   Updating a hr.system_parameters row changes updated_at.
t04_audit        With app.user_id set, an UPDATE on hr.system_parameters writes one
                 audit.log row with that user_id, action 'update' and param_value in
                 changed_columns; direct INSERT, UPDATE and DELETE on audit.log by
                 rakub_app each fail with permission denied.
t05_numbers      Two calls of hr.next_number('office_order_no') return consecutive,
                 correctly padded values with prefix 'HRD-'; an unknown key raises an error.
t06_params       hr.param returns the seeded value; a row inserted with a future
                 effective_from is returned only for that future date; an unknown key
                 raises an error naming the key.
t07_fiscal       fiscal_year_of('2026-06-30')=2025, fiscal_year_of('2026-07-01')=2026,
                 fiscal_year_label(2026)='2026-27', pf_half_of('2026-03-15')='jan_jun',
                 pf_half_of('2026-09-01')='jul_dec'.
t08_no_delete    DELETE FROM hr.system_parameters WHERE ... by rakub_app fails with
                 permission denied; rakub_app cannot call hr.attach_standard_triggers.
Each test prints a line 'OK tNN_name' when it passes and raises an error naming the
test when it fails.

Assumptions
- PostgreSQL 16+ and psql are installed locally on Windows and on the PATH.
- The user has created pgpass.conf and runs the bootstrap script personally.
- Retirement age, PRL months and PF interest are placeholders until RAKUB confirms;
  they are parameters, so changing them needs no code change.
