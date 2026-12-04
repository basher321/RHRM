-- t227_report_runs: a user with employee_records view queues a PDF run of 'r25a' with
-- hr.queue_report_run (status 'queued'); as that user it moves to 'running' and then 'done'
-- with storage_key, mime_type, size_bytes, finished_at and expires_at set.
--   * Changing any other column (parameters) fails with 23514.
--   * done -> running fails with 23514 'cannot go from done to running'.
--   * Inserting a run with both report_code and template_code fails with 23514 (the
--     num_nonnulls check); a letter run with only template_code 'payslip' and a record id
--     inserts.
--   * Another user cannot see or update the first user's run (0 rows).
-- Needs the seeds db/seed/023_reports.sql and db/seed/030_report_settings.sql.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't227_report_runs';

DO $$
DECLARE
  v_sa    uuid;
  v_role  uuid;
  v_ua    uuid;
  v_ub    uuid;
  v_run   record;
  v_row   hr.report_runs%ROWTYPE;
  v_n     integer;
  v_state text;
  v_msg   text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't227_report_runs failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  IF NOT EXISTS (SELECT 1 FROM hr.report_catalogue WHERE report_code = 'r25a')
     OR NOT EXISTS (SELECT 1 FROM hr.letter_templates WHERE template_code = 'payslip') THEN
    RAISE EXCEPTION 't227_report_runs failed: report seeds missing (run migrate.ps1 -Seed)';
  END IF;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t227_rep', 'T227 Reporter') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view)
  SELECT v_role, id, true FROM hr.resources WHERE resource_code IN ('employee_records', 'payroll_runs');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t227_a', 'T227 A', '$argon2id$t227') RETURNING id INTO v_ua;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t227_b', 'T227 B', '$argon2id$t227') RETURNING id INTO v_ub;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_ua, v_role, 'all_offices');
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_ub, v_role, 'all_offices');

  PERFORM set_config('app.user_id', v_ua::text, true);
  SELECT * INTO v_run FROM hr.queue_report_run('r25a', NULL, NULL, NULL, '{"office": null}', 'pdf');
  IF v_run.operator_id <> 't227_a' OR v_run.operator_name <> 'T227 A' OR v_run.run_at_local !~ '^\d{2}-[A-Z][a-z]{2}-\d{4} \d{2}:\d{2}$' THEN
    RAISE EXCEPTION 't227_report_runs failed: stamp data %', v_run;
  END IF;
  SELECT * INTO v_row FROM hr.report_runs WHERE id = v_run.run_id;
  IF v_row.status <> 'queued' OR v_row.user_id <> v_ua THEN
    RAISE EXCEPTION 't227_report_runs failed: new run status % user %', v_row.status, v_row.user_id;
  END IF;

  UPDATE hr.report_runs SET status = 'running' WHERE id = v_run.run_id;
  UPDATE hr.report_runs
     SET status = 'done', storage_key = 'reports/2026/11/x.pdf', mime_type = 'application/pdf', size_bytes = 1234,
         finished_at = now(), expires_at = now() + interval '7 days'
   WHERE id = v_run.run_id;
  SELECT * INTO v_row FROM hr.report_runs WHERE id = v_run.run_id;
  IF v_row.status <> 'done' OR v_row.size_bytes <> 1234 OR v_row.expires_at IS NULL THEN
    RAISE EXCEPTION 't227_report_runs failed: done row %', to_jsonb(v_row);
  END IF;

  -- Another column, and a step back.
  v_state := NULL;
  BEGIN
    UPDATE hr.report_runs SET parameters = '{"x": 1}' WHERE id = v_run.run_id;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS DISTINCT FROM '23514' AND v_state IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 't227_report_runs failed: changing parameters expected 23514 or 42501, got %: %', v_state, v_msg;
  END IF;
  v_state := NULL;
  BEGIN
    UPDATE hr.report_runs SET status = 'running' WHERE id = v_run.run_id;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS DISTINCT FROM '23514' OR v_msg NOT LIKE '%cannot go from done to running%' THEN
    RAISE EXCEPTION 't227_report_runs failed: done -> running expected 23514, got %: %', v_state, v_msg;
  END IF;

  -- One source only.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.report_runs (report_code, template_code, output_format, status)
    VALUES ('r25a', 'payslip', 'pdf', 'queued');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS DISTINCT FROM '23514' THEN
    RAISE EXCEPTION 't227_report_runs failed: two sources expected 23514, got %: %', v_state, v_msg;
  END IF;
  PERFORM hr.queue_report_run(NULL, NULL, 'payslip', gen_random_uuid(), '{}', 'pdf');

  -- User B neither sees nor updates A's run.
  PERFORM set_config('app.user_id', v_ub::text, true);
  SELECT count(*) INTO v_n FROM hr.report_runs WHERE id = v_run.run_id;
  IF v_n <> 0 THEN
    RAISE EXCEPTION 't227_report_runs failed: user B sees user A''s run';
  END IF;
  UPDATE hr.report_runs SET status = 'failed' WHERE id = v_run.run_id;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  IF v_n <> 0 THEN
    RAISE EXCEPTION 't227_report_runs failed: user B updated user A''s run';
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't227_report_runs failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't227_report_runs failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t227_report_runs
