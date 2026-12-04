-- t229_archive: with archive_after_years 1 (set inside the test), svc_scheduler's
-- archive.run_archive() moves a punch from two years ago (imported with
-- hr.import_punches) to archive.attendance_punches and leaves yesterday's punch live; old
-- audit rows move too (the returned count equals the old rows counted before, and none
-- stay live); the archived punch is readable by the superadmin (audit viewer, all
-- offices); a business table (hr.offices) keeps its row count.
-- Needs the seed db/seed/031_ops.sql.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't229_archive';

DO $$
DECLARE
  v_sa      uuid;
  v_svc     uuid;
  v_old_log bigint;
  v_offices bigint;
  v_cut     timestamptz := (current_date - interval '1 year')::timestamptz;
  v_r       record;
  v_n       bigint;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT id INTO v_svc FROM hr.app_users WHERE username = 'svc_scheduler';
  IF v_sa IS NULL OR v_svc IS NULL THEN
    RAISE EXCEPTION 't229_archive failed: seed missing (run migrate.ps1 -Seed)';
  END IF;
  PERFORM hr.import_punches('t229', NULL, jsonb_build_array(
    jsonb_build_object('device_kind', 'biometric', 'enrol_id', 'T229-OLD',
                       'punched_at', to_char(now() - interval '2 years', 'YYYY-MM-DD"T"HH24:MI:SSOF')),
    jsonb_build_object('device_kind', 'biometric', 'enrol_id', 'T229-NEW',
                       'punched_at', to_char(now() - interval '1 day', 'YYYY-MM-DD"T"HH24:MI:SSOF'))));
  IF (SELECT count(*) FROM hr.attendance_punches WHERE enrol_id IN ('T229-OLD', 'T229-NEW')) <> 2 THEN
    RAISE EXCEPTION 't229_archive failed: the test punches were not imported';
  END IF;
  SELECT count(*) INTO v_offices FROM hr.offices;
  UPDATE hr.system_parameters SET param_value = '1' WHERE param_key = 'archive_after_years';
  SELECT count(*) INTO v_old_log FROM audit.log WHERE occurred_at < v_cut;

  PERFORM set_config('app.user_id', v_svc::text, true);
  FOR v_r IN SELECT * FROM archive.run_archive(current_date) LOOP
    IF v_r.table_name = 'hr.attendance_punches' AND v_r.rows_moved < 1 THEN
      RAISE EXCEPTION 't229_archive failed: no punch moved';
    END IF;
    IF v_r.table_name = 'audit.log' AND v_r.rows_moved <> v_old_log THEN
      RAISE EXCEPTION 't229_archive failed: audit rows moved %, expected %', v_r.rows_moved, v_old_log;
    END IF;
  END LOOP;

  PERFORM set_config('app.user_id', v_sa::text, true);
  IF EXISTS (SELECT 1 FROM hr.attendance_punches WHERE enrol_id = 'T229-OLD') THEN
    RAISE EXCEPTION 't229_archive failed: the old punch is still live';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM archive.attendance_punches WHERE enrol_id = 'T229-OLD') THEN
    RAISE EXCEPTION 't229_archive failed: the old punch is not readable in the archive';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.attendance_punches WHERE enrol_id = 'T229-NEW') THEN
    RAISE EXCEPTION 't229_archive failed: yesterday''s punch was archived';
  END IF;
  SELECT count(*) INTO v_n FROM audit.log WHERE occurred_at < v_cut;
  IF v_n <> 0 THEN
    RAISE EXCEPTION 't229_archive failed: % old audit rows are still live', v_n;
  END IF;
  SELECT count(*) INTO v_n FROM hr.offices;
  IF v_n <> v_offices THEN
    RAISE EXCEPTION 't229_archive failed: hr.offices changed from % to %', v_offices, v_n;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't229_archive failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't229_archive failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t229_archive
