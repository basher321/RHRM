-- t189_recv_payables: one officer with a bank account.
--   * A salary-advance receivable of 100000 with installment 60000 from 2026-10-01,
--     approved by a second user, gives RECV_ADVANCE_SALARY 60000 in the October 2026
--     run; after that run is finalised recovered_poisha is 60000 and the status is still
--     'approved'. The November run deducts the remaining 40000; after finalisation
--     recovered_poisha is 100000 and the status is 'recovered'.
--   * A TA-bill payable of 250000 with pay_via 'payroll', approved by a second user after
--     the October run, appears as PAYB_TA_BILL 250000 in the November run; after
--     finalisation it is 'paid' with paid_on = the November pay_date (2026-11-30) and
--     paid_run_id = the November run.
-- Needs the seed db/seed/021_payroll.sql.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't189_recv_payables';
SET LOCAL app.enc_key    = 't189-dummy-key-not-a-real-secret';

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
  v_payroll uuid;
  v_cycle   uuid;
  v_cal_oct uuid;
  v_cal_nov uuid;
  v_run_oct uuid;
  v_run_nov uuid;
  v_recv    uuid;
  v_payb    uuid;
  v_amount  bigint;
  v_recv_r  record;                       -- a hr.employee_receivables row
  v_payb_r  record;                       -- a hr.employee_payables row
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't189_recv_payables failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT id INTO v_payroll FROM hr.payrolls WHERE payroll_code = 'officers';
  IF v_payroll IS NULL THEN
    RAISE EXCEPTION 't189_recv_payables failed: payroll seed missing (run migrate.ps1 -Seed)';
  END IF;

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T189-HO', 'T189 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T189-DV', 'T189 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T189-ZN', 'T189 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T189-BR', 'T189 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t189_maker', 'T189 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, res.id, true, p.c, p.e
    FROM hr.resources res
    JOIN (VALUES ('payroll_runs', true, true), ('pay_fixation', true, false), ('employee_records', false, false))
         AS p (code, c, e) ON p.code = res.resource_code;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t189_maker', 'T189 Maker', '$argon2id$t189') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T189-1', '1891', '1980-01-01', 'ssc', 'male', '2010-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2010-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2010-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t189_scale', 'T189 Pay Scale', '2005-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 6, 5441000, 5441000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_emp, v_grade, 1, 5441000, 'initial', '2010-01-01') RETURNING id INTO v_fix;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;
  PERFORM hr.set_bank_account(v_emp, 'Rajshahi Krishi Unnayan Bank', 'T189 Branch', '1890000000001', NULL, '2010-01-01');

  INSERT INTO hr.pay_cycles (cycle_code, cycle_kind, name_en)
  VALUES ('t189_monthly', 'normal', 'T189 Monthly') RETURNING id INTO v_cycle;
  INSERT INTO hr.pay_calendars (cycle_id, period_key, period_start, period_end, pay_date)
  VALUES (v_cycle, '2026-10', '2026-10-01', '2026-10-31', '2026-10-31') RETURNING id INTO v_cal_oct;
  INSERT INTO hr.pay_calendars (cycle_id, period_key, period_start, period_end, pay_date)
  VALUES (v_cycle, '2026-11', '2026-11-01', '2026-11-30', '2026-11-30') RETURNING id INTO v_cal_nov;

  -- Receivable: created by the maker, approved by superadmin.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.employee_receivables (employee_id, receivable_kind, amount_poisha, installment_poisha,
                                       start_month, reason)
  VALUES (v_emp, 'advance_salary', 100000, 60000, '2026-10-01', 'T189 salary advance') RETURNING id INTO v_recv;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.employee_receivables SET status = 'approved' WHERE id = v_recv;

  -- October run: 60000 recovered.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_runs (payroll_id, calendar_id, office_scope_id)
  VALUES (v_payroll, v_cal_oct, v_div) RETURNING id INTO v_run_oct;
  PERFORM hr.calculate_pay_run(v_run_oct);
  SELECT l.amount_poisha INTO v_amount
    FROM hr.pay_run_lines l
    JOIN hr.pay_run_employees re ON re.id = l.run_employee_id
    JOIN hr.pay_components c ON c.id = l.component_id
   WHERE re.run_id = v_run_oct AND re.employee_id = v_emp AND c.component_code = 'RECV_ADVANCE_SALARY';
  IF v_amount IS DISTINCT FROM 60000 THEN
    RAISE EXCEPTION 't189_recv_payables failed: October RECV_ADVANCE_SALARY = %, expected 60000', v_amount;
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_runs SET status = 'approved' WHERE id = v_run_oct;
  UPDATE hr.pay_runs SET status = 'finalised' WHERE id = v_run_oct;
  SELECT * INTO v_recv_r FROM hr.employee_receivables WHERE id = v_recv;
  IF v_recv_r.recovered_poisha <> 60000 OR v_recv_r.status <> 'approved' THEN
    RAISE EXCEPTION 't189_recv_payables failed: after October recovered % status %, expected 60000 approved',
      v_recv_r.recovered_poisha, v_recv_r.status;
  END IF;

  -- Payable: created by the maker, approved by superadmin.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.employee_payables (employee_id, payable_kind, amount_poisha, pay_via, reason)
  VALUES (v_emp, 'ta_bill', 250000, 'payroll', 'T189 TA bill') RETURNING id INTO v_payb;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.employee_payables SET status = 'approved' WHERE id = v_payb;

  -- November run: the remaining 40000 and the TA bill.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_runs (payroll_id, calendar_id, office_scope_id)
  VALUES (v_payroll, v_cal_nov, v_div) RETURNING id INTO v_run_nov;
  PERFORM hr.calculate_pay_run(v_run_nov);
  SELECT l.amount_poisha INTO v_amount
    FROM hr.pay_run_lines l
    JOIN hr.pay_run_employees re ON re.id = l.run_employee_id
    JOIN hr.pay_components c ON c.id = l.component_id
   WHERE re.run_id = v_run_nov AND re.employee_id = v_emp AND c.component_code = 'RECV_ADVANCE_SALARY';
  IF v_amount IS DISTINCT FROM 40000 THEN
    RAISE EXCEPTION 't189_recv_payables failed: November RECV_ADVANCE_SALARY = %, expected 40000', v_amount;
  END IF;
  SELECT l.amount_poisha INTO v_amount
    FROM hr.pay_run_lines l
    JOIN hr.pay_run_employees re ON re.id = l.run_employee_id
    JOIN hr.pay_components c ON c.id = l.component_id
   WHERE re.run_id = v_run_nov AND re.employee_id = v_emp AND c.component_code = 'PAYB_TA_BILL';
  IF v_amount IS DISTINCT FROM 250000 THEN
    RAISE EXCEPTION 't189_recv_payables failed: November PAYB_TA_BILL = %, expected 250000', v_amount;
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_runs SET status = 'approved' WHERE id = v_run_nov;
  UPDATE hr.pay_runs SET status = 'finalised' WHERE id = v_run_nov;

  SELECT * INTO v_recv_r FROM hr.employee_receivables WHERE id = v_recv;
  IF v_recv_r.recovered_poisha <> 100000 OR v_recv_r.status <> 'recovered' THEN
    RAISE EXCEPTION 't189_recv_payables failed: after November recovered % status %, expected 100000 recovered',
      v_recv_r.recovered_poisha, v_recv_r.status;
  END IF;
  SELECT * INTO v_payb_r FROM hr.employee_payables WHERE id = v_payb;
  IF v_payb_r.status <> 'paid' OR v_payb_r.paid_on IS DISTINCT FROM DATE '2026-11-30'
     OR v_payb_r.paid_run_id IS DISTINCT FROM v_run_nov THEN
    RAISE EXCEPTION 't189_recv_payables failed: payable status % paid_on % paid_run_id %, expected paid 2026-11-30 and the November run',
      v_payb_r.status, v_payb_r.paid_on, v_payb_r.paid_run_id;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't189_recv_payables failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't189_recv_payables failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t189_recv_payables
