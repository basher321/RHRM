-- t80_templates: 9 active templates; each seeded template totals 10000 (100 marks); a
-- second active template for a category fails (23505); changing an item of a template
-- used by an ACR fails (23514).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't80_templates';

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
  v_count  int;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't80_templates failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  -- 9 active templates.
  SELECT count(*) INTO v_count FROM hr.acr_form_templates WHERE is_active;
  IF v_count <> 9 THEN
    RAISE EXCEPTION 't80_templates failed: % active templates, expected 9', v_count;
  END IF;

  -- Every seeded (provisional v1) template totals 10000.
  SELECT count(*) INTO v_count FROM hr.v_acr_template_totals
   WHERE template_code LIKE '%\_v1' AND total_max_x100 = 10000 AND item_count = 25;
  IF v_count <> 9 THEN
    RAISE EXCEPTION 't80_templates failed: % seeded templates have 25 items totalling 10000, expected 9', v_count;
  END IF;

  -- A second active template for a category.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.acr_form_templates (template_code, category, version, name_en)
    VALUES ('t80_officer_ho_v99', 'officer_ho', 99, 'T80 second active template');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't80_templates failed: a second active template for officer_ho was accepted';
  ELSIF v_state <> '23505' THEN
    RAISE EXCEPTION 't80_templates failed: second active template expected unique_violation (23505), got %: %', v_state, v_msg;
  END IF;

  -- Use officer_ho_v1 in an ACR, then try to change one of its items.
  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T80-HO', 'T80 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T80-DV', 'T80 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T80-ZN', 'T80 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T80-BR', 'T80 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T80-E', '8001', '1985-01-01', 'ssc', 'male', '2010-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T80-R', '8002', '1975-01-01', 'ssc', 'male', '2000-01-01', v_branch) RETURNING id INTO v_rater;

  SELECT id INTO v_tpl FROM hr.acr_form_templates WHERE template_code = 'officer_ho_v1';
  INSERT INTO hr.acrs (employee_id, acr_year, period_from, period_to, template_id, office_id,
                       rater_employee_id, due_date)
  VALUES (v_emp, 2025, '2025-01-01', '2025-12-31', v_tpl, v_branch, v_rater, '2026-01-31');

  v_state := NULL;
  BEGIN
    UPDATE hr.acr_form_items SET max_marks_x100 = 500
     WHERE template_id = v_tpl AND item_code = 'discipline';
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't80_templates failed: an item of a used template was changed';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't80_templates failed: changing a used template expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't80_templates failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't80_templates failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t80_templates
