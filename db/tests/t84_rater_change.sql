-- t84_rater_change: replacing the rater in self_submitted writes a change row; a direct
-- UPDATE of rater_employee_id fails (23514); after rated, replacing the rater fails
-- (23514).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't84_rater_change';

DO $$
DECLARE
  v_sa     uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone   uuid;
  v_branch uuid;
  v_tpl    uuid;
  v_emp    uuid[] := '{}';   -- 1 = employee, 2 = first rater, 3 = new rater, 4 = third person
  v_usr    uuid[] := '{}';
  v_id     uuid;
  v_acr    uuid;
  v_rater  uuid;
  v_count  int;
  i        int;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't84_rater_change failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T84-HO', 'T84 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T84-DV', 'T84 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T84-ZN', 'T84 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T84-BR', 'T84 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;
  SELECT id INTO v_tpl FROM hr.acr_form_templates WHERE template_code = 'officer_field_other_v1';

  FOR i IN 1..4 LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T84-' || i, '8400', make_date(1970 + i * 4, 1, 1), 'ssc', 'male', make_date(1996 + i * 4, 1, 1), v_branch)
    RETURNING id INTO v_id;
    v_emp := v_emp || v_id;
    INSERT INTO hr.app_users (username, display_name, password_hash, employee_id)
    VALUES ('t84_user_' || i, 'T84 User ' || i, '$argon2id$t84', v_id) RETURNING id INTO v_id;
    v_usr := v_usr || v_id;
  END LOOP;

  INSERT INTO hr.acrs (employee_id, acr_year, period_from, period_to, template_id, office_id,
                       rater_employee_id, due_date)
  VALUES (v_emp[1], 2025, '2025-01-01', '2025-12-31', v_tpl, v_branch, v_emp[2], '2026-01-31')
  RETURNING id INTO v_acr;
  PERFORM set_config('app.user_id', v_usr[1]::text, true);
  UPDATE hr.acrs SET status = 'self_submitted' WHERE id = v_acr;

  -- Replace the rater while self_submitted.
  PERFORM set_config('app.user_id', v_sa::text, true);
  PERFORM hr.replace_acr_rater(v_acr, 'rater', v_emp[3], 'T84 first rater transferred');
  SELECT count(*) INTO v_count FROM hr.acr_rater_changes
   WHERE acr_id = v_acr AND role = 'rater' AND old_employee_id = v_emp[2]
     AND new_employee_id = v_emp[3] AND reason = 'T84 first rater transferred';
  SELECT rater_employee_id INTO v_rater FROM hr.acrs WHERE id = v_acr;
  IF v_count <> 1 OR v_rater IS DISTINCT FROM v_emp[3] THEN
    RAISE EXCEPTION 't84_rater_change failed: replacement wrote % change row(s) and the rater is not the new one', v_count;
  END IF;

  -- A direct UPDATE of rater_employee_id.
  v_state := NULL;
  BEGIN
    UPDATE hr.acrs SET rater_employee_id = v_emp[4] WHERE id = v_acr;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't84_rater_change failed: rater_employee_id was changed directly';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't84_rater_change failed: direct rater change expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;

  -- The new rater rates; replacing the rater afterwards fails.
  PERFORM set_config('app.user_id', v_usr[3]::text, true);
  INSERT INTO hr.acr_item_scores (acr_id, item_id, entered_by, marks_x100)
  SELECT v_acr, it.id, 'rater', 300 FROM hr.acr_form_items it WHERE it.template_id = v_tpl;
  UPDATE hr.acrs SET status = 'rated' WHERE id = v_acr;

  PERFORM set_config('app.user_id', v_sa::text, true);
  v_state := NULL;
  BEGIN
    PERFORM hr.replace_acr_rater(v_acr, 'rater', v_emp[4], 'T84 too late');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't84_rater_change failed: the rater was replaced after rating';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't84_rater_change failed: replacing after rating expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't84_rater_change failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't84_rater_change failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t84_rater_change
