-- t85_confidential: before marks_checked the employee sees no score rows and NULL score
-- columns in v_acr_status; after marks_checked they see them; a rater sees only the
-- ACRs they rate.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't85_confidential';

DO $$
DECLARE
  v_sa     uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone   uuid;
  v_branch uuid;
  v_tpl    uuid;
  v_emp    uuid[] := '{}';   -- 1 = employee, 2 = rater, 3 = countersigner, 4 = other employee, 5 = other rater
  v_usr    uuid[] := '{}';
  v_id     uuid;
  v_acr    uuid;
  v_acr2   uuid;
  v_count  int;
  v_total  int;
  v_band   text;
  i        int;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't85_confidential failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T85-HO', 'T85 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T85-DV', 'T85 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T85-ZN', 'T85 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T85-BR', 'T85 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;
  SELECT id INTO v_tpl FROM hr.acr_form_templates WHERE template_code = 'officer_field_other_v1';

  FOR i IN 1..5 LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T85-' || i, '8500', make_date(1965 + i * 4, 1, 1), 'ssc', 'male', make_date(1991 + i * 4, 1, 1), v_branch)
    RETURNING id INTO v_id;
    v_emp := v_emp || v_id;
    INSERT INTO hr.app_users (username, display_name, password_hash, employee_id)
    VALUES ('t85_user_' || i, 'T85 User ' || i, '$argon2id$t85', v_id) RETURNING id INTO v_id;
    v_usr := v_usr || v_id;
  END LOOP;

  -- ACR 1: employee 1, rated by 2, countersigned by 3, taken to countersigned.
  INSERT INTO hr.acrs (employee_id, acr_year, period_from, period_to, template_id, office_id,
                       rater_employee_id, countersigner_employee_id, due_date)
  VALUES (v_emp[1], 2025, '2025-01-01', '2025-12-31', v_tpl, v_branch, v_emp[2], v_emp[3], '2026-01-31')
  RETURNING id INTO v_acr;
  -- ACR 2: employee 4, rated by 5 (not by 2).
  INSERT INTO hr.acrs (employee_id, acr_year, period_from, period_to, template_id, office_id,
                       rater_employee_id, due_date)
  VALUES (v_emp[4], 2025, '2025-01-01', '2025-12-31', v_tpl, v_branch, v_emp[5], '2026-01-31')
  RETURNING id INTO v_acr2;

  PERFORM set_config('app.user_id', v_usr[1]::text, true);
  UPDATE hr.acrs SET status = 'self_submitted' WHERE id = v_acr;
  PERFORM set_config('app.user_id', v_usr[2]::text, true);
  INSERT INTO hr.acr_item_scores (acr_id, item_id, entered_by, marks_x100)
  SELECT v_acr, it.id, 'rater', 360 FROM hr.acr_form_items it WHERE it.template_id = v_tpl;
  UPDATE hr.acrs SET status = 'rated' WHERE id = v_acr;
  PERFORM set_config('app.user_id', v_usr[3]::text, true);
  INSERT INTO hr.acr_item_scores (acr_id, item_id, entered_by, marks_x100)
  SELECT v_acr, it.id, 'countersigner', 360 FROM hr.acr_form_items it WHERE it.template_id = v_tpl;
  UPDATE hr.acrs SET status = 'countersigned' WHERE id = v_acr;

  -- Before marks_checked: the employee sees no score rows and NULL scores.
  PERFORM set_config('app.user_id', v_usr[1]::text, true);
  SELECT count(*) INTO v_count FROM hr.acr_item_scores WHERE acr_id = v_acr;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't85_confidential failed: before marks_checked the employee sees % score row(s)', v_count;
  END IF;
  SELECT total_score_x100, band_code INTO v_total, v_band FROM hr.v_acr_status WHERE acr_id = v_acr;
  IF v_total IS NOT NULL OR v_band IS NOT NULL THEN
    RAISE EXCEPTION 't85_confidential failed: before marks_checked v_acr_status shows a score to the employee';
  END IF;

  -- A rater sees only the ACRs they rate.
  PERFORM set_config('app.user_id', v_usr[2]::text, true);
  SELECT count(*) INTO v_count FROM hr.acrs WHERE id IN (v_acr, v_acr2);
  IF v_count <> 1 OR NOT EXISTS (SELECT 1 FROM hr.acrs WHERE id = v_acr) THEN
    RAISE EXCEPTION 't85_confidential failed: the rater sees % of the 2 test ACRs, expected only the one they rate', v_count;
  END IF;

  -- HR checks the marks; now the employee sees them.
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.acrs SET status = 'marks_checked' WHERE id = v_acr;

  PERFORM set_config('app.user_id', v_usr[1]::text, true);
  SELECT count(*) INTO v_count FROM hr.acr_item_scores WHERE acr_id = v_acr;
  IF v_count = 0 THEN
    RAISE EXCEPTION 't85_confidential failed: after marks_checked the employee still sees no score rows';
  END IF;
  SELECT total_score_x100, band_code INTO v_total, v_band FROM hr.v_acr_status WHERE acr_id = v_acr;
  IF v_total IS DISTINCT FROM 9000 OR v_band IS NULL THEN
    RAISE EXCEPTION 't85_confidential failed: after marks_checked the employee sees total % band %, expected 9000 and a band', v_total, v_band;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't85_confidential failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't85_confidential failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t85_confidential
