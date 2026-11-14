-- t101_punish_fix: for an issued reduction_lower_grade punishment, a reduction to a
-- lower basic (grade 10 step 1) creates a draft from the punishment's effective_from;
-- a target with a higher basic fails (23514 "must lower the basic"); an issued censure
-- cannot be used (23514 "only reduction_lower_scale or reduction_lower_grade").
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't101_punish_fix';

DO $$
DECLARE
  v_sa      uuid;
  v_maker   uuid;
  v_role    uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_zone    uuid;
  v_branch  uuid;
  v_g9      uuid;
  v_emp     uuid;
  v_cs      uuid;
  v_red     uuid;
  v_cen     uuid;
  v_id      uuid;
  v_row     hr.pay_fixations%ROWTYPE;
  v_grade   smallint;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't101_punish_fix failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T101-HO', 'T101 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T101-DV', 'T101 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T101-ZN', 'T101 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T101-BR', 'T101 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t101_maker', 'T101 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, r.resource_code <> 'employee_records', r.resource_code <> 'employee_records', false
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'pay_fixation', 'disciplinary_cases');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t101_maker', 'T101 Maker', '$argon2id$t101') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  SELECT g.id INTO v_g9 FROM hr.pay_grades g JOIN hr.pay_scales s ON s.id = g.pay_scale_id
   WHERE s.is_current AND g.grade_no = 9;

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T101-1', '1011', '1985-01-01', 'ssc', 'female', '2012-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2012-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  -- Grade 9 step 5 (2676000) from 2020-01-01.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_emp, v_g9, 5, 2676000, 'initial', '2020-01-01') RETURNING id INTO v_id;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_id;

  -- Charge sheet, reduction to a lower grade, and a censure; all issued by the checker.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.charge_sheets (order_no, order_date, employee_id, allegations, source)
  VALUES ('T101-CS-1', '2025-09-01', v_emp, 'T101 allegation', 'complaint') RETURNING id INTO v_cs;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.charge_sheets SET status = 'issued' WHERE id = v_cs;

  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.punishments (order_no, order_date, employee_id, charge_sheet_id, punishment_kind, effective_from)
  VALUES ('T101-PU-1', '2025-12-15', v_emp, v_cs, 'reduction_lower_grade', '2026-01-01') RETURNING id INTO v_red;
  INSERT INTO hr.punishments (order_no, order_date, employee_id, punishment_kind, effective_from)
  VALUES ('T101-PU-2', '2025-10-01', v_emp, 'censure', '2025-10-01') RETURNING id INTO v_cen;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.punishments SET status = 'issued' WHERE id IN (v_red, v_cen);

  -- A higher basic fails.
  PERFORM set_config('app.user_id', v_maker::text, true);
  v_state := NULL;
  BEGIN
    PERFORM hr.propose_punishment_fixation(v_red, 9::smallint, 10::smallint);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't101_punish_fix failed: a punishment fixation to a higher basic was accepted';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%must lower the basic%' THEN
    RAISE EXCEPTION 't101_punish_fix failed: higher basic expected 23514 "must lower the basic", got %: %', v_state, v_msg;
  END IF;

  -- A lower basic creates a draft.
  v_id := hr.propose_punishment_fixation(v_red, 10::smallint, 1::smallint);
  SELECT * INTO v_row FROM hr.pay_fixations WHERE id = v_id;
  SELECT g.grade_no INTO v_grade FROM hr.pay_grades g WHERE g.id = v_row.pay_grade_id;
  IF v_row.status <> 'draft' OR v_grade <> 10 OR v_row.step_no <> 1 OR v_row.basic_poisha <> 1600000
     OR v_row.fixation_kind <> 'punishment_reduction' OR v_row.source_punishment_id IS DISTINCT FROM v_red
     OR v_row.effective_from <> DATE '2026-01-01' THEN
    RAISE EXCEPTION 't101_punish_fix failed: reduction draft is % grade % step % basic % kind % from %',
      v_row.status, v_grade, v_row.step_no, v_row.basic_poisha, v_row.fixation_kind, v_row.effective_from;
  END IF;

  -- A censure cannot be used.
  v_state := NULL;
  BEGIN
    PERFORM hr.propose_punishment_fixation(v_cen, 10::smallint, 1::smallint);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't101_punish_fix failed: a censure was used for a pay reduction';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%only reduction_lower_scale or reduction_lower_grade reduces pay%' THEN
    RAISE EXCEPTION 't101_punish_fix failed: censure expected 23514 "only reduction_lower_scale or reduction_lower_grade", got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't101_punish_fix failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't101_punish_fix failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t101_punish_fix
