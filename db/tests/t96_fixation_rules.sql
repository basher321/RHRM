-- t96_fixation_rules: a basic that is not the step's basic fails (23514 "is not the
-- basic of grade"); a draft does not change current pay; the maker (who also holds
-- approve) cannot issue (23514 "maker cannot issue their own pay fixation"); a checker
-- issues and current_basic_poisha updates; issuing a newer fixation closes the older one
-- the day before ('[)': effective_to = new effective_from).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't96_fixation_rules';

DO $$
DECLARE
  v_sa     uuid;
  v_maker  uuid;
  v_role   uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone   uuid;
  v_branch uuid;
  v_emp    uuid;
  v_g9     uuid;
  v_f1     uuid;
  v_f2     uuid;
  v_basic  bigint;
  v_to     date;
  v_status text;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't96_fixation_rules failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T96-HO', 'T96 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T96-DV', 'T96 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T96-ZN', 'T96 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T96-BR', 'T96 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- The maker also holds approve, so the maker-checker rule itself is tested.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t96_maker', 'T96 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, r.resource_code = 'pay_fixation', r.resource_code = 'pay_fixation',
         r.resource_code = 'pay_fixation'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'pay_fixation');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t96_maker', 'T96 Maker', '$argon2id$t96') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T96-1', '9601', '1990-01-01', 'ssc', 'male', '2020-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2020-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  SELECT g.id INTO v_g9 FROM hr.pay_grades g JOIN hr.pay_scales s ON s.id = g.pay_scale_id
   WHERE s.is_current AND g.grade_no = 9;

  -- A wrong basic fails.
  PERFORM set_config('app.user_id', v_maker::text, true);
  v_state := NULL;
  BEGIN
    INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
    VALUES (v_emp, v_g9, 1, 2200100, 'initial', '2020-01-01');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't96_fixation_rules failed: a basic that is not the step''s basic was accepted';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%is not the basic of grade%' THEN
    RAISE EXCEPTION 't96_fixation_rules failed: wrong basic expected 23514 "is not the basic of grade", got %: %', v_state, v_msg;
  END IF;

  -- A correct draft does not change current pay.
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_emp, v_g9, 1, 2200000, 'initial', '2020-01-01') RETURNING id INTO v_f1;
  SELECT current_basic_poisha INTO v_basic FROM hr.employees WHERE id = v_emp;
  IF v_basic IS NOT NULL THEN
    RAISE EXCEPTION 't96_fixation_rules failed: a draft set current_basic_poisha to %', v_basic;
  END IF;

  -- The maker cannot issue.
  v_state := NULL;
  BEGIN
    UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_f1;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't96_fixation_rules failed: the maker issued their own fixation';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%maker cannot issue their own pay fixation%' THEN
    RAISE EXCEPTION 't96_fixation_rules failed: maker issuing expected 23514 "maker cannot issue", got %: %', v_state, v_msg;
  END IF;

  -- The checker issues; current pay updates.
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_f1;
  SELECT current_basic_poisha INTO v_basic FROM hr.employees WHERE id = v_emp;
  IF v_basic IS DISTINCT FROM 2200000 THEN
    RAISE EXCEPTION 't96_fixation_rules failed: after issue current_basic_poisha is %, expected 2200000', v_basic;
  END IF;

  -- A newer fixation closes the older one the day before.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_emp, v_g9, 2, 2310000, 'annual_increment', '2021-07-01') RETURNING id INTO v_f2;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_f2;

  SELECT effective_to, status INTO v_to, v_status FROM hr.pay_fixations WHERE id = v_f1;
  IF v_to IS DISTINCT FROM DATE '2021-07-01' OR v_status <> 'issued' THEN
    RAISE EXCEPTION 't96_fixation_rules failed: the older fixation has effective_to % (status %), expected 2021-07-01 (last day 2021-06-30)',
      v_to, v_status;
  END IF;
  SELECT current_basic_poisha INTO v_basic FROM hr.employees WHERE id = v_emp;
  IF v_basic IS DISTINCT FROM 2310000 THEN
    RAISE EXCEPTION 't96_fixation_rules failed: after the newer issue current_basic_poisha is %, expected 2310000', v_basic;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't96_fixation_rules failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't96_fixation_rules failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t96_fixation_rules
