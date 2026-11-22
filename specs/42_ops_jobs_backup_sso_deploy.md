# 42 - Scheduled jobs, backup, archiving, SSO hook and deployment (Annex-I operations)

Purpose
Run the nightly and periodic jobs automatically and safely, back up and verify the
database and file store with retention, archive old log rows by parameter, prepare
single sign-on for RAKUB's Windows domain, and document deployment on Windows Server
with IIS, HTTPS and a DR replica.

Scope
Exactly these files:
1. db/migrations/031_ops.sql - Contract A; ends with SELECT hr.assert_rls_conventions().
2. db/seed/031_ops.sql - service account, role, parameters. Safe to run twice.
3. db/tests/t228..t231.
4. backend/app/jobs/__init__.py, __main__.py, registry.py, runner.py, definitions.py.
5. backend/app/backup/__init__.py, __main__.py, dump.py, files.py, retention.py,
   verify.py.
6. backend/app/security/sso.py and changes to routers/auth.py, security/deps.py,
   config.py.
7. backend/app/routers/ops.py (job and backup status for admins).
8. backend/tools/register_tasks.ps1 (creates the Windows scheduled tasks; shows them and
   asks before creating), backend/tools/backup_now.ps1.
9. backend/app/logging_setup.py change: rotating log files (daily, keep 30).
10. docs/DEPLOYMENT_WINDOWS.md, docs/BACKUP_RESTORE.md, docs/DR_REPLICATION.md,
    docs/SSO_SETUP.md.
11. backend/tests/test_b151 ... test_b162.

Contract

A. Database (migration 031)
  hr.job_runs: id BIGINT identity PK, job_code TEXT NOT NULL, started_at timestamptz NOT
  NULL DEFAULT now(), finished_at timestamptz NULL, status TEXT NOT NULL CHECK (status IN
  ('running','ok','failed','skipped')), triggered_by TEXT NOT NULL CHECK (triggered_by IN
  ('schedule','manual')), user_id uuid NULL, result jsonb NULL, error_text TEXT NULL.
  SELECT for users with audit_trail 'view'; rows written only by
  hr.job_start(p_job_code, p_triggered_by) RETURNS BIGINT and hr.job_finish(p_id,
  p_status, p_result, p_error) (SECURITY DEFINER).
  hr.backup_runs: id BIGINT identity PK, started_at, finished_at, kind TEXT CHECK (kind IN
  ('daily','weekly','monthly','manual')), status CHECK ('running','ok','failed'),
  dump_file TEXT, dump_bytes BIGINT, files_copied INTEGER, manifest_sha256 TEXT,
  verified_at timestamptz NULL, verify_status TEXT NULL CHECK (verify_status IN
  ('ok','failed')), error_text TEXT NULL. Written by hr.backup_start / hr.backup_finish /
  hr.backup_verified (SECURITY DEFINER, EXECUTE to rakub_owner only - the backup tool
  connects as rakub_owner).
  Schema archive (owner rakub_owner): archive.audit_log, archive.attendance_punches,
  archive.login_attempts, archive.report_runs - same columns as the live tables plus
  archived_at. RLS: SELECT for rakub_app / rakub_report users with audit_trail 'view'
  and hr.has_all_offices(); owner_all.
  archive.run_archive(p_as_of DATE DEFAULT current_date) RETURNS TABLE (table_name TEXT,
  rows_moved BIGINT) - SECURITY DEFINER; for each of the four tables, rows older than
  hr.param('archive_after_years') years before p_as_of (by occurred_at / punched_at /
  attempted_at / run_at) are inserted into the archive table and deleted from the live
  table in one transaction, in batches of 50,000; report_runs rows that still have an
  unexpired file are skipped. Caller needs audit_trail 'edit' (the scheduler role has it).
  hr.end_stale_sessions() RETURNS INTEGER - ends sessions idle beyond
  session_timeout_minutes or older than session_absolute_hours ('timeout' / 'expired').
  hr.expired_report_files() RETURNS TABLE (run_id uuid, storage_key TEXT) and
  hr.mark_report_file_removed(p_run_id uuid) - for the cleanup job (clears storage_key).
  SSO: ALTER hr.app_users ADD auth_source TEXT NOT NULL DEFAULT 'local' CHECK
  (auth_source IN ('local','sso','both')), ADD sso_subject TEXT NULL UNIQUE (lower-case
  'domain\user'); CHECK (auth_source = 'local' OR sso_subject IS NOT NULL).
  hr.get_sso_user(p_subject TEXT) RETURNS TABLE (user_id uuid, status TEXT) - SECURITY
  DEFINER, EXECUTE to rakub_app.
  Seed (031): user 'svc_scheduler' (is_system, status 'disabled', no password), role
  'scheduler_jobs' (is_system) with the permissions the jobs need (service_events edit,
  attendance edit, leave edit, loans edit, welfare_fund edit, audit_trail view and edit),
  scope all_offices. Parameters (system, effective 2000-01-01): archive_after_years 3,
  job_enabled_refresh_current 'true', job_enabled_prl_retirement 'true',
  job_enabled_attendance 'true', job_enabled_leave_accrual 'true',
  job_enabled_casual_year 'true', job_enabled_welfare_monthly 'true',
  job_enabled_loan_interest 'false', job_enabled_archive 'true',
  job_enabled_cleanup 'true', job_enabled_health 'true'.
  SQL tests:
  t228_job_runs     job_start / job_finish record a run; rakub_app cannot insert directly.
  t229_archive      with archive_after_years set to 1 inside the test, old audit and punch
                    rows move to archive (counts match, live rows gone, archive rows
                    readable by an audit viewer); recent rows stay; a business table is
                    untouched.
  t230_sessions     end_stale_sessions ends idle and expired sessions only.
  t231_sso_user     get_sso_user finds a user by subject; auth_source 'sso' without
                    sso_subject fails.

