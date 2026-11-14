-- t81_acr_request: HR creates an ACR; rater = employee fails (23514); an overlapping
-- period for the same employee fails (23P01); a period crossing two years fails (23514).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't81_acr_request';

DO $$
DECLARE
  v_sa     uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone   uuid;
  v_branch uuid;
  v_tpl    uuid;
  v_emp    uuid;
  v_rater  uuid;
  v_acr    uuid;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't81_acr_request failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T81-HO', 'T81 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T81-DV', 'T81 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T81-ZN', 'T81 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T81-BR', 'T81 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T81-E', '8101', '1985-01-01', 'ssc', 'male', '2010-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T81-R', '8102', '1975-01-01', 'ssc', 'male', '2000-01-01', v_branch) RETURNING id INTO v_rater;
  SELECT id INTO v_tpl FROM hr.acr_form_templates WHERE template_code = 'officer_field_other_v1';

  -- HR creates an ACR.
  INSERT INTO hr.acrs (employee_id, acr_year, period_from, period_to, template_id, office_id,
                       rater_employee_id, due_date)
  VALUES (v_emp, 2025, '2025-01-01', '2025-12-31', v_tpl, v_branch, v_rater, '2026-01-31')
  RETURNING id INTO v_acr;
  IF v_acr IS NULL THEN
    RAISE EXCEPTION 't81_acr_request failed: HR could not create an ACR';
  END IF;

  -- Rater = employee.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.acrs (employee_id, acr_year, period_from, period_to, template_id, office_id,
                         rater_employee_id, due_date)
    VALUES (v_emp, 2024, '2024-01-01', '2024-12-31', v_tpl, v_branch, v_emp, '2025-01-31');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't81_acr_request failed: an ACR with rater = employee was accepted';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't81_acr_request failed: rater = employee expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;

  -- Overlapping period.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.acrs (employee_id, acr_year, period_from, period_to, template_id, office_id,
                         rater_employee_id, due_date)
    VALUES (v_emp, 2025, '2025-06-01', '2025-12-31', v_tpl, v_branch, v_rater, '2026-01-31');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't81_acr_request failed: an overlapping ACR period was accepted';
  ELSIF v_state <> '23P01' THEN
    RAISE EXCEPTION 't81_acr_request failed: overlapping period expected exclusion_violation (23P01), got %: %', v_state, v_msg;
  END IF;

  -- Period crossing two years.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.acrs (employee_id, acr_year, period_from, period_to, template_id, office_id,
                         rater_employee_id, due_date)
    VALUES (v_emp, 2023, '2023-12-01', '2024-01-31', v_tpl, v_branch, v_rater, '2024-02-28');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't81_acr_request failed: a period crossing two years was accepted';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't81_acr_request failed: period crossing years expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't81_acr_request failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't81_acr_request failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t81_acr_request
