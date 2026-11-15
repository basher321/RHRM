-- t196_lfa_once: one officer in service since 2010 on basic 5441000. A first LFA run
-- (hr.create_bonus_run 'lfa', key 'T196-LFA-1', pay_date 2026-08-20, fiscal year 2026)
-- pays BONUS_LFA 5441000 (1 basic) and is finalised by a second user. A second LFA run
-- in the same fiscal year (key 'T196-LFA-2', pay_date 2026-12-20) pays 0 to the same
-- employee and is finalised. v_lfa_list then shows exactly one payment for the
-- employee: 5441000 from the first run.
-- Needs the seeds db/seed/021_payroll.sql and db/seed/022_salary_bonus_tax.sql.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't196_lfa_once';
SET LOCAL app.enc_key    = 't196-dummy-key-not-a-real-secret';

DO $$
DECLARE
  v_sa       uuid;
  v_maker    uuid;
  v_role     uuid;
  v_dist     uuid;
  v_ho       uuid;
  v_div      uuid;
  v_zone     uuid;
  v_branch   uuid;
  v_emp      uuid;
  v_scale    uuid;
  v_grade    uuid;
  v_fix      uuid;
  v_payroll  uuid;
  v_run1     uuid;
  v_run2     uuid;
  v_amount   bigint;
  v_count    integer;
  v_list     record;
  v_state    text;
  v_msg      text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't196_lfa_once failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT id INTO v_payroll FROM hr.payrolls WHERE payroll_code = 'officers';
  IF v_payroll IS NULL OR NOT EXISTS (SELECT 1 FROM hr.bonus_types WHERE bonus_code = 'lfa' AND once_per_fiscal_year) THEN
    RAISE EXCEPTION 't196_lfa_once failed: payroll or bonus seed missing (run migrate.ps1 -Seed)';
  END IF;

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T196-HO', 'T196 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T196-DV', 'T196 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T196-ZN', 'T196 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T196-BR', 'T196 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t196_maker', 'T196 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, res.id, true, p.c, p.e
    FROM hr.resources res
    JOIN (VALUES ('payroll_runs', true, true), ('pay_fixation', true, false), ('employee_records', false, false))
         AS p (code, c, e) ON p.code = res.resource_code;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t196_maker', 'T196 Maker', '$argon2id$t196') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T196-1', '1961', '1980-01-01', 'ssc', 'male', '2010-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2010-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2010-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t196_scale', 'T196 Pay Scale', '2005-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 6, 5441000, 5441000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_emp, v_grade, 1, 5441000, 'initial', '2010-01-01') RETURNING id INTO v_fix;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;
  PERFORM hr.set_bank_account(v_emp, 'Rajshahi Krishi Unnayan Bank', 'T196 Branch', '1960000000001', NULL, '2010-01-01');

  -- First LFA run: 1 basic.
  PERFORM set_config('app.user_id', v_maker::text, true);
  v_run1 := hr.create_bonus_run(v_payroll, 'lfa', 'T196-LFA-1', '2026-08-20', v_div);
  PERFORM hr.calculate_pay_run(v_run1);
  SELECT l.amount_poisha INTO v_amount
    FROM hr.pay_run_lines l
    JOIN hr.pay_run_employees re ON re.id = l.run_employee_id
    JOIN hr.pay_components c ON c.id = l.component_id
   WHERE re.run_id = v_run1 AND re.employee_id = v_emp AND c.component_code = 'BONUS_LFA';
  IF v_amount IS DISTINCT FROM 5441000 THEN
    RAISE EXCEPTION 't196_lfa_once failed: first LFA run BONUS_LFA = %, expected 5441000', v_amount;
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_runs SET status = 'approved' WHERE id = v_run1;
  UPDATE hr.pay_runs SET status = 'finalised' WHERE id = v_run1;

  -- Second LFA run in the same fiscal year: 0.
  PERFORM set_config('app.user_id', v_maker::text, true);
  v_run2 := hr.create_bonus_run(v_payroll, 'lfa', 'T196-LFA-2', '2026-12-20', v_div);
  PERFORM hr.calculate_pay_run(v_run2);
  v_amount := NULL;
  SELECT l.amount_poisha INTO v_amount
    FROM hr.pay_run_lines l
    JOIN hr.pay_run_employees re ON re.id = l.run_employee_id
    JOIN hr.pay_components c ON c.id = l.component_id
   WHERE re.run_id = v_run2 AND re.employee_id = v_emp AND c.component_code = 'BONUS_LFA';
  IF v_amount IS DISTINCT FROM 0 THEN
    RAISE EXCEPTION 't196_lfa_once failed: second LFA run in fiscal year 2026 BONUS_LFA = %, expected 0', v_amount;
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_runs SET status = 'approved' WHERE id = v_run2;
  UPDATE hr.pay_runs SET status = 'finalised' WHERE id = v_run2;

  -- The LFA list shows one payment.
  SELECT count(*) INTO v_count FROM hr.v_lfa_list v WHERE v.employee_id = v_emp;
  SELECT * INTO v_list FROM hr.v_lfa_list v WHERE v.employee_id = v_emp;
  IF v_count <> 1 OR v_list.amount_poisha IS DISTINCT FROM 5441000 OR v_list.run_id IS DISTINCT FROM v_run1 THEN
    RAISE EXCEPTION 't196_lfa_once failed: v_lfa_list has % row(s) for the employee (amount %), expected one of 5441000 from the first run',
      v_count, v_list.amount_poisha;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't196_lfa_once failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't196_lfa_once failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t196_lfa_once