B. Jobs (backend/app/jobs)
  Command: python -m app.jobs <job_code> [--date YYYY-MM-DD] [--manual]. Each job:
  takes a PostgreSQL advisory lock named after the job (if held -> status 'skipped');
  checks its job_enabled_* parameter (disabled -> 'skipped'); calls hr.job_start; runs in
  its own transaction with app.user_id = svc_scheduler; calls hr.job_finish with a short
  result (counts) or the error; exits 0 on ok / skipped, 1 on failed.
  Jobs and default schedule (Asia/Dhaka):
    refresh_current     daily 00:30  hr.refresh_employee_current(today)
    prl_retirement      daily 00:40  hr.apply_prl_and_retirement(today)
    attendance          daily 01:00  hr.process_attendance(yesterday) for all offices
    health              daily 01:30  hr.database_health(); failed checks -> status failed
                                     (runs as rakub_owner through the backup connection
                                     settings, since the function is owner-only)
    cleanup             daily 02:00  remove expired report files from the file store,
                                     hr.mark_report_file_removed; hr.end_stale_sessions()
    leave_accrual       monthly 1st 02:30  hr.run_leave_accrual(previous month)
    welfare_monthly     monthly 1st 02:45  hr.generate_welfare_monthly(this month)
    loan_interest       monthly 1st 03:00  hr.post_loan_interest(previous month) (off)
    casual_year         1 January 03:15    hr.run_casual_leave_year(this year)
    archive             monthly 1st 04:00  archive.run_archive(today)
  backend/tools/register_tasks.ps1 lists the tasks it will create (name, time, command,
  run-as account) and asks for confirmation before calling Register-ScheduledTask; the
  tasks run whether or not a user is logged on.
  API (ops.py, audit_trail view; run needs audit_trail edit): GET /ops/jobs (definitions,
  enabled flag, last run, next scheduled time), GET /ops/job-runs (list pattern),
  POST /ops/jobs/{job_code}/run {date?} (runs now in a background task with
  triggered_by 'manual' and the admin's user id recorded; same lock).

C. Backup (backend/app/backup)
  Command: python -m app.backup run [--kind daily|weekly|monthly|manual] and
  python -m app.backup verify [--latest|--id N].
  Settings (environment, not database, so they work when the database is unhealthy):
  RAKUB_BACKUP_DIR, RAKUB_BACKUP_DB_DSN (rakub_owner, password from pgpass - never
  stored in .env), RAKUB_PG_BIN (folder of pg_dump / pg_restore), retention
  RAKUB_BACKUP_KEEP_DAILY 14, WEEKLY 8, MONTHLY 12.
  run: hr.backup_start; pg_dump -Fc --no-owner of rakub_hr_dev (database name from the DSN)
  to <dir>/<kind>/rakub_<yyyymmdd_HHMM>.dump; copy new and changed files of
  RAKUB_FILE_STORE_DIR into <dir>/files/ (incremental, never deleting from the source);
  write manifest.json with sha256 of the dump and the file list; hr.backup_finish;
  apply retention (delete only old backup folders inside RAKUB_BACKUP_DIR, never anything
  else; the most recent successful backup is never deleted).
  Kind selection when run by the schedule: Sunday -> weekly, 1st of month -> monthly,
  otherwise daily.
  verify: recompute sha256 against the manifest; pg_restore --list on the dump must
  succeed and list hr.employees and hr.pf_ledger; hr.backup_verified.
  Schedule: daily 23:30 run; Sunday 05:00 verify --latest.
  backend/tools/backup_now.ps1 = manual run with kind manual.
  API: GET /ops/backups (list of hr.backup_runs, audit_trail view).

D. Archiving - archive.run_archive via the archive job (A, B).

E. SSO hook (security/sso.py; off by default)
  Setting RAKUB_SSO_MODE = 'off' | 'iis_windows' | 'ldap'.
  iis_windows: IIS with Windows Authentication forwards the authenticated user in header
  X-Remote-User together with X-SSO-Proxy-Secret, which must equal RAKUB_SSO_PROXY_SECRET
  (constant-time compare); requests without the right secret ignore the header.
  GET /auth/sso -> hr.get_sso_user(lower(subject)); active user with auth_source sso or
  both -> start a normal session (same cookie, CSRF and timeouts as Step 31); otherwise
  401 'sso_not_linked'. Records hr.record_login with reason 'sso'.
  ldap: POST /auth/login for users with auth_source sso or both verifies the password by
  an LDAP bind (ldap3, LDAPS on 636, settings RAKUB_LDAP_URL, RAKUB_LDAP_DOMAIN) instead of
  the local hash; local users are unchanged.
  Admin: PATCH /admin/users/{id} accepts auth_source and sso_subject (users_roles edit;
  through the approval rule when one applies). Superadmin always keeps local sign-in.

F. Documents (docs/)
  DEPLOYMENT_WINDOWS.md - plain step-by-step: server prerequisites; PostgreSQL 16 install
  and tuning for 5,000+ employees (shared_buffers, work_mem, max_connections, autovacuum);
  database bootstrap and migrations; Python venv; Chromium for Playwright; the app as a
  Windows service (WinSW or NSSM) running uvicorn with 4 workers on 127.0.0.1; IIS with URL
  Rewrite and ARR as reverse proxy, HTTPS certificate binding, HTTP to HTTPS redirect,
  X-Forwarded-Proto, request size 15 MB; firewall (only 443 open to users, 5432 only to the
  DR server and admins); environment variables and secret handling; registering scheduled
  tasks; monitoring /api/v1/health/ready; log locations; upgrade procedure (backup ->
  migrate.ps1 -> restart service -> health check) and rollback (restore by DBA).
  BACKUP_RESTORE.md - what is backed up, where, retention, how to verify, and the monthly
  manual test restore into a separate database 'rakub_restore_test' by a DBA (commands
  shown; never over the live database).
  DR_REPLICATION.md - PostgreSQL streaming replication to the DR server (primary and
  standby settings, replication user, base backup, monitoring lag, planned switchover and
  failover steps, file store sync to DR with robocopy on a schedule).
  SSO_SETUP.md - what RAKUB IT must provide and how to enable iis_windows or ldap mode.

G. Backend tests
  test_b151_job_lock       two runs of the same job at once: one runs, the other 'skipped'.
  test_b152_job_disabled   a disabled job records 'skipped' and does nothing.
  test_b153_job_context    a job's changes appear in audit.log under svc_scheduler.
  test_b154_job_failure    a job whose database call fails records 'failed' with a short
                           error and exits 1.
  test_b155_manual_run     POST /ops/jobs/attendance/run by an admin records a manual run;
                           a user without audit_trail edit gets 403.
  test_b156_cleanup        expired report files are removed from a temporary file store and
                           their storage_key cleared; unexpired ones stay.
  test_b157_backup_run     with a temporary backup dir and a fake pg_dump command, a run
                           writes the dump path, copies changed files only, writes a manifest
                           and records ok.
  test_b158_retention      with 20 fake daily folders, retention keeps 14 and never deletes
                           outside the backup dir or the latest successful backup.
  test_b159_verify         a tampered dump fails verification with verify_status 'failed'.
  test_b160_sso_iis        mode iis_windows: correct secret + linked user -> session; wrong
                           secret -> header ignored (401); unlinked subject -> 401
                           sso_not_linked.
  test_b161_sso_ldap       mode ldap with a fake LDAP server: an sso user signs in with the
                           AD password; a local user still uses the local hash.
  test_b162_log_rotation   the log handler writes to the configured folder and rotates.

Functional rules
- Jobs never overlap, always run as svc_scheduler, and always record their result.
- Backups never touch the live database or delete anything outside the backup folder.
- Only the four log tables are ever archived; business rows never leave live tables.
- SSO is off unless configured; local sign-in for superadmin always works.

Non-functional rules
- The nightly jobs together finish in under 30 minutes for 5,000 employees.
- A backup of a 10 GB database completes within the night window.

Acceptance criteria
- db/tools/run_tests.ps1 passes t01 to t231.
- backend/tools/test.ps1 passes b01 to b162; ruff check passes.
- python -m app.jobs health and python -m app.backup run --kind manual followed by
  python -m app.backup verify --latest succeed on the development machine.

Assumptions
- Steps 30-41 are done. RAKUB IT provides the backup location, the DR server, and the
  domain details for SSO. Streaming replication and the monthly test restore are done by
  a DBA following the docs.
