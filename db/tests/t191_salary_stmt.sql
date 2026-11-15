-- t191_salary_stmt: one officer with bank account 1910000000001 at 'Rajshahi Krishi
-- Unnayan Bank'. The November 2026 run is calculated by the maker (payroll_runs
-- view/create/edit, no approve) and finalised by superadmin; a December run is only
-- calculated.
--   * v_salary_statement shows the November row with account
--     'Rajshahi Krishi Unnayan Bank ****0001', the run employee's net and held false.
--   * hr.salary_statement_with_accounts(November) by the maker fails with 42501; by
--     superadmin it returns account_no '1910000000001' and writes exactly one
--     hr.sensitive_reveals row (user superadmin, employee_id NULL, field_name
--     'salary_statement_accounts').
--   * For the December (calculated, not finalised) run it fails with 23514 mentioning
--     'finalised'.
-- Needs the seeds db/seed/021_payroll.sql and db/seed/022_salary_bonus_tax.sql.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't191_salary_stmt';
SET LOCAL app.enc_key    = 't191-dummy-key-not-a-real-secret';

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
  v_cycle    uuid;
  v_cal_nov  uuid;
  v_cal_dec  uuid;
  v_run_nov  uuid;
  v_run_dec  uuid;
  v_net      bigint;
  v_stmt     record;
  v_full     record;
  v_before   integer;
  v_after    integer;
  v_state    text;
  v_msg      text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't191_salary_stmt failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT id INTO v_payroll FROM hr.payrolls WHERE payroll_code = 'officers';
  IF v_payroll IS NULL THEN
    RAISE EXCEPTION 't191_salary_stmt failed: payroll seed missing (run migrate.ps1 -Seed)';
  END IF;

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T191-HO', 'T191 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T191-DV', 'T191 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T191-ZN', 'T191 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T191-BR', 'T191 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- Maker: payroll_runs view/create/edit (no approve), pay_fixation view/create.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t191_maker', 'T191 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, res.id, true, p.c, p.e
    FROM hr.resources res
    JOIN (VALUES ('payroll_runs', true, true), ('pay_fixation', true, false), ('employee_records', false, false))
         AS p (code, c, e) ON p.code = res.resource_code;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t191_maker', 'T191 Maker', '$argon2id$t191') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T191-1', '1911', '1980-01-01', 'ssc', 'male', '2010-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2010-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2010-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t191_scale', 'T191 Pay Scale', '2005-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 6, 5441000, 5441000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_emp, v_grade, 1, 5441000, 'initial', '2010-01-01') RETURNING id INTO v_fix;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;
  PERFORM hr.set_bank_account(v_emp, 'Rajshahi Krishi Unnayan Bank', 'T191 Branch', '1910000000001', NULL, '2010-01-01');

  INSERT INTO hr.pay_cycles (cycle_code, cycle_kind, name_en)
  VALUES ('t191_monthly', 'normal', 'T191 Monthly') RETURNING id INTO v_cycle;
  INSERT INTO hr.pay_calendars (cycle_id, period_key, period_start, period_end, pay_date)
  VALUES (v_cycle, '2026-11', '2026-11-01', '2026-11-30', '2026-11-30') RETURNING id INTO v_cal_nov;
  INSERT INTO hr.pay_calendars (cycle_id, period_key, period_start, period_end, pay_date)
  VALUES (v_cycle, '2026-12', '2026-12-01', '2026-12-31', '2026-12-31') RETURNING id INTO v_cal_dec;

  -- November: calculated by the maker, finalised by superadmin. December: calculated only.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_runs (payroll_id, calendar_id, office_scope_id)
  VALUES (v_payroll, v_cal_nov, v_div) RETURNING id INTO v_run_nov;
  PERFORM hr.calculate_pay_run(v_run_nov);
  INSERT INTO hr.pay_runs (payroll_id, calendar_id, office_scope_id)
  VALUES (v_payroll, v_cal_dec, v_div) RETURNING id INTO v_run_dec;
  PERFORM hr.calculate_pay_run(v_run_dec);
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_runs SET status = 'approved' WHERE id = v_run_nov;
  UPDATE hr.pay_runs SET status = 'finalised' WHERE id = v_run_nov;

  -- The statement shows the masked account.
  SELECT net_poisha INTO v_net FROM hr.pay_run_employees WHERE run_id = v_run_nov AND employee_id = v_emp;
  SELECT * INTO v_stmt FROM hr.v_salary_statement s WHERE s.run_id = v_run_nov AND s.employee_id = v_emp;
  IF v_stmt.run_id IS NULL THEN
    RAISE EXCEPTION 't191_salary_stmt failed: the finalised run is not in v_salary_statement';
  END IF;
  IF v_stmt.account IS DISTINCT FROM 'Rajshahi Krishi Unnayan Bank ****0001'
     OR v_stmt.net_poisha IS DISTINCT FROM v_net OR v_stmt.held THEN
    RAISE EXCEPTION 't191_salary_stmt failed: statement account [%] net % held %, expected masked account, net % and held false',
      v_stmt.account, v_stmt.net_poisha, v_stmt.held, v_net;
  END IF;
  IF position('1910000000001' IN v_stmt.account) > 0 THEN
    RAISE EXCEPTION 't191_salary_stmt failed: v_salary_statement shows the full account number';
  END IF;

  -- The maker (no approve) cannot get full numbers.
  PERFORM set_config('app.user_id', v_maker::text, true);
  v_state := NULL;
  BEGIN
    PERFORM * FROM hr.salary_statement_with_accounts(v_run_nov);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't191_salary_stmt failed: a user without payroll_runs approve got full account numbers';
  ELSIF v_state <> '42501' THEN
    RAISE EXCEPTION 't191_salary_stmt failed: without approve expected 42501, got %: %', v_state, v_msg;
  END IF;

  -- Superadmin gets the full number; one reveal row is written.
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT count(*) INTO v_before FROM hr.sensitive_reveals
   WHERE field_name = 'salary_statement_accounts' AND employee_id IS NULL AND user_id = v_sa;
  SELECT * INTO v_full FROM hr.salary_statement_with_accounts(v_run_nov) f WHERE f.employee_id = v_emp;
  IF v_full.account_no IS DISTINCT FROM '1910000000001' THEN
    RAISE EXCEPTION 't191_salary_stmt failed: salary_statement_with_accounts returned account_no %, expected 1910000000001',
      v_full.account_no;
  END IF;
  SELECT count(*) INTO v_after FROM hr.sensitive_reveals
   WHERE field_name = 'salary_statement_accounts' AND employee_id IS NULL AND user_id = v_sa;
  IF v_after - v_before <> 1 THEN
    RAISE EXCEPTION 't191_salary_stmt failed: % reveal rows written for one call, expected 1', v_after - v_before;
  END IF;

  -- Not for a run that is not finalised.
  v_state := NULL;
  BEGIN
    PERFORM * FROM hr.salary_statement_with_accounts(v_run_dec);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't191_salary_stmt failed: full account numbers were returned for a calculated run';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%finalised%' THEN
    RAISE EXCEPTION 't191_salary_stmt failed: non-finalised run expected 23514 "finalised", got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't191_salary_stmt failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't191_salary_stmt failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t191_salary_stmt
