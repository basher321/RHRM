-- t210_end_to_end: one transaction through the whole system, October 2026 (31 days,
-- 21 working days Sun-Thu):
--   1. Offices; an employee record; an appointment created by the maker, issued by
--      superadmin and joined on 2026-10-01 (first posting 'appointment', status
--      'employed', casual leave credited on joining).
--   2. Initial pay proposed by the maker with hr.propose_initial_fixation (grade 9 step 1
--      of the current scale, Tk 22,000 = 2200000) and issued by superadmin; a bank
--      account; a PF account at 1000 bps.
--   3. Punches 09:00-17:00 on 20 of the 21 working days (not 14 October); one day of
--      casual leave on 14 October (Wednesday) submitted by the maker and approved by
--      superadmin; every day of October processed.
--   4. A monthly payroll run for October calculated by the maker, approved and finalised
--      by superadmin.
-- Then:
--   * net pay = BASIC 2200000 + HOUSE_RENT 990000 + MEDICAL_ALLOW 150000
--     + LUNCH_SUBSIDY 400000 (20 days x 20000) - (PF_EMP 220000 + WELFARE 10000
--     + GROUP_INSURANCE 5000 + REVENUE_STAMP 1000) = 3504000;
--   * one PF ledger 'contribution' credit of 220000 dated 2026-10-31 at the branch;
--   * 2026-10-14 is a 'leave' day in hr.attendance_days, and v_monthly_attendance shows
--     21 working days and 20 attended;
--   * hr.service_book shows the 'appointment' and the 'pay_fixation' events;
--   * hr.database_health() reports every check ok.
-- Needs every step 01-23 applied and seeded (payroll engine 21, salary 22, reports 23).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't210_end_to_end';
SET LOCAL app.enc_key    = 't210-dummy-key-not-a-real-secret';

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
  v_app      uuid;
  v_fix      uuid;
  v_acc      uuid;
  v_leave    uuid;
  v_payroll  uuid;
  v_cycle    uuid;
  v_cal      uuid;
  v_run      uuid;
  v_rows     jsonb;
  v_d        date;
  v_net      bigint;
  v_count    integer;
  v_status   text;
  v_m        record;
  v_bad      text;
  v_state    text;
  v_msg      text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't210_end_to_end failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT id INTO v_payroll FROM hr.payrolls WHERE payroll_code = 'officers';
  IF v_payroll IS NULL THEN
    RAISE EXCEPTION 't210_end_to_end failed: payroll seed missing (run migrate.ps1 -Seed)';
  END IF;

  -- 1. Offices, maker, employee record, appointment and joining.
  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T210-HO', 'T210 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T210-DV', 'T210 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T210-ZN', 'T210 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T210-BR', 'T210 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t210_maker', 'T210 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, res.id, true, p.c, p.e
    FROM hr.resources res
    JOIN (VALUES ('service_events', true, true), ('employee_records', true, true), ('pay_fixation', true, false),
                 ('attendance', true, true), ('leave', true, false), ('provident_fund', true, false),
                 ('payroll_runs', true, true)) AS p (code, c, e) ON p.code = res.resource_code;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t210_maker', 'T210 Maker', '$argon2id$t210') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T210-1', '2101', '1995-05-05', 'ssc', 'male', '2026-10-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_names (employee_id, name_en, father_name_en, mother_name_en, effective_from)
  VALUES (v_emp, 'T210 Employee', 'T210 Father', 'T210 Mother', '2026-10-01');

  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.appointments (order_date, candidate_name_en, father_name_en, address_text, office_id,
                               designation_id, post_id, class_id, join_by_date)
  SELECT '2026-09-15', 'T210 Employee', 'T210 Father', 'T210 Village, Rajshahi', v_branch, d.id, p.id, c.id, '2026-10-15'
    FROM hr.designations d, hr.posts p, hr.employee_classes c
   WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer' AND c.class_code = 'permanent'
  RETURNING id INTO v_app;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.appointments SET status = 'issued' WHERE id = v_app;
  PERFORM set_config('app.user_id', v_maker::text, true);
  UPDATE hr.appointments SET status = 'joined', employee_id = v_emp, joined_on = '2026-10-01' WHERE id = v_app;
  SELECT st.status_code INTO v_status
    FROM hr.employees e JOIN hr.employment_statuses st ON st.id = e.current_status_id WHERE e.id = v_emp;
  IF v_status IS DISTINCT FROM 'employed' THEN
    RAISE EXCEPTION 't210_end_to_end failed: after joining the status is %, expected employed', v_status;
  END IF;

  -- 2. Initial pay, bank account, PF account.
  v_fix := hr.propose_initial_fixation(v_emp, 9::smallint);
  INSERT INTO hr.pf_accounts (employee_id, alphabet, opened_on, first_posting_office_id)
  VALUES (v_emp, 'T', '2026-10-01', v_branch) RETURNING id INTO v_acc;
  INSERT INTO hr.pf_contribution_rates (account_id, rate_bps, effective_from) VALUES (v_acc, 1000, '2026-10-01');
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;
  IF (SELECT current_basic_poisha FROM hr.employees WHERE id = v_emp) IS DISTINCT FROM 2200000 THEN
    RAISE EXCEPTION 't210_end_to_end failed: current basic after the initial fixation is %, expected 2200000',
      (SELECT current_basic_poisha FROM hr.employees WHERE id = v_emp);
  END IF;
  PERFORM hr.set_bank_account(v_emp, 'Rajshahi Krishi Unnayan Bank', 'T210 Branch', '2100000000001', NULL, '2026-10-01');

  -- 3. Punches, leave, attendance processing.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.employee_device_ids (employee_id, device_kind, enrol_id, valid_from)
  VALUES (v_emp, 'biometric', 'T210-ENR-1', '2026-10-01');
  SELECT jsonb_agg(jsonb_build_object('device_kind', 'biometric', 'enrol_id', 'T210-ENR-1',
                                      'punched_at', to_char(d.d, 'YYYY-MM-DD') || ' ' || t.t || '+06'))
    INTO v_rows
    FROM generate_series(DATE '2026-10-01', DATE '2026-10-31', interval '1 day') AS d (d)
   CROSS JOIN (VALUES ('09:00'), ('17:00')) AS t (t)
   WHERE extract(isodow FROM d.d) NOT IN (5, 6)
     AND d.d::date <> DATE '2026-10-14';
  PERFORM hr.import_punches('t210', NULL, v_rows);

  INSERT INTO hr.leave_applications (employee_id, leave_type_id, from_date, to_date, reason)
  SELECT v_emp, t.id, '2026-10-14', '2026-10-14', 'T210 casual leave'
    FROM hr.leave_types t WHERE t.leave_code = 'casual'
  RETURNING id INTO v_leave;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.leave_applications SET status = 'approved' WHERE id = v_leave;

  PERFORM set_config('app.user_id', v_maker::text, true);
  FOR v_d IN SELECT g::date FROM generate_series(DATE '2026-10-01', DATE '2026-10-31', interval '1 day') AS g LOOP
    PERFORM hr.process_attendance(v_d, v_branch);
  END LOOP;
  SELECT day_status INTO v_status FROM hr.attendance_days WHERE employee_id = v_emp AND att_date = '2026-10-14';
  IF v_status IS DISTINCT FROM 'leave' THEN
    RAISE EXCEPTION 't210_end_to_end failed: 2026-10-14 is %, expected leave', v_status;
  END IF;
  SELECT * INTO v_m FROM hr.v_monthly_attendance m WHERE m.employee_id = v_emp AND m.year = 2026 AND m.month = 10;
  IF v_m.working_days IS DISTINCT FROM 21 OR v_m.days_attended IS DISTINCT FROM 20 THEN
    RAISE EXCEPTION 't210_end_to_end failed: October shows % working and % attended days, expected 21 and 20',
      v_m.working_days, v_m.days_attended;
  END IF;

  -- 4. Monthly payroll run.
  PERFORM set_config('app.user_id', v_sa::text, true);
  INSERT INTO hr.pay_cycles (cycle_code, cycle_kind, name_en)
  VALUES ('t210_monthly', 'normal', 'T210 Monthly') RETURNING id INTO v_cycle;
  INSERT INTO hr.pay_calendars (cycle_id, period_key, period_start, period_end, pay_date)
  VALUES (v_cycle, '2026-10', '2026-10-01', '2026-10-31', '2026-10-31') RETURNING id INTO v_cal;
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_runs (payroll_id, calendar_id, office_scope_id)
  VALUES (v_payroll, v_cal, v_div) RETURNING id INTO v_run;
  PERFORM hr.calculate_pay_run(v_run);
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_runs SET status = 'approved' WHERE id = v_run;
  UPDATE hr.pay_runs SET status = 'finalised' WHERE id = v_run;

  -- Payslip net.
  SELECT net_poisha INTO v_net FROM hr.pay_run_employees WHERE run_id = v_run AND employee_id = v_emp;
  IF v_net IS DISTINCT FROM 3504000 THEN
    RAISE EXCEPTION 't210_end_to_end failed: net pay is %, expected 3504000', v_net;
  END IF;
  SELECT count(*) INTO v_count FROM hr.v_payslip p WHERE p.run_id = v_run AND p.employee_id = v_emp;
  IF v_count = 0 THEN
    RAISE EXCEPTION 't210_end_to_end failed: no payslip rows for the employee';
  END IF;

  -- PF ledger credit.
  SELECT count(*) INTO v_count FROM hr.pf_ledger l
   WHERE l.account_id = v_acc AND l.entry_kind = 'contribution' AND l.entry_side = 'credit'
     AND l.amount_poisha = 220000 AND l.entry_date = '2026-10-31' AND l.office_id = v_branch;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't210_end_to_end failed: % PF contribution credit(s) of 220000 on 2026-10-31, expected 1', v_count;
  END IF;

  -- Service book.
  IF NOT EXISTS (SELECT 1 FROM hr.service_book(v_emp) s WHERE s.event_kind = 'appointment')
     OR NOT EXISTS (SELECT 1 FROM hr.service_book(v_emp) s WHERE s.event_kind = 'pay_fixation') THEN
    RAISE EXCEPTION 't210_end_to_end failed: the service book lacks the appointment or the pay fixation event';
  END IF;

  -- Database health.
  SELECT count(*), string_agg(h.check_name || ': ' || coalesce(h.detail, '?'), '; ')
         FILTER (WHERE NOT h.ok)
    INTO v_count, v_bad
    FROM hr.database_health() h;
  IF v_count = 0 THEN
    RAISE EXCEPTION 't210_end_to_end failed: hr.database_health() returned no rows';
  END IF;
  IF v_bad IS NOT NULL THEN
    RAISE EXCEPTION 't210_end_to_end failed: database_health checks not ok: %', v_bad;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't210_end_to_end failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't210_end_to_end failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t210_end_to_end
