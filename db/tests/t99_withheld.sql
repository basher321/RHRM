-- t99_withheld: with an issued withholding_increment of 2 increments from 2024-08-01,
-- the dry run reports 'withheld' on 2025-07-01 and 2026-07-01 and 'increment' on
-- 2027-07-01.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't99_withheld';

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
  v_id      uuid;
  v_outcome text;
  v_date    date;
  v_expect  text;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't99_withheld failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T99-HO', 'T99 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T99-DV', 'T99 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T99-ZN', 'T99 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T99-BR', 'T99 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t99_maker', 'T99 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, r.resource_code <> 'employee_records', r.resource_code <> 'employee_records', false
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'pay_fixation', 'disciplinary_cases');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t99_maker', 'T99 Maker', '$argon2id$t99') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  SELECT g.id INTO v_g9 FROM hr.pay_grades g JOIN hr.pay_scales s ON s.id = g.pay_scale_id
   WHERE s.is_current AND g.grade_no = 9;

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T99-1', '9901', '1988-05-01', 'ssc', 'male', '2015-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2015-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  -- Grade 9 step 3 from 2020-01-01, open.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_emp, v_g9, 3, 2426000, 'initial', '2020-01-01') RETURNING id INTO v_id;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_id;

  -- Withholding of 2 increments from 2024-08-01.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.punishments (order_no, order_date, employee_id, punishment_kind, effective_from,
                              increments_withheld)
  VALUES ('T99-PU-1', '2024-07-25', v_emp, 'withholding_increment', '2024-08-01', 2) RETURNING id INTO v_id;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.punishments SET status = 'issued' WHERE id = v_id;

  PERFORM set_config('app.user_id', v_maker::text, true);
  FOR v_date, v_expect IN
    SELECT * FROM (VALUES (DATE '2025-07-01', 'withheld'),
                          (DATE '2026-07-01', 'withheld'),
                          (DATE '2027-07-01', 'increment')) AS t (d, e)
  LOOP
    SELECT x.outcome INTO v_outcome FROM hr.run_annual_increments(v_date, true) x WHERE x.employee_id = v_emp;
    IF v_outcome IS DISTINCT FROM v_expect THEN
      RAISE EXCEPTION 't99_withheld failed: on % the outcome is %, expected %', v_date, v_outcome, v_expect;
    END IF;
  END LOOP;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't99_withheld failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't99_withheld failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t99_withheld
