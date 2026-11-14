-- t82_workflow: the full path requested -> self_submitted -> rated -> countersigned ->
-- marks_checked -> accepted -> final by the right actors; the employee trying to rate
-- fails (42501); rated -> marks_checked with a countersigner fails (23514); the rater
-- trying to accept fails (42501).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't82_workflow';

DO $$
DECLARE
  v_sa     uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone   uuid;
  v_branch uuid;
  v_tpl    uuid;
  v_emp    uuid[] := '{}';   -- 1 = employee, 2 = rater, 3 = countersigner
  v_usr    uuid[] := '{}';
  v_id     uuid;
  v_acr    uuid;
  v_row    hr.acrs%ROWTYPE;
  i        int;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't82_workflow failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T82-HO', 'T82 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T82-DV', 'T82 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T82-ZN', 'T82 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T82-BR', 'T82 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;
  SELECT id INTO v_tpl FROM hr.acr_form_templates WHERE template_code = 'officer_field_other_v1';

  -- Employee, rater and countersigner, each with a linked user.
  FOR i IN 1..3 LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T82-' || i, '8200', make_date(1970 + i * 5, 1, 1), 'ssc', 'male', make_date(1998 + i * 5, 1, 1), v_branch)
    RETURNING id INTO v_id;
    v_emp := v_emp || v_id;
    INSERT INTO hr.app_users (username, display_name, password_hash, employee_id)
    VALUES ('t82_user_' || i, 'T82 User ' || i, '$argon2id$t82', v_id) RETURNING id INTO v_id;
    v_usr := v_usr || v_id;
  END LOOP;

  -- HR creates the ACR (with a countersigner).
  INSERT INTO hr.acrs (employee_id, acr_year, period_from, period_to, template_id, office_id,
                       rater_employee_id, countersigner_employee_id, due_date)
  VALUES (v_emp[1], 2025, '2025-01-01', '2025-12-31', v_tpl, v_branch, v_emp[2], v_emp[3], '2026-01-31')
  RETURNING id INTO v_acr;

  -- Employee submits the self part.
  PERFORM set_config('app.user_id', v_usr[1]::text, true);
  UPDATE hr.acrs SET status = 'self_submitted' WHERE id = v_acr;

  -- The employee trying to rate.
  v_state := NULL;
  BEGIN
    UPDATE hr.acrs SET status = 'rated' WHERE id = v_acr;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't82_workflow failed: the employee rated their own ACR';
  ELSIF v_state <> '42501' THEN
    RAISE EXCEPTION 't82_workflow failed: employee rating expected 42501, got %: %', v_state, v_msg;
  END IF;

  -- Rater marks all items and rates.
  PERFORM set_config('app.user_id', v_usr[2]::text, true);
  INSERT INTO hr.acr_item_scores (acr_id, item_id, entered_by, marks_x100)
  SELECT v_acr, it.id, 'rater', 300 FROM hr.acr_form_items it WHERE it.template_id = v_tpl;
  UPDATE hr.acrs SET status = 'rated' WHERE id = v_acr;

  -- HR cannot skip the countersigner.
  PERFORM set_config('app.user_id', v_sa::text, true);
  v_state := NULL;
  BEGIN
    UPDATE hr.acrs SET status = 'marks_checked' WHERE id = v_acr;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't82_workflow failed: rated -> marks_checked passed although there is a countersigner';
  ELSIF v_state <> '23514' OR position('countersign' IN v_msg) = 0 THEN
    RAISE EXCEPTION 't82_workflow failed: skipping the countersigner expected 23514 about countersigning, got %: %', v_state, v_msg;
  END IF;

  -- Countersigner marks all items and countersigns.
  PERFORM set_config('app.user_id', v_usr[3]::text, true);
  INSERT INTO hr.acr_item_scores (acr_id, item_id, entered_by, marks_x100)
  SELECT v_acr, it.id, 'countersigner', 320 FROM hr.acr_form_items it WHERE it.template_id = v_tpl;
  UPDATE hr.acrs SET status = 'countersigned' WHERE id = v_acr;

  -- HR checks the marks.
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.acrs SET status = 'marks_checked' WHERE id = v_acr;

  -- The rater trying to accept.
  PERFORM set_config('app.user_id', v_usr[2]::text, true);
  v_state := NULL;
  BEGIN
    UPDATE hr.acrs SET status = 'accepted' WHERE id = v_acr;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't82_workflow failed: the rater accepted the ACR';
  ELSIF v_state <> '42501' THEN
    RAISE EXCEPTION 't82_workflow failed: rater accepting expected 42501, got %: %', v_state, v_msg;
  END IF;

  -- Employee accepts; HR (approve) finalises.
  PERFORM set_config('app.user_id', v_usr[1]::text, true);
  UPDATE hr.acrs SET status = 'accepted' WHERE id = v_acr;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.acrs SET status = 'final' WHERE id = v_acr;

  SELECT * INTO v_row FROM hr.acrs WHERE id = v_acr;
  IF v_row.status <> 'final' OR v_row.self_submitted_at IS NULL OR v_row.rated_at IS NULL
     OR v_row.countersigned_at IS NULL OR v_row.marks_checked_at IS NULL
     OR v_row.employee_response_at IS NULL OR v_row.finalised_at IS NULL THEN
    RAISE EXCEPTION 't82_workflow failed: the ACR ended as % without all step times set', v_row.status;
  END IF;
  IF v_row.total_score_x100 IS DISTINCT FROM 8000 THEN
    RAISE EXCEPTION 't82_workflow failed: total is %, expected 8000 (countersigner 320 x 25)', v_row.total_score_x100;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't82_workflow failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't82_workflow failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t82_workflow
