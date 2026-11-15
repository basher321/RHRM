-- t194_ta_advance: an officer has an approved 'advance_ta' receivable of 600000 (Tk 6,000;
-- installment 600000, start_month 2027-01-01, so no run recovers it first). A TA bill
-- of 1000000 (Tk 10,000; one bus fare, no DA days) is submitted by the maker, checked by
-- an HR checker and approved by superadmin. Approval:
--   * recovers the advance: recovered_poisha 600000, status 'recovered';
--   * creates one approved hr.employee_payables row: kind 'ta_bill', pay_via 'payroll',
--     amount 400000, source_ref = the bill_no.
-- The November 2026 run pays it as PAYB_TA_BILL 400000 (no RECV_ADVANCE_TA line); after
-- finalisation the payable is 'paid' with paid_run_id = that run.
-- Needs the seeds db/seed/021_payroll.sql and db/seed/022_salary_bonus_tax.sql.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't194_ta_advance';
SET LOCAL app.enc_key    = 't194-dummy-key-not-a-real-secret';

DO $$
DECLARE
  v_sa       uuid;
  v_maker    uuid;
  v_chk      uuid;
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
  v_from     date;
  v_payroll  uuid;
  v_cycle    uuid;
  v_cal      uuid;
  v_run      uuid;
  v_recv     uuid;
  v_bill     uuid;
  v_bill_no  text;
  v_payb     record;
  v_recv_r   record;
  v_count    integer;
  v_amount   bigint;
  v_state    text;
  v_msg      text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't194_ta_advance failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT id INTO v_payroll FROM hr.payrolls WHERE payroll_code = 'officers';
  IF v_payroll IS NULL OR NOT EXISTS (SELECT 1 FROM hr.number_sequences WHERE seq_key = 'ta_bill_no') THEN
    RAISE EXCEPTION 't194_ta_advance failed: payroll or salary seed missing (run migrate.ps1 -Seed)';
  END IF;

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T194-HO', 'T194 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T194-DV', 'T194 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T194-ZN', 'T194 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T194-BR', 'T194 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- Maker: payroll_runs view/create/edit, salary_allowances view/create, pay_fixation
  -- view/create. Checker: salary_allowances view/edit.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t194_maker', 'T194 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, res.id, true, p.c, p.e
    FROM hr.resources res
    JOIN (VALUES ('payroll_runs', true, true), ('salary_allowances', true, false), ('pay_fixation', true, false),
                 ('employee_records', false, false)) AS p (code, c, e) ON p.code = res.resource_code;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t194_maker', 'T194 Maker', '$argon2id$t194m') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t194_checker', 'T194 HR checker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_edit)
  SELECT v_role, res.id, true, res.resource_code = 'salary_allowances'
    FROM hr.resources res WHERE res.resource_code IN ('salary_allowances', 'employee_records');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t194_checker', 'T194 HR checker', '$argon2id$t194c') RETURNING id INTO v_chk;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_chk, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T194-1', '1941', '1980-01-01', 'ssc', 'male', '2010-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2010-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2010-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t194_scale', 'T194 Pay Scale', '2005-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 6, 5441000, 5441000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_emp, v_grade, 1, 5441000, 'initial', '2010-01-01') RETURNING id INTO v_fix;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;
  PERFORM hr.set_bank_account(v_emp, 'Rajshahi Krishi Unnayan Bank', 'T194 Branch', '1940000000001', NULL, '2010-01-01');

  -- DA rates (needed for every line, even with no DA days).
  UPDATE hr.ta_da_rates SET effective_to = effective_from + 1 WHERE effective_to IS NULL;
  SELECT coalesce(max(effective_to), DATE '2000-01-01') INTO v_from FROM hr.ta_da_rates;
  IF v_from > DATE '2026-10-05' THEN
    RAISE EXCEPTION 't194_ta_advance failed: existing DA rates run until %, after the test journey', v_from;
  END IF;
  INSERT INTO hr.ta_da_rates (grade_from, grade_to, da_per_day_poisha, effective_from)
  VALUES (1, 20, 50000, v_from);

  -- The TA advance: created by the maker, approved by superadmin.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.employee_receivables (employee_id, receivable_kind, amount_poisha, installment_poisha,
                                       start_month, reason)
  VALUES (v_emp, 'advance_ta', 600000, 600000, '2027-01-01', 'T194 TA advance') RETURNING id INTO v_recv;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.employee_receivables SET status = 'approved' WHERE id = v_recv;

  -- The TA bill of Tk 10,000.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.ta_bills (employee_id, purpose) VALUES (v_emp, 'T194 visit') RETURNING id, bill_no INTO v_bill, v_bill_no;
  INSERT INTO hr.ta_bill_lines (bill_id, journey_date, from_place, to_place, travel_mode, fare_poisha)
  VALUES (v_bill, '2026-10-05', 'Rajshahi', 'Dhaka', 'bus', 1000000);
  UPDATE hr.ta_bills SET status = 'submitted' WHERE id = v_bill;
  PERFORM set_config('app.user_id', v_chk::text, true);
  UPDATE hr.ta_bills SET status = 'checked' WHERE id = v_bill;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.ta_bills SET status = 'approved' WHERE id = v_bill;

  SELECT * INTO v_recv_r FROM hr.employee_receivables WHERE id = v_recv;
  IF v_recv_r.recovered_poisha <> 600000 OR v_recv_r.status <> 'recovered' THEN
    RAISE EXCEPTION 't194_ta_advance failed: advance recovered % status %, expected 600000 recovered',
      v_recv_r.recovered_poisha, v_recv_r.status;
  END IF;
  SELECT count(*) INTO v_count FROM hr.employee_payables WHERE employee_id = v_emp;
  SELECT * INTO v_payb FROM hr.employee_payables WHERE employee_id = v_emp;
  IF v_count <> 1 OR v_payb.payable_kind <> 'ta_bill' OR v_payb.pay_via <> 'payroll' OR v_payb.status <> 'approved'
     OR v_payb.amount_poisha <> 400000 OR v_payb.source_ref IS DISTINCT FROM v_bill_no THEN
    RAISE EXCEPTION 't194_ta_advance failed: % payable(s); kind % via % status % amount % source_ref %, expected one approved ta_bill payroll 400000 %',
      v_count, v_payb.payable_kind, v_payb.pay_via, v_payb.status, v_payb.amount_poisha, v_payb.source_ref, v_bill_no;
  END IF;

  -- The next run pays it.
  INSERT INTO hr.pay_cycles (cycle_code, cycle_kind, name_en)
  VALUES ('t194_monthly', 'normal', 'T194 Monthly') RETURNING id INTO v_cycle;
  INSERT INTO hr.pay_calendars (cycle_id, period_key, period_start, period_end, pay_date)
  VALUES (v_cycle, '2026-11', '2026-11-01', '2026-11-30', '2026-11-30') RETURNING id INTO v_cal;
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_runs (payroll_id, calendar_id, office_scope_id)
  VALUES (v_payroll, v_cal, v_div) RETURNING id INTO v_run;
  PERFORM hr.calculate_pay_run(v_run);
  SELECT l.amount_poisha INTO v_amount
    FROM hr.pay_run_lines l
    JOIN hr.pay_run_employees re ON re.id = l.run_employee_id
    JOIN hr.pay_components c ON c.id = l.component_id
   WHERE re.run_id = v_run AND re.employee_id = v_emp AND c.component_code = 'PAYB_TA_BILL';
  IF v_amount IS DISTINCT FROM 400000 THEN
    RAISE EXCEPTION 't194_ta_advance failed: PAYB_TA_BILL = %, expected 400000', v_amount;
  END IF;
  SELECT count(*) INTO v_count
    FROM hr.pay_run_lines l
    JOIN hr.pay_run_employees re ON re.id = l.run_employee_id
    JOIN hr.pay_components c ON c.id = l.component_id
   WHERE re.run_id = v_run AND c.component_code = 'RECV_ADVANCE_TA';
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't194_ta_advance failed: the recovered TA advance is still deducted in the run';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_runs SET status = 'approved' WHERE id = v_run;
  UPDATE hr.pay_runs SET status = 'finalised' WHERE id = v_run;
  SELECT * INTO v_payb FROM hr.employee_payables WHERE employee_id = v_emp;
  IF v_payb.status <> 'paid' OR v_payb.paid_run_id IS DISTINCT FROM v_run THEN
    RAISE EXCEPTION 't194_ta_advance failed: after the run the payable is % with paid_run_id %, expected paid by the run',
      v_payb.status, v_payb.paid_run_id;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't194_ta_advance failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't194_ta_advance failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t194_ta_advance
