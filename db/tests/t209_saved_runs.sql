-- t209_saved_runs: users A and B have employee_records and adhoc_reports view; user C
-- has adhoc_reports view only.
--   * A saves 'T209 private' (is_shared false) and 'T209 shared' (is_shared true) on the
--     'employees' dataset. B sees only 'T209 shared'; C (no view on employee_records, the
--     dataset's resource) sees neither.
--   * hr.log_report_run('r25a', NULL, '{}', 'pdf', 12) by A returns operator_id 't209_a'
--     and run_at_local like '15-Nov-2026 14:05' (DD-Mon-YYYY HH24:MI); the row is in
--     hr.report_runs for A with report_code 'r25a'; updating it fails with 42501.
-- Needs the seed db/seed/023_reports.sql (dataset 'employees', catalogue row 'r25a').
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't209_saved_runs';

DO $$
DECLARE
  v_sa      uuid;
  v_ua      uuid;
  v_ub      uuid;
  v_uc      uuid;
  v_role_ab uuid;
  v_role_c  uuid;
  v_ds      uuid;
  v_names   text;
  v_log     record;
  v_run     record;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't209_saved_runs failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT id INTO v_ds FROM hr.adhoc_datasets WHERE dataset_code = 'employees';
  IF v_ds IS NULL OR NOT EXISTS (SELECT 1 FROM hr.report_catalogue WHERE report_code = 'r25a') THEN
    RAISE EXCEPTION 't209_saved_runs failed: report seed missing (run migrate.ps1 -Seed)';
  END IF;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t209_ab', 'T209 Reporter') RETURNING id INTO v_role_ab;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view)
  SELECT v_role_ab, res.id, true FROM hr.resources res WHERE res.resource_code IN ('employee_records', 'adhoc_reports');
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t209_c', 'T209 Ad-hoc only') RETURNING id INTO v_role_c;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view)
  SELECT v_role_c, res.id, true FROM hr.resources res WHERE res.resource_code = 'adhoc_reports';
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t209_a', 'T209 User A', '$argon2id$t209a') RETURNING id INTO v_ua;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t209_b', 'T209 User B', '$argon2id$t209b') RETURNING id INTO v_ub;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t209_c', 'T209 User C', '$argon2id$t209c') RETURNING id INTO v_uc;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_ua, v_role_ab, 'all_offices');
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_ub, v_role_ab, 'all_offices');
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_uc, v_role_c, 'all_offices');

  -- A saves a private and a shared report.
  PERFORM set_config('app.user_id', v_ua::text, true);
  INSERT INTO hr.saved_reports (dataset_id, name, definition, is_shared)
  VALUES (v_ds, 'T209 private', '{"columns":["employee_no","name_en"]}', false),
         (v_ds, 'T209 shared',  '{"columns":["employee_no","office_name_en"]}', true);

  -- B sees the shared one only.
  PERFORM set_config('app.user_id', v_ub::text, true);
  SELECT string_agg(name, ',' ORDER BY name) INTO v_names FROM hr.saved_reports WHERE name LIKE 'T209 %';
  IF v_names IS DISTINCT FROM 'T209 shared' THEN
    RAISE EXCEPTION 't209_saved_runs failed: user B sees [%], expected only T209 shared', v_names;
  END IF;

  -- C, without view on the dataset's resource, sees neither.
  PERFORM set_config('app.user_id', v_uc::text, true);
  SELECT string_agg(name, ',' ORDER BY name) INTO v_names FROM hr.saved_reports WHERE name LIKE 'T209 %';
  IF v_names IS NOT NULL THEN
    RAISE EXCEPTION 't209_saved_runs failed: user C sees [%], expected none', v_names;
  END IF;

  -- The run log.
  PERFORM set_config('app.user_id', v_ua::text, true);
  SELECT * INTO v_log FROM hr.log_report_run('r25a', NULL, '{}'::jsonb, 'pdf', 12);
  IF v_log.operator_id IS DISTINCT FROM 't209_a'
     OR v_log.run_at_local !~ '^[0-9]{2}-[A-Z][a-z]{2}-[0-9]{4} [0-9]{2}:[0-9]{2}$' THEN
    RAISE EXCEPTION 't209_saved_runs failed: log_report_run returned operator % and time [%], expected t209_a and DD-Mon-YYYY HH24:MI',
      v_log.operator_id, v_log.run_at_local;
  END IF;
  SELECT * INTO v_run FROM hr.report_runs WHERE id = v_log.run_id;
  IF v_run.id IS NULL OR v_run.user_id IS DISTINCT FROM v_ua OR v_run.report_code IS DISTINCT FROM 'r25a'
     OR v_run.output_format <> 'pdf' OR v_run.row_count IS DISTINCT FROM 12 THEN
    RAISE EXCEPTION 't209_saved_runs failed: the logged run is missing or wrong (user %, report %, format %, rows %)',
      v_run.user_id, v_run.report_code, v_run.output_format, v_run.row_count;
  END IF;
  IF to_char(v_run.run_at AT TIME ZONE 'Asia/Dhaka', 'DD-Mon-YYYY HH24:MI') <> v_log.run_at_local THEN
    RAISE EXCEPTION 't209_saved_runs failed: run_at_local % is not the run time in Asia/Dhaka', v_log.run_at_local;
  END IF;

  v_state := NULL;
  BEGIN
    UPDATE hr.report_runs SET row_count = 13 WHERE id = v_log.run_id;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't209_saved_runs failed: a report run row was updated';
  ELSIF v_state <> '42501' THEN
    RAISE EXCEPTION 't209_saved_runs failed: updating a run row expected 42501, got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't209_saved_runs failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't209_saved_runs failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t209_saved_runs
