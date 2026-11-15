-- t192_lunch: September 2026 has 22 working days (Sun-Thu; 2026-09-01 is a Tuesday;
-- Friday and Saturday are weekly off). One officer punches 09:00 and 17:00 on every
-- working day except 2 and 3 September (absent), so v_monthly_attendance shows
-- working_days 22 and days_attended 20 after every day of the month is processed.
-- With the seeded lunch_subsidy_per_day_poisha 20000 the September run gives
-- LUNCH_SUBSIDY = 20 x 20000 = 400000, the run employee stores working_days 22 and
-- attended_days 20, and after finalisation v_lunch_subsidy shows 22, 20 and 400000.
-- Needs the seeds db/seed/021_payroll.sql and db/seed/022_salary_bonus_tax.sql, and no
-- holiday for all offices between 2026-09-01 and 2026-09-30.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't192_lunch';
SET LOCAL app.enc_key    = 't192-dummy-key-not-a-real-secret';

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
  v_cal      uuid;
  v_run      uuid;
  v_rows     jsonb;
  v_d        date;
  v_m        record;
  v_re       record;
  v_amount   bigint;
  v_lunch    record;
  v_state    text;
  v_msg      text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't192_lunch failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT id INTO v_payroll FROM hr.payrolls WHERE payroll_code = 'officers';
  IF v_payroll IS NULL OR NOT EXISTS (SELECT 1 FROM hr.pay_components WHERE component_code = 'LUNCH_SUBSIDY') THEN
    RAISE EXCEPTION 't192_lunch failed: payroll or salary seed missing (run migrate.ps1 -Seed)';
  END IF;
  IF hr.param('lunch_subsidy_per_day_poisha', '2026-09-30')::bigint <> 20000 THEN
    RAISE EXCEPTION 't192_lunch failed: lunch_subsidy_per_day_poisha is %, expected 20000',
      hr.param('lunch_subsidy_per_day_poisha', '2026-09-30');
  END IF;

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T192-HO', 'T192 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T192-DV', 'T192 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T192-ZN', 'T192 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T192-BR', 'T192 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- Maker: payroll_runs view/create/edit, pay_fixation view/create, attendance
  -- view/create/edit.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t192_maker', 'T192 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, res.id, true, p.c, p.e
    FROM hr.resources res
    JOIN (VALUES ('payroll_runs', true, true), ('pay_fixation', true, false), ('attendance', true, true),
                 ('employee_records', false, false)) AS p (code, c, e) ON p.code = res.resource_code;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t192_maker', 'T192 Maker', '$argon2id$t192') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T192-1', '1921', '1980-01-01', 'ssc', 'male', '2010-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2010-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2010-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
  INSERT INTO hr.employee_device_ids (employee_id, device_kind, enrol_id, valid_from)
  VALUES (v_emp, 'biometric', 'T192-ENR-1', '2026-01-01');
  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t192_scale', 'T192 Pay Scale', '2005-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 6, 5441000, 5441000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_emp, v_grade, 1, 5441000, 'initial', '2010-01-01') RETURNING id INTO v_fix;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;
  PERFORM hr.set_bank_account(v_emp, 'Rajshahi Krishi Unnayan Bank', 'T192 Branch', '1920000000001', NULL, '2010-01-01');

  -- Punches 09:00 and 17:00 on each Sun-Thu of September except the 2nd and 3rd.
  SELECT jsonb_agg(jsonb_build_object('device_kind', 'biometric', 'enrol_id', 'T192-ENR-1',
                                      'punched_at', to_char(d.d, 'YYYY-MM-DD') || ' ' || t.t || '+06'))
    INTO v_rows
    FROM generate_series(DATE '2026-09-01', DATE '2026-09-30', interval '1 day') AS d (d)
   CROSS JOIN (VALUES ('09:00'), ('17:00')) AS t (t)
   WHERE extract(isodow FROM d.d) NOT IN (5, 6)
     AND d.d::date NOT IN (DATE '2026-09-02', DATE '2026-09-03');
  PERFORM set_config('app.user_id', v_maker::text, true);
  PERFORM hr.import_punches('t192', NULL, v_rows);
  FOR v_d IN SELECT g::date FROM generate_series(DATE '2026-09-01', DATE '2026-09-30', interval '1 day') AS g LOOP
    PERFORM hr.process_attendance(v_d, v_branch);
  END LOOP;
  SELECT * INTO v_m FROM hr.v_monthly_attendance m WHERE m.employee_id = v_emp AND m.year = 2026 AND m.month = 9;
  IF v_m.working_days IS DISTINCT FROM 22 OR v_m.days_attended IS DISTINCT FROM 20 THEN
    RAISE EXCEPTION 't192_lunch failed: September attendance shows working_days % days_attended %, expected 22 and 20 (is there a holiday in September?)',
      v_m.working_days, v_m.days_attended;
  END IF;

  -- The September run.
  PERFORM set_config('app.user_id', v_sa::text, true);
  INSERT INTO hr.pay_cycles (cycle_code, cycle_kind, name_en)
  VALUES ('t192_monthly', 'normal', 'T192 Monthly') RETURNING id INTO v_cycle;
  INSERT INTO hr.pay_calendars (cycle_id, period_key, period_start, period_end, pay_date)
  VALUES (v_cycle, '2026-09', '2026-09-01', '2026-09-30', '2026-09-30') RETURNING id INTO v_cal;
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_runs (payroll_id, calendar_id, office_scope_id)
  VALUES (v_payroll, v_cal, v_div) RETURNING id INTO v_run;
  PERFORM hr.calculate_pay_run(v_run);

  SELECT * INTO v_re FROM hr.pay_run_employees WHERE run_id = v_run AND employee_id = v_emp;
  IF v_re.working_days IS DISTINCT FROM 22 OR v_re.attended_days IS DISTINCT FROM 20 THEN
    RAISE EXCEPTION 't192_lunch failed: run employee working_days % attended_days %, expected 22 and 20',
      v_re.working_days, v_re.attended_days;
  END IF;
  SELECT l.amount_poisha INTO v_amount
    FROM hr.pay_run_lines l JOIN hr.pay_components c ON c.id = l.component_id
   WHERE l.run_employee_id = v_re.id AND c.component_code = 'LUNCH_SUBSIDY';
  IF v_amount IS DISTINCT FROM 400000 THEN
    RAISE EXCEPTION 't192_lunch failed: LUNCH_SUBSIDY = %, expected 400000', v_amount;
  END IF;

  -- Finalised: the lunch subsidy view.
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_runs SET status = 'approved' WHERE id = v_run;
  UPDATE hr.pay_runs SET status = 'finalised' WHERE id = v_run;
  SELECT * INTO v_lunch FROM hr.v_lunch_subsidy v WHERE v.run_id = v_run AND v.employee_id = v_emp;
  IF v_lunch.working_days IS DISTINCT FROM 22 OR v_lunch.attended_days IS DISTINCT FROM 20
     OR v_lunch.amount_poisha IS DISTINCT FROM 400000 THEN
    RAISE EXCEPTION 't192_lunch failed: v_lunch_subsidy shows % / % / %, expected 22 / 20 / 400000',
      v_lunch.working_days, v_lunch.attended_days, v_lunch.amount_poisha;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't192_lunch failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't192_lunch failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t192_lunch
