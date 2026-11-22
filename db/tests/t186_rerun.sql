-- t186_rerun: one full-month officer (basic 5441000, PF rate 1000 bps), November 2026.
--   * After calculation, hr.reset_pay_run removes the run's employee and line rows, sets
--     status 'draft', calculated_at NULL and attempt_no 0 -> 1; inputs are kept.
--   * After recalculation, the HOUSE_RENT formula is changed to 50% and
--     hr.recalculate_components(run, '{HOUSE_RENT}') gives HOUSE_RENT 2720500 while the
--     BASIC and MEDICAL_ALLOW lines keep their ids and amounts; with the kept ARREAR
--     input of 100000, gross becomes 5441000 + 2720500 + 150000 + 100000 = 8411500 and
--     net 8411500 - 560100 = 7851400.
--   * Once the run is approved and finalised by a second user, hr.reset_pay_run fails
--     with 23514 mentioning 'finalised'.
-- Needs the seed db/seed/021_payroll.sql.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't186_rerun';
SET LOCAL app.enc_key    = 't186-dummy-key-not-a-real-secret';

DO $$
DECLARE
  v_sa        uuid;
  v_maker     uuid;
  v_role      uuid;
  v_dist      uuid;
  v_ho        uuid;
  v_div       uuid;
  v_zone      uuid;
  v_branch    uuid;
  v_emp       uuid;
  v_scale     uuid;
  v_grade     uuid;
  v_fix       uuid;
  v_acc       uuid;
  v_payroll   uuid;
  v_hr        uuid;
  v_arrear    uuid;
  v_cycle     uuid;
  v_cal       uuid;
  v_run       uuid;
  v_run_row   record;                     -- a hr.pay_runs row
  v_re        record;                     -- a hr.pay_run_employees row
  v_basic_id  uuid;
  v_basic_amt bigint;
  v_med_id    uuid;
  v_med_amt   bigint;
  v_id        uuid;
  v_amt       bigint;
  v_count     integer;
  v_state     text;
  v_msg       text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't186_rerun failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT id INTO v_payroll FROM hr.payrolls WHERE payroll_code = 'officers';
  SELECT id INTO v_hr      FROM hr.pay_components WHERE component_code = 'HOUSE_RENT';
  SELECT id INTO v_arrear  FROM hr.pay_components WHERE component_code = 'ARREAR';
  IF v_payroll IS NULL OR v_hr IS NULL OR v_arrear IS NULL THEN
    RAISE EXCEPTION 't186_rerun failed: payroll seed missing (run migrate.ps1 -Seed)';
  END IF;

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T186-HO', 'T186 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T186-DV', 'T186 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T186-ZN', 'T186 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T186-BR', 'T186 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t186_maker', 'T186 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, res.id, true, p.c, p.e
    FROM hr.resources res
    JOIN (VALUES ('payroll_runs', true, true), ('pay_fixation', true, false), ('employee_records', false, false))
         AS p (code, c, e) ON p.code = res.resource_code;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t186_maker', 'T186 Maker', '$argon2id$t186') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T186-1', '1861', '1980-01-01', 'ssc', 'male', '2010-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2010-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2010-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t186_scale', 'T186 Pay Scale', '2005-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 6, 5441000, 5441000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_emp, v_grade, 1, 5441000, 'initial', '2010-01-01') RETURNING id INTO v_fix;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;
  -- PF account at 1000 bps, so PF_EMP is 544100 and deductions are 560100 (as in t184).
  INSERT INTO hr.pf_accounts (employee_id, alphabet, opened_on, first_posting_office_id)
  VALUES (v_emp, 'T', '2010-01-01', v_branch) RETURNING id INTO v_acc;
  INSERT INTO hr.pf_contribution_rates (account_id, rate_bps, effective_from) VALUES (v_acc, 1000, '2010-01-01');
  PERFORM hr.set_bank_account(v_emp, 'Rajshahi Krishi Unnayan Bank', 'T186 Branch', '1860000000001', NULL, '2010-01-01');

  INSERT INTO hr.pay_cycles (cycle_code, cycle_kind, name_en)
  VALUES ('t186_monthly', 'normal', 'T186 Monthly') RETURNING id INTO v_cycle;
  INSERT INTO hr.pay_calendars (cycle_id, period_key, period_start, period_end, pay_date)
  VALUES (v_cycle, '2026-11', '2026-11-01', '2026-11-30', '2026-11-30') RETURNING id INTO v_cal;

  -- Calculate, with one input (an arrear) that must survive the reset.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_runs (payroll_id, calendar_id, office_scope_id)
  VALUES (v_payroll, v_cal, v_div) RETURNING id INTO v_run;
  INSERT INTO hr.pay_run_inputs (run_id, employee_id, component_id, amount_poisha)
  VALUES (v_run, v_emp, v_arrear, 100000);
  PERFORM hr.calculate_pay_run(v_run);
  SELECT count(*) INTO v_count FROM hr.pay_run_employees WHERE run_id = v_run;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't186_rerun failed: % run employees after calculation, expected 1', v_count;
  END IF;

  -- Reset clears results and raises attempt_no.
  PERFORM hr.reset_pay_run(v_run);
  SELECT * INTO v_run_row FROM hr.pay_runs WHERE id = v_run;
  IF v_run_row.status <> 'draft' OR v_run_row.attempt_no <> 1 OR v_run_row.calculated_at IS NOT NULL THEN
    RAISE EXCEPTION 't186_rerun failed: after reset status % attempt_no % calculated_at %, expected draft 1 NULL',
      v_run_row.status, v_run_row.attempt_no, v_run_row.calculated_at;
  END IF;
  SELECT count(*) INTO v_count FROM hr.pay_run_employees WHERE run_id = v_run;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't186_rerun failed: % run employees remain after reset', v_count;
  END IF;
  SELECT count(*) INTO v_count
    FROM hr.pay_run_lines l WHERE l.run_employee_id IN (SELECT id FROM hr.pay_run_employees WHERE run_id = v_run);
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't186_rerun failed: % lines remain after reset', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.pay_run_inputs WHERE run_id = v_run AND amount_poisha = 100000;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't186_rerun failed: the run input was not kept by the reset';
  END IF;

  -- Recalculate, then change HOUSE_RENT and recalculate only that component.
  PERFORM hr.calculate_pay_run(v_run);
  SELECT * INTO v_re FROM hr.pay_run_employees WHERE run_id = v_run AND employee_id = v_emp;
  SELECT l.id, l.amount_poisha INTO v_basic_id, v_basic_amt
    FROM hr.pay_run_lines l JOIN hr.pay_components c ON c.id = l.component_id
   WHERE l.run_employee_id = v_re.id AND c.component_code = 'BASIC';
  SELECT l.id, l.amount_poisha INTO v_med_id, v_med_amt
    FROM hr.pay_run_lines l JOIN hr.pay_components c ON c.id = l.component_id
   WHERE l.run_employee_id = v_re.id AND c.component_code = 'MEDICAL_ALLOW';
  IF v_basic_amt IS DISTINCT FROM 5441000 OR v_med_amt IS DISTINCT FROM 150000 THEN
    RAISE EXCEPTION 't186_rerun failed: before the change BASIC % MEDICAL_ALLOW %, expected 5441000 150000',
      v_basic_amt, v_med_amt;
  END IF;

  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_component_versions SET formula = 'ROUND(BASIC * 50 / 100, 100)'
   WHERE component_id = v_hr AND effective_from <= DATE '2026-11-30'
     AND (effective_to IS NULL OR DATE '2026-11-30' < effective_to);
  PERFORM set_config('app.user_id', v_maker::text, true);
  PERFORM hr.recalculate_components(v_run, ARRAY['HOUSE_RENT']);

  SELECT l.amount_poisha INTO v_amt
    FROM hr.pay_run_lines l WHERE l.run_employee_id = v_re.id AND l.component_id = v_hr;
  IF v_amt IS DISTINCT FROM 2720500 THEN
    RAISE EXCEPTION 't186_rerun failed: HOUSE_RENT after recalculation = %, expected 2720500', v_amt;
  END IF;
  SELECT l.id, l.amount_poisha INTO v_id, v_amt
    FROM hr.pay_run_lines l JOIN hr.pay_components c ON c.id = l.component_id
   WHERE l.run_employee_id = v_re.id AND c.component_code = 'BASIC';
  IF v_id IS DISTINCT FROM v_basic_id OR v_amt IS DISTINCT FROM v_basic_amt THEN
    RAISE EXCEPTION 't186_rerun failed: the BASIC line changed (id % -> %, amount % -> %)', v_basic_id, v_id,
      v_basic_amt, v_amt;
  END IF;
  SELECT l.id, l.amount_poisha INTO v_id, v_amt
    FROM hr.pay_run_lines l JOIN hr.pay_components c ON c.id = l.component_id
   WHERE l.run_employee_id = v_re.id AND c.component_code = 'MEDICAL_ALLOW';
  IF v_id IS DISTINCT FROM v_med_id OR v_amt IS DISTINCT FROM v_med_amt THEN
    RAISE EXCEPTION 't186_rerun failed: the MEDICAL_ALLOW line changed (id % -> %, amount % -> %)', v_med_id, v_id,
      v_med_amt, v_amt;
  END IF;
  -- Gross: 5441000 + 2720500 + 150000 + 100000 (arrear) = 8411500; deductions 560100.
  SELECT * INTO v_re FROM hr.pay_run_employees WHERE run_id = v_run AND employee_id = v_emp;
  IF v_re.gross_poisha <> 8411500 OR v_re.net_poisha <> 7851400 THEN
    RAISE EXCEPTION 't186_rerun failed: after recalculation gross % net %, expected 8411500 7851400',
      v_re.gross_poisha, v_re.net_poisha;
  END IF;

  -- Approve and finalise (a second user), then reset fails.
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_runs SET status = 'approved' WHERE id = v_run;
  UPDATE hr.pay_runs SET status = 'finalised' WHERE id = v_run;
  PERFORM set_config('app.user_id', v_maker::text, true);
  v_state := NULL;
  BEGIN
    PERFORM hr.reset_pay_run(v_run);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't186_rerun failed: a finalised run was reset';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%finalised%' THEN
    RAISE EXCEPTION 't186_rerun failed: resetting a finalised run expected 23514 "finalised", got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't186_rerun failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't186_rerun failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t186_rerun
