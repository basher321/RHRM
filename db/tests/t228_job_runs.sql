-- t228_job_runs: svc_scheduler (scheduler_jobs: audit_trail edit) starts a job with
-- hr.job_start (status 'running', user_id = svc_scheduler) and finishes it with
-- hr.job_finish ('ok', result {"n": 3}, finished_at set); finishing it again fails with
-- 23514; a direct INSERT into hr.job_runs as rakub_app fails with 42501; a user without
-- audit_trail edit cannot start a job (42501).
-- Needs the seed db/seed/031_ops.sql.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't228_job_runs';

DO $$
DECLARE
  v_sa    uuid;
  v_svc   uuid;
  v_plain uuid;
  v_id    bigint;
  v_row   hr.job_runs%ROWTYPE;
  v_state text;
  v_msg   text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT id INTO v_svc FROM hr.app_users WHERE username = 'svc_scheduler';
  IF v_svc IS NULL THEN
    RAISE EXCEPTION 't228_job_runs failed: svc_scheduler missing (run migrate.ps1 -Seed)';
  END IF;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t228_plain', 'T228 Plain', '$argon2id$t228') RETURNING id INTO v_plain;

  PERFORM set_config('app.user_id', v_svc::text, true);
  v_id := hr.job_start('t228_job', 'schedule');
  SELECT * INTO v_row FROM hr.job_runs WHERE id = v_id;
  IF v_row.status <> 'running' OR v_row.user_id <> v_svc OR v_row.triggered_by <> 'schedule' THEN
    RAISE EXCEPTION 't228_job_runs failed: started row %', to_jsonb(v_row);
  END IF;
  PERFORM hr.job_finish(v_id, 'ok', '{"n": 3}', NULL);
  SELECT * INTO v_row FROM hr.job_runs WHERE id = v_id;
  IF v_row.status <> 'ok' OR v_row.finished_at IS NULL OR v_row.result ->> 'n' <> '3' THEN
    RAISE EXCEPTION 't228_job_runs failed: finished row %', to_jsonb(v_row);
  END IF;

  v_state := NULL;
  BEGIN
    PERFORM hr.job_finish(v_id, 'failed', NULL, 'again');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
  END;
  IF v_state IS DISTINCT FROM '23514' THEN
    RAISE EXCEPTION 't228_job_runs failed: finishing twice expected 23514, got %', v_state;
  END IF;

  v_state := NULL;
  BEGIN
    INSERT INTO hr.job_runs (job_code, status, triggered_by) VALUES ('t228_direct', 'ok', 'manual');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
  END;
  IF v_state IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 't228_job_runs failed: direct insert expected 42501, got %', v_state;
  END IF;

  PERFORM set_config('app.user_id', v_plain::text, true);
  v_state := NULL;
  BEGIN
    PERFORM hr.job_start('t228_job', 'manual');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
  END;
  IF v_state IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 't228_job_runs failed: a plain user starting a job expected 42501, got %', v_state;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't228_job_runs failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't228_job_runs failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t228_job_runs
