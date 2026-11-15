-- t206_tenure_risk:
--   * Tenure sheet: an officer with three postings - branch 1 from 2020-01-01, branch 2
--     from 2022-04-01, branch 1 again from 2024-01-01 (open) - has three rows in
--     hr.v_tenure_sheet with duration_text '2 yrs 3 mo', '1 yr 9 mo' and, for the open
--     posting, hr.duration_between('2024-01-01', current_date).
--   * Risk & charge: three test components in officers_all - T206_RISK1 (earning, fixed
--     30000) and T206_RISK2 (deduction, fixed 2000) with report_group 'risk_charge', and
--     T206_PLAIN (earning, fixed 1000) without. After an October 2026 run is finalised,
--     hr.v_risk_charge shows exactly two lines for the run: T206_RISK1 30000 and
--     T206_RISK2 2000.
-- Needs the seeds and migrations 021 (payroll engine) and 023.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't206_tenure_risk';
SET LOCAL app.enc_key    = 't206-dummy-key-not-a-real-secret';

DO $$
DECLARE
  v_sa       uuid;
  v_maker    uuid;
  v_role     uuid;
  v_dist     uuid;
  v_ho       uuid;
  v_div      uuid;
  v_zone     uuid;
  v_br1      uuid;
  v_br2      uuid;
  v_emp      uuid;
  v_officer  uuid;
  v_post     uuid;
  v_scale    uuid;
  v_grade    uuid;
  v_fix      uuid;
  v_payroll  uuid;
  v_group    uuid;
  v_cycle    uuid;
  v_cal      uuid;
  v_run      uuid;
  v_texts    text[];
  v_expected text[];
  v_codes    text;
  v_count    integer;
  v_state    text;
  v_msg      text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't206_tenure_risk failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT id INTO v_payroll FROM hr.payrolls WHERE payroll_code = 'officers';
  SELECT id INTO v_group   FROM hr.pay_groups WHERE group_code = 'officers_all';
  IF v_payroll IS NULL OR v_group IS NULL THEN
    RAISE EXCEPTION 't206_tenure_risk failed: payroll seed missing (run migrate.ps1 -Seed)';
  END IF;

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T206-HO', 'T206 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T206-DV', 'T206 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T206-ZN', 'T206 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T206-B1', 'T206 Branch 1', 'branch', v_zone, v_dist) RETURNING id INTO v_br1;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T206-B2', 'T206 Branch 2', 'branch', v_zone, v_dist) RETURNING id INTO v_br2;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t206_maker', 'T206 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, res.id, true, p.c, p.e
    FROM hr.resources res
    JOIN (VALUES ('payroll_runs', true, true), ('pay_fixation', true, false), ('employee_records', false, false))
         AS p (code, c, e) ON p.code = res.resource_code;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t206_maker', 'T206 Maker', '$argon2id$t206') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  -- Officer with three postings.
  SELECT id INTO v_officer FROM hr.designations WHERE desig_code = 'officer';
  SELECT id INTO v_post    FROM hr.posts WHERE post_code = 'second_officer';
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T206-1', '2061', '1985-01-01', 'ssc', 'male', '2020-01-01', v_br1) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from, effective_to)
  VALUES (v_emp, v_br1, v_officer, v_post, 'appointment', '2020-01-01', '2022-04-01'),
         (v_emp, v_br2, v_officer, v_post, 'correction',  '2022-04-01', '2024-01-01');
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  VALUES (v_emp, v_br1, v_officer, v_post, 'correction', '2024-01-01');
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2020-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  -- Tenure sheet.
  SELECT array_agg(t.duration_text ORDER BY t.effective_from) INTO v_texts
    FROM hr.v_tenure_sheet t WHERE t.employee_id = v_emp;
  v_expected := ARRAY['2 yrs 3 mo', '1 yr 9 mo', hr.duration_between('2024-01-01', current_date)];
  IF v_texts IS DISTINCT FROM v_expected THEN
    RAISE EXCEPTION 't206_tenure_risk failed: tenure sheet durations %, expected %', v_texts, v_expected;
  END IF;

  -- Pay, bank account, the three test components.
  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t206_scale', 'T206 Pay Scale', '2005-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 6, 5441000, 5441000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_emp, v_grade, 1, 5441000, 'initial', '2020-01-01') RETURNING id INTO v_fix;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;
  PERFORM hr.set_bank_account(v_emp, 'Rajshahi Krishi Unnayan Bank', 'T206 Branch', '2060000000001', NULL, '2020-01-01');

  INSERT INTO hr.pay_components (component_code, name_en, component_kind, report_group) VALUES
    ('T206_RISK1', 'T206 Risk allowance', 'earning',   'risk_charge'),
    ('T206_RISK2', 'T206 Risk charge',    'deduction', 'risk_charge'),
    ('T206_PLAIN', 'T206 Plain',          'earning',   NULL);
  INSERT INTO hr.pay_component_versions (component_id, effective_from, calc_type, fixed_poisha, processing_order, proration)
  SELECT c.id, '2000-01-01', 'fixed', v.amount, 20, 'none'
    FROM hr.pay_components c
    JOIN (VALUES ('T206_RISK1', 30000::bigint), ('T206_RISK2', 2000), ('T206_PLAIN', 1000)) AS v (code, amount)
      ON v.code = c.component_code;
  INSERT INTO hr.pay_group_components (group_id, component_id)
  SELECT v_group, c.id FROM hr.pay_components c WHERE c.component_code IN ('T206_RISK1', 'T206_RISK2', 'T206_PLAIN');

  -- October run, finalised by a second user.
  INSERT INTO hr.pay_cycles (cycle_code, cycle_kind, name_en)
  VALUES ('t206_monthly', 'normal', 'T206 Monthly') RETURNING id INTO v_cycle;
  INSERT INTO hr.pay_calendars (cycle_id, period_key, period_start, period_end, pay_date)
  VALUES (v_cycle, '2026-10', '2026-10-01', '2026-10-31', '2026-10-31') RETURNING id INTO v_cal;
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_runs (payroll_id, calendar_id, office_scope_id)
  VALUES (v_payroll, v_cal, v_div) RETURNING id INTO v_run;
  PERFORM hr.calculate_pay_run(v_run);
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_runs SET status = 'approved' WHERE id = v_run;
  UPDATE hr.pay_runs SET status = 'finalised' WHERE id = v_run;

  SELECT count(*), string_agg(rc.component_code || '=' || rc.amount_poisha, ',' ORDER BY rc.component_code)
    INTO v_count, v_codes
    FROM hr.v_risk_charge rc WHERE rc.run_id = v_run;
  IF v_count <> 2 OR v_codes IS DISTINCT FROM 'T206_RISK1=30000,T206_RISK2=2000' THEN
    RAISE EXCEPTION 't206_tenure_risk failed: v_risk_charge shows % line(s) [%], expected T206_RISK1=30000,T206_RISK2=2000',
      v_count, v_codes;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't206_tenure_risk failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't206_tenure_risk failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t206_tenure_risk
