-- t184_calculation: one officer in service for the whole of November 2026 (30 days), no
-- leave, not suspended, basic Tk 54,410 (5441000 poisha), PF rate 1000 bps, a bank
-- account. With the seeded officers_all components:
--   BASIC          'BASIC' x 30/30                                    = 5441000
--   PERSONAL_PAY   0                                                  = 0
--   HOUSE_RENT     ROUND(5441000 x 45 / 100 = 2448450, 100) x 30/30   = 2448500
--   MEDICAL_ALLOW  fixed                                              = 150000
--   CONVEYANCE     fixed                                              = 0
--   PF_EMP         ROUND(5441000 x 1000 / 10000, 1), proration none   = 544100
--   WELFARE / GROUP_INSURANCE / REVENUE_STAMP                         = 10000 / 5000 / 1000
--   gross 8039500, deductions 560100, net 7479400, employer 0, not held.
-- EDUCATION_ALLOW and ARREAR have no input, so no line. Gross and deductions equal the
-- sums of the earning and deduction lines.
-- Lines follow processing order: a test 'info' component T184_ORDER (order 40, formula
-- 'HOUSE_RENT + MEDICAL_ALLOW') uses the already-computed lines: 2598500; an info line
-- changes no total.
-- Needs the seed db/seed/021_payroll.sql.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't184_calculation';
SET LOCAL app.enc_key    = 't184-dummy-key-not-a-real-secret';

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
  v_emp     uuid;
  v_scale   uuid;
  v_grade   uuid;
  v_fix     uuid;
  v_acc     uuid;
  v_payroll uuid;
  v_group   uuid;
  v_order   uuid;
  v_cycle   uuid;
  v_cal     uuid;
  v_run     uuid;
  v_n       integer;
  v_re      record;                       -- a hr.pay_run_employees row
  v_amount  bigint;
  v_sum     bigint;
  v_count   integer;
  r         record;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't184_calculation failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT id INTO v_payroll FROM hr.payrolls WHERE payroll_code = 'officers';
  SELECT id INTO v_group   FROM hr.pay_groups WHERE group_code = 'officers_all';
  IF v_payroll IS NULL OR v_group IS NULL THEN
    RAISE EXCEPTION 't184_calculation failed: payroll seed missing (run migrate.ps1 -Seed)';
  END IF;

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T184-HO', 'T184 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T184-DV', 'T184 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T184-ZN', 'T184 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T184-BR', 'T184 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- Maker: payroll_runs view/create/edit/approve, pay_fixation and provident_fund
  -- view/create, employee view.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t184_maker', 'T184 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, res.id, true, p.c, p.e, p.a
    FROM hr.resources res
    JOIN (VALUES ('payroll_runs', true, true, true), ('pay_fixation', true, false, false),
                 ('provident_fund', true, false, false), ('employee_records', false, false, false))
         AS p (code, c, e, a) ON p.code = res.resource_code;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t184_maker', 'T184 Maker', '$argon2id$t184') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  -- Officer since 2010, basic 5441000, PF 1000 bps, bank account.
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T184-1', '1841', '1980-01-01', 'ssc', 'male', '2010-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2010-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2010-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t184_scale', 'T184 Pay Scale', '2005-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 6, 5441000, 5441000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_emp, v_grade, 1, 5441000, 'initial', '2010-01-01') RETURNING id INTO v_fix;
  INSERT INTO hr.pf_accounts (employee_id, alphabet, opened_on, first_posting_office_id)
  VALUES (v_emp, 'T', '2010-01-01', v_branch) RETURNING id INTO v_acc;
  INSERT INTO hr.pf_contribution_rates (account_id, rate_bps, effective_from) VALUES (v_acc, 1000, '2010-01-01');
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;
  PERFORM hr.set_bank_account(v_emp, 'Rajshahi Krishi Unnayan Bank', 'T184 Branch', '1840000000001', NULL, '2010-01-01');

  -- Info component to show processing order.
  INSERT INTO hr.pay_components (component_code, name_en, component_kind)
  VALUES ('T184_ORDER', 'T184 Order check', 'info') RETURNING id INTO v_order;
  INSERT INTO hr.pay_component_versions (component_id, effective_from, calc_type, formula, processing_order, proration)
  VALUES (v_order, '2000-01-01', 'formula', 'HOUSE_RENT + MEDICAL_ALLOW', 40, 'none');
  INSERT INTO hr.pay_group_components (group_id, component_id) VALUES (v_group, v_order);

  INSERT INTO hr.pay_cycles (cycle_code, cycle_kind, name_en)
  VALUES ('t184_monthly', 'normal', 'T184 Monthly') RETURNING id INTO v_cycle;
  INSERT INTO hr.pay_calendars (cycle_id, period_key, period_start, period_end, pay_date)
  VALUES (v_cycle, '2026-11', '2026-11-01', '2026-11-30', '2026-11-30') RETURNING id INTO v_cal;

  -- Calculate.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_runs (payroll_id, calendar_id, office_scope_id)
  VALUES (v_payroll, v_cal, v_div) RETURNING id INTO v_run;
  v_n := hr.calculate_pay_run(v_run);
  IF v_n <> 1 THEN
    RAISE EXCEPTION 't184_calculation failed: calculate_pay_run processed % employees, expected 1', v_n;
  END IF;
  IF (SELECT status FROM hr.pay_runs WHERE id = v_run) <> 'calculated'
     OR (SELECT calculated_at FROM hr.pay_runs WHERE id = v_run) IS NULL THEN
    RAISE EXCEPTION 't184_calculation failed: the run is not calculated with calculated_at set';
  END IF;

  SELECT * INTO v_re FROM hr.pay_run_employees WHERE run_id = v_run AND employee_id = v_emp;
  IF v_re.id IS NULL THEN
    RAISE EXCEPTION 't184_calculation failed: no run employee row';
  END IF;
  IF v_re.days_in_period <> 30 OR v_re.paid_days_x100 <> 3000 OR v_re.basic_poisha <> 5441000 THEN
    RAISE EXCEPTION 't184_calculation failed: days % paid_days_x100 % basic %, expected 30 3000 5441000',
      v_re.days_in_period, v_re.paid_days_x100, v_re.basic_poisha;
  END IF;

  FOR r IN SELECT * FROM (VALUES ('BASIC', 5441000::bigint), ('PERSONAL_PAY', 0), ('HOUSE_RENT', 2448500),
                                 ('MEDICAL_ALLOW', 150000), ('CONVEYANCE', 0), ('PF_EMP', 544100),
                                 ('WELFARE', 10000), ('GROUP_INSURANCE', 5000), ('REVENUE_STAMP', 1000),
                                 ('T184_ORDER', 2598500)) AS t (code, expected)
  LOOP
    v_amount := NULL;
    SELECT l.amount_poisha INTO v_amount
      FROM hr.pay_run_lines l JOIN hr.pay_components c ON c.id = l.component_id
     WHERE l.run_employee_id = v_re.id AND c.component_code = r.code;
    IF v_amount IS DISTINCT FROM r.expected THEN
      RAISE EXCEPTION 't184_calculation failed: % = %, expected %', r.code, v_amount, r.expected;
    END IF;
  END LOOP;
  SELECT count(*) INTO v_count
    FROM hr.pay_run_lines l JOIN hr.pay_components c ON c.id = l.component_id
   WHERE l.run_employee_id = v_re.id AND c.component_code IN ('EDUCATION_ALLOW', 'ARREAR');
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't184_calculation failed: % line(s) for input components without an input', v_count;
  END IF;

  IF v_re.gross_poisha <> 8039500 OR v_re.deductions_poisha <> 560100 OR v_re.net_poisha <> 7479400
     OR v_re.employer_poisha <> 0 OR v_re.held THEN
    RAISE EXCEPTION 't184_calculation failed: gross % deductions % net % employer % held %, expected 8039500 560100 7479400 0 false',
      v_re.gross_poisha, v_re.deductions_poisha, v_re.net_poisha, v_re.employer_poisha, v_re.held;
  END IF;
  SELECT coalesce(sum(l.amount_poisha), 0) INTO v_sum
    FROM hr.pay_run_lines l JOIN hr.pay_components c ON c.id = l.component_id
   WHERE l.run_employee_id = v_re.id AND c.component_kind = 'earning';
  IF v_sum <> v_re.gross_poisha THEN
    RAISE EXCEPTION 't184_calculation failed: earning lines sum to %, gross is %', v_sum, v_re.gross_poisha;
  END IF;
  SELECT coalesce(sum(l.amount_poisha), 0) INTO v_sum
    FROM hr.pay_run_lines l JOIN hr.pay_components c ON c.id = l.component_id
   WHERE l.run_employee_id = v_re.id AND c.component_kind = 'deduction';
  IF v_sum <> v_re.deductions_poisha THEN
    RAISE EXCEPTION 't184_calculation failed: deduction lines sum to %, deductions are %', v_sum, v_re.deductions_poisha;
  END IF;
  IF v_re.net_poisha <> v_re.gross_poisha - v_re.deductions_poisha THEN
    RAISE EXCEPTION 't184_calculation failed: net % <> gross % - deductions %', v_re.net_poisha, v_re.gross_poisha,
      v_re.deductions_poisha;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't184_calculation failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't184_calculation failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t184_calculation
