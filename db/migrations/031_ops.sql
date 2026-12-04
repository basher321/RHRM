-- 031_ops.sql  (specs/42_ops_jobs_backup_sso_deploy.md, Contract A)
-- Run as rakub_owner (via db/tools/migrate.ps1).
--
-- Operations: the scheduled job log (hr.job_runs), the backup log (hr.backup_runs), the
-- archive schema and archive.run_archive() for the four log tables named in CLAUDE.md
-- (audit.log, hr.attendance_punches, hr.login_attempts, hr.report_runs - rows are copied to
-- the archive schema and removed from the live table in the same transaction; business
-- tables are never archived), stale session ending, expired report file cleanup, and the
-- single sign-on columns of hr.app_users. The service account, its role and the job
-- parameters are seeded in db/seed/031_ops.sql.

BEGIN;

-- =====================================================================================
-- Job runs
-- =====================================================================================

CREATE TABLE hr.job_runs (
  id           BIGINT      GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  job_code     TEXT        NOT NULL CHECK (job_code ~ '^[a-z][a-z0-9_]*$'),
  started_at   timestamptz NOT NULL DEFAULT now(),
  finished_at  timestamptz NULL,
  status       TEXT        NOT NULL CHECK (status IN ('running', 'ok', 'failed', 'skipped')),
  triggered_by TEXT        NOT NULL CHECK (triggered_by IN ('schedule', 'manual')),
  user_id      uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  result       jsonb       NULL,
  error_text   TEXT        NULL,
  created_at   timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX job_runs_job_started_idx ON hr.job_runs (job_code, started_at DESC);
CREATE INDEX job_runs_user_id_idx     ON hr.job_runs (user_id);

ALTER TABLE hr.job_runs ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.job_runs FORCE ROW LEVEL SECURITY;
CREATE POLICY owner_all ON hr.job_runs FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY job_runs_select ON hr.job_runs FOR SELECT TO rakub_app, rakub_report
  USING (hr.has_permission('audit_trail', 'view'));
REVOKE INSERT, UPDATE ON hr.job_runs FROM rakub_app;

-- A job starts: 'running' (or 'skipped' straight away when p_status says so). The caller
-- (the scheduler account, or an administrator running a job by hand) needs audit_trail edit.
CREATE FUNCTION hr.job_start(p_job_code text, p_triggered_by text, p_status text DEFAULT 'running')
RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_id bigint;
BEGIN
  IF NOT hr.has_permission('audit_trail', 'edit') THEN
    RAISE EXCEPTION 'Running a job needs edit on audit_trail' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_status NOT IN ('running', 'skipped') THEN
    RAISE EXCEPTION 'A job run starts as running or skipped' USING ERRCODE = 'check_violation';
  END IF;
  INSERT INTO hr.job_runs (job_code, status, triggered_by, user_id, finished_at)
  VALUES (p_job_code, p_status, p_triggered_by, hr.current_user_id(),
          CASE WHEN p_status = 'skipped' THEN now() END)
  RETURNING id INTO v_id;
  RETURN v_id;
END
$$;

CREATE FUNCTION hr.job_finish(p_id bigint, p_status text, p_result jsonb, p_error text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
BEGIN
  IF NOT hr.has_permission('audit_trail', 'edit') THEN
    RAISE EXCEPTION 'Recording a job needs edit on audit_trail' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_status NOT IN ('ok', 'failed', 'skipped') THEN
    RAISE EXCEPTION 'A job run finishes as ok, failed or skipped' USING ERRCODE = 'check_violation';
  END IF;
  UPDATE hr.job_runs
     SET status = p_status, result = p_result, error_text = left(p_error, 500), finished_at = clock_timestamp()
   WHERE id = p_id AND status = 'running';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Job run % is not running', p_id USING ERRCODE = 'check_violation';
  END IF;
END
$$;

-- =====================================================================================
-- Backup runs (written by the backup tool, which connects as rakub_owner)
-- =====================================================================================

CREATE TABLE hr.backup_runs (
  id              BIGINT      GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  started_at      timestamptz NOT NULL DEFAULT now(),
  finished_at     timestamptz NULL,
  kind            TEXT        NOT NULL CHECK (kind IN ('daily', 'weekly', 'monthly', 'manual')),
  status          TEXT        NOT NULL DEFAULT 'running' CHECK (status IN ('running', 'ok', 'failed')),
  dump_file       TEXT        NULL,
  dump_bytes      BIGINT      NULL CHECK (dump_bytes >= 0),
  files_copied    INTEGER     NULL CHECK (files_copied >= 0),
  manifest_sha256 TEXT        NULL,
  verified_at     timestamptz NULL,
  verify_status   TEXT        NULL CHECK (verify_status IN ('ok', 'failed')),
  error_text      TEXT        NULL,
  created_at      timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX backup_runs_started_idx ON hr.backup_runs (started_at DESC);

ALTER TABLE hr.backup_runs ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.backup_runs FORCE ROW LEVEL SECURITY;
CREATE POLICY owner_all ON hr.backup_runs FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY backup_runs_select ON hr.backup_runs FOR SELECT TO rakub_app, rakub_report
  USING (hr.has_permission('audit_trail', 'view'));
REVOKE INSERT, UPDATE ON hr.backup_runs FROM rakub_app;

CREATE FUNCTION hr.backup_start(p_kind text) RETURNS bigint
LANGUAGE sql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  INSERT INTO hr.backup_runs (kind) VALUES (p_kind) RETURNING id
$$;

CREATE FUNCTION hr.backup_finish(p_id bigint, p_status text, p_dump_file text, p_dump_bytes bigint,
                                 p_files_copied integer, p_manifest_sha256 text, p_error text) RETURNS void
LANGUAGE sql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  UPDATE hr.backup_runs
     SET status = p_status, dump_file = p_dump_file, dump_bytes = p_dump_bytes, files_copied = p_files_copied,
         manifest_sha256 = p_manifest_sha256, error_text = left(p_error, 500), finished_at = clock_timestamp()
   WHERE id = p_id AND status = 'running'
$$;

CREATE FUNCTION hr.backup_verified(p_id bigint, p_status text, p_error text) RETURNS void
LANGUAGE sql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  UPDATE hr.backup_runs
     SET verify_status = p_status, verified_at = clock_timestamp(),
         error_text = CASE WHEN p_status = 'failed' THEN left(p_error, 500) ELSE error_text END
   WHERE id = p_id
$$;

REVOKE ALL ON FUNCTION hr.backup_start(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION hr.backup_finish(bigint, text, text, bigint, integer, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION hr.backup_verified(bigint, text, text) FROM PUBLIC;

-- =====================================================================================
-- Archive (CLAUDE.md: the only code that removes rows from live tables, and only these four)
-- =====================================================================================

CREATE SCHEMA archive AUTHORIZATION rakub_owner;
REVOKE ALL ON SCHEMA archive FROM PUBLIC;
GRANT USAGE ON SCHEMA archive TO rakub_app, rakub_report;

CREATE TABLE archive.audit_log (LIKE audit.log);
CREATE TABLE archive.attendance_punches (LIKE hr.attendance_punches);
CREATE TABLE archive.login_attempts (LIKE hr.login_attempts);
CREATE TABLE archive.report_runs (LIKE hr.report_runs);

DO $$
DECLARE
  t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['audit_log', 'attendance_punches', 'login_attempts', 'report_runs'] LOOP
    EXECUTE format('ALTER TABLE archive.%I ADD COLUMN archived_at timestamptz NOT NULL DEFAULT now()', t);
    EXECUTE format('ALTER TABLE archive.%I ADD PRIMARY KEY (id)', t);
    EXECUTE format('ALTER TABLE archive.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('ALTER TABLE archive.%I FORCE ROW LEVEL SECURITY', t);
    EXECUTE format('CREATE POLICY owner_all ON archive.%I FOR ALL TO rakub_owner USING (true) WITH CHECK (true)', t);
    EXECUTE format('CREATE POLICY %I ON archive.%I FOR SELECT TO rakub_app, rakub_report'
                   ' USING (hr.has_permission(''audit_trail'', ''view'') AND hr.has_all_offices())', t || '_select', t);
    EXECUTE format('REVOKE ALL ON archive.%I FROM PUBLIC', t);
    EXECUTE format('REVOKE INSERT, UPDATE, DELETE ON archive.%I FROM rakub_app, rakub_report', t);
    EXECUTE format('GRANT SELECT ON archive.%I TO rakub_app, rakub_report', t);
  END LOOP;
END
$$;

CREATE INDEX archive_audit_log_occurred_idx ON archive.audit_log (occurred_at);
CREATE INDEX archive_attendance_punches_punched_idx ON archive.attendance_punches (employee_id, punched_at);
CREATE INDEX archive_login_attempts_attempted_idx ON archive.login_attempts (attempted_at);
CREATE INDEX archive_report_runs_run_at_idx ON archive.report_runs (user_id, run_at);

-- Rows older than archive_after_years before p_as_of move, 50,000 at a time, in the caller's
-- transaction (copy and delete together). Report runs with a file that has not expired stay.
CREATE FUNCTION archive.run_archive(p_as_of date DEFAULT current_date)
RETURNS TABLE (table_name text, rows_moved bigint)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_cut   timestamptz;
  v_n     bigint;
  v_total bigint;
BEGIN
  IF NOT hr.has_permission('audit_trail', 'edit') THEN
    RAISE EXCEPTION 'Archiving needs edit on audit_trail' USING ERRCODE = 'insufficient_privilege';
  END IF;
  v_cut := (p_as_of - make_interval(years => hr.param('archive_after_years', p_as_of)::int))::timestamptz;

  v_total := 0;
  LOOP
    WITH moved AS (
      DELETE FROM audit.log l
       WHERE l.id IN (SELECT x.id FROM audit.log x WHERE x.occurred_at < v_cut ORDER BY x.id LIMIT 50000)
      RETURNING l.*)
    INSERT INTO archive.audit_log SELECT m.*, now() FROM moved m;
    GET DIAGNOSTICS v_n = ROW_COUNT;
    v_total := v_total + v_n;
    EXIT WHEN v_n < 50000;
  END LOOP;
  table_name := 'audit.log'; rows_moved := v_total; RETURN NEXT;

  v_total := 0;
  LOOP
    WITH moved AS (
      DELETE FROM hr.attendance_punches p
       WHERE p.id IN (SELECT x.id FROM hr.attendance_punches x WHERE x.punched_at < v_cut ORDER BY x.id LIMIT 50000)
      RETURNING p.*)
    INSERT INTO archive.attendance_punches SELECT m.*, now() FROM moved m;
    GET DIAGNOSTICS v_n = ROW_COUNT;
    v_total := v_total + v_n;
    EXIT WHEN v_n < 50000;
  END LOOP;
  table_name := 'hr.attendance_punches'; rows_moved := v_total; RETURN NEXT;

  v_total := 0;
  LOOP
    WITH moved AS (
      DELETE FROM hr.login_attempts a
       WHERE a.id IN (SELECT x.id FROM hr.login_attempts x WHERE x.attempted_at < v_cut ORDER BY x.id LIMIT 50000)
      RETURNING a.*)
    INSERT INTO archive.login_attempts SELECT m.*, now() FROM moved m;
    GET DIAGNOSTICS v_n = ROW_COUNT;
    v_total := v_total + v_n;
    EXIT WHEN v_n < 50000;
  END LOOP;
  table_name := 'hr.login_attempts'; rows_moved := v_total; RETURN NEXT;

  v_total := 0;
  LOOP
    WITH moved AS (
      DELETE FROM hr.report_runs r
       WHERE r.id IN (SELECT x.id FROM hr.report_runs x
                       WHERE x.run_at < v_cut
                         AND NOT (x.storage_key IS NOT NULL AND coalesce(x.expires_at, 'infinity') > now())
                       ORDER BY x.id LIMIT 50000)
      RETURNING r.*)
    INSERT INTO archive.report_runs SELECT m.*, now() FROM moved m;
    GET DIAGNOSTICS v_n = ROW_COUNT;
    v_total := v_total + v_n;
    EXIT WHEN v_n < 50000;
  END LOOP;
  table_name := 'hr.report_runs'; rows_moved := v_total; RETURN NEXT;
END
$$;

-- =====================================================================================
-- Sessions and report files (cleanup job)
-- =====================================================================================

CREATE FUNCTION hr.end_stale_sessions() RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_idle interval := make_interval(mins => hr.param('session_timeout_minutes')::int);
  v_abs  interval := make_interval(hours => hr.param('session_absolute_hours')::int);
  v_n    integer;
BEGIN
  UPDATE hr.user_sessions s
     SET ended_at = now(),
         end_reason = CASE WHEN s.started_at < now() - v_abs THEN 'expired' ELSE 'timeout' END
   WHERE s.ended_at IS NULL
     AND (s.started_at < now() - v_abs OR s.last_seen_at < now() - v_idle);
  GET DIAGNOSTICS v_n = ROW_COUNT;
  RETURN v_n;
END
$$;

CREATE FUNCTION hr.expired_report_files() RETURNS TABLE (run_id uuid, storage_key text)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  SELECT r.id, r.storage_key FROM hr.report_runs r
   WHERE r.storage_key IS NOT NULL AND r.expires_at < clock_timestamp()
   ORDER BY r.expires_at
$$;

CREATE FUNCTION hr.mark_report_file_removed(p_run_id uuid) RETURNS void
LANGUAGE sql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  UPDATE hr.report_runs SET storage_key = NULL
   WHERE id = p_run_id AND storage_key IS NOT NULL AND expires_at < clock_timestamp()
$$;

-- A done run may change its file columns again (the cleanup job clears storage_key).
CREATE OR REPLACE FUNCTION hr.check_report_run() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_free text[] := ARRAY['status', 'error_text', 'storage_key', 'mime_type', 'size_bytes', 'finished_at',
                         'expires_at'];
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.status NOT IN ('queued', 'done') OR NEW.storage_key IS NOT NULL OR NEW.finished_at IS NOT NULL
       OR NEW.error_text IS NOT NULL THEN
      RAISE EXCEPTION 'A report run starts as queued (file) or done (screen), without file data'
        USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
  END IF;
  IF (to_jsonb(NEW) - v_free) IS DISTINCT FROM (to_jsonb(OLD) - v_free) THEN
    RAISE EXCEPTION 'Report run log rows never change (only status and file columns)'
      USING ERRCODE = 'check_violation';
  END IF;
  IF NOT (OLD.status || '>' || NEW.status) IN ('queued>running', 'queued>failed', 'running>running',
                                               'running>done', 'running>failed', 'done>done') THEN
    RAISE EXCEPTION 'A report run cannot go from % to %', OLD.status, NEW.status
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

-- =====================================================================================
-- Single sign-on
-- =====================================================================================

ALTER TABLE hr.app_users
  ADD COLUMN auth_source TEXT NOT NULL DEFAULT 'local' CHECK (auth_source IN ('local', 'sso', 'both')),
  ADD COLUMN sso_subject TEXT NULL UNIQUE CHECK (sso_subject = lower(sso_subject)),
  ADD CONSTRAINT app_users_sso_subject_ck CHECK (auth_source = 'local' OR sso_subject IS NOT NULL);

CREATE FUNCTION hr.get_sso_user(p_subject text) RETURNS TABLE (user_id uuid, status text)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  SELECT u.id, u.status FROM hr.app_users u
   WHERE u.sso_subject = lower(btrim(p_subject)) AND u.auth_source IN ('sso', 'both')
$$;

-- LDAP mode (spec 42 E): how a username signs in, and its directory subject.
CREATE FUNCTION hr.get_login_auth_source(p_username text) RETURNS TABLE (auth_source text, sso_subject text)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  SELECT u.auth_source, u.sso_subject FROM hr.app_users u WHERE u.username = lower(btrim(p_username))
$$;

-- =====================================================================================
-- Grants
-- =====================================================================================

REVOKE ALL ON FUNCTION hr.job_start(text, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION hr.job_finish(bigint, text, jsonb, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION archive.run_archive(date) FROM PUBLIC;
REVOKE ALL ON FUNCTION hr.end_stale_sessions() FROM PUBLIC;
REVOKE ALL ON FUNCTION hr.expired_report_files() FROM PUBLIC;
REVOKE ALL ON FUNCTION hr.mark_report_file_removed(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION hr.get_sso_user(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION hr.get_login_auth_source(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION hr.job_start(text, text, text) TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.job_finish(bigint, text, jsonb, text) TO rakub_app;
GRANT EXECUTE ON FUNCTION archive.run_archive(date) TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.end_stale_sessions() TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.expired_report_files() TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.mark_report_file_removed(uuid) TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.get_sso_user(text) TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.get_login_auth_source(text) TO rakub_app;

SELECT hr.assert_rls_conventions();

COMMIT;
