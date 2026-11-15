-- t181_versions: one full-month officer (basic 5441000) in a test division.
--   * The seeded HOUSE_RENT version is closed at 2026-12-01 and a new version from
--     2026-12-01 at 50% is added: the November run gets HOUSE_RENT 2448500 (45%), the
--     December run gets 2720500 (50%).
--   * A test component T181_EXTRA (fixed 7000) in officers_all appears in the November
--     run; after it is deactivated the December run has no T181_EXTRA line and the
--     November line is still there.
--   * An employee override on WELFARE (override_level 'none', in the employee's group)
--     fails with 23514 mentioning 'override_level'.
-- Needs the seed db/seed/021_payroll.sql.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't181_versions';
SET LOCAL app.enc_key    = 't181-dummy-key-not-a-real-secret';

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
  v_group   uuid;
  v_hr      uuid;
  v_extra   uuid;
  v_welfare uuid;
  v_cycle   uuid;
  v_cal_nov uuid;
  v_cal_dec uuid;
  v_run_nov uuid;
  v_run_dec uuid;
  v_amount  bigint;
  v_count   integer;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't181_versions failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT id INTO v_payroll FROM hr.payrolls WHERE payroll_code = 'officers';
  SELECT id INTO v_group   FROM hr.pay_groups WHERE group_code = 'officers_all';
  SELECT id INTO v_hr      FROM hr.pay_components WHERE component_code = 'HOUSE_RENT';
  SELECT id INTO v_welfare FROM hr.pay_components WHERE component_code = 'WELFARE';
  IF v_payroll IS NULL OR v_group IS NULL OR v_hr IS NULL OR v_welfare IS NULL THEN
    RAISE EXCEPTION 't181_versions failed: payroll seed missing (run migrate.ps1 -Seed)';
  END IF;

  -- Offices.
  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T181-HO', 'T181 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T181-DV', 'T181 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T181-ZN', 'T181 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T181-BR', 'T181 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- Maker: payroll_runs view/create/edit/approve, pay_fixation view/create, employee view.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t181_maker', 'T181 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, p.c, p.e, p.a
    FROM hr.resources r
    JOIN (VALUES ('payroll_runs', true, true, true), ('pay_fixation', true, false, false),
                 ('employee_records', false, false, false)) AS p (code, c, e, a) ON p.code = r.resource_code;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t181_maker', 'T181 Maker', '$argon2id$t181') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  -- Officer, posted since 2010, basic 5441000 (a test scale with one step), bank account.
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T181-1', '1811', '1980-01-01', 'ssc', 'male', '2010-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2010-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2010-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t181_scale', 'T181 Pay Scale', '2005-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 6, 5441000, 5441000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_emp, v_grade, 1, 5441000, 'initial', '2010-01-01') RETURNING id INTO v_fix;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;
  PERFORM hr.set_bank_account(v_emp, 'Rajshahi Krishi Unnayan Bank', 'T181 Branch', '1810000000001', NULL, '2010-01-01');

  -- New HOUSE_RENT version from 1 December 2026 (50%).
  UPDATE hr.pay_component_versions SET effective_to = '2026-12-01'
   WHERE component_id = v_hr AND effective_to IS NULL;
  INSERT INTO hr.pay_component_versions (component_id, effective_from, calc_type, formula, processing_order,
                                         proration, override_level)
  VALUES (v_hr, '2026-12-01', 'formula', 'ROUND(BASIC * 50 / 100, 100)', 20, 'paid_days', 'employee');

  -- Test component T181_EXTRA in officers_all.
  INSERT INTO hr.pay_components (component_code, name_en, component_kind)
  VALUES ('T181_EXTRA', 'T181 Extra', 'earning') RETURNING id INTO v_extra;
  INSERT INTO hr.pay_component_versions (component_id, effective_from, calc_type, fixed_poisha, processing_order)
  VALUES (v_extra, '2000-01-01', 'fixed', 7000, 20);
  INSERT INTO hr.pay_group_components (group_id, component_id) VALUES (v_group, v_extra);

  -- Test cycle with November and December 2026.
  INSERT INTO hr.pay_cycles (cycle_code, cycle_kind, name_en)
  VALUES ('t181_monthly', 'normal', 'T181 Monthly') RETURNING id INTO v_cycle;
  INSERT INTO hr.pay_calendars (cycle_id, period_key, period_start, period_end, pay_date)
  VALUES (v_cycle, '2026-11', '2026-11-01', '2026-11-30', '2026-11-30') RETURNING id INTO v_cal_nov;
  INSERT INTO hr.pay_calendars (cycle_id, period_key, period_start, period_end, pay_date)
  VALUES (v_cycle, '2026-12', '2026-12-01', '2026-12-31', '2026-12-31') RETURNING id INTO v_cal_dec;

  -- November run: old HOUSE_RENT version, T181_EXTRA present.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_runs (payroll_id, calendar_id, office_scope_id)
  VALUES (v_payroll, v_cal_nov, v_div) RETURNING id INTO v_run_nov;
  PERFORM hr.calculate_pay_run(v_run_nov);
  SELECT l.amount_poisha INTO v_amount
    FROM hr.pay_run_lines l JOIN hr.pay_run_employees re ON re.id = l.run_employee_id
   WHERE re.run_id = v_run_nov AND re.employee_id = v_emp AND l.component_id = v_hr;
  IF v_amount IS DISTINCT FROM 2448500 THEN
    RAISE EXCEPTION 't181_versions failed: November HOUSE_RENT = %, expected 2448500 (old version)', v_amount;
  END IF;
  SELECT l.amount_poisha INTO v_amount
    FROM hr.pay_run_lines l JOIN hr.pay_run_employees re ON re.id = l.run_employee_id
   WHERE re.run_id = v_run_nov AND re.employee_id = v_emp AND l.component_id = v_extra;
  IF v_amount IS DISTINCT FROM 7000 THEN
    RAISE EXCEPTION 't181_versions failed: November T181_EXTRA = %, expected 7000', v_amount;
  END IF;

  -- Deactivate T181_EXTRA, then the December run: new HOUSE_RENT version, no T181_EXTRA.
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_components SET is_active = false WHERE id = v_extra;
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_runs (payroll_id, calendar_id, office_scope_id)
  VALUES (v_payroll, v_cal_dec, v_div) RETURNING id INTO v_run_dec;
  PERFORM hr.calculate_pay_run(v_run_dec);
  SELECT l.amount_poisha INTO v_amount
    FROM hr.pay_run_lines l JOIN hr.pay_run_employees re ON re.id = l.run_employee_id
   WHERE re.run_id = v_run_dec AND re.employee_id = v_emp AND l.component_id = v_hr;
  IF v_amount IS DISTINCT FROM 2720500 THEN
    RAISE EXCEPTION 't181_versions failed: December HOUSE_RENT = %, expected 2720500 (new version)', v_amount;
  END IF;
  SELECT count(*) INTO v_count
    FROM hr.pay_run_lines l JOIN hr.pay_run_employees re ON re.id = l.run_employee_id
   WHERE re.run_id = v_run_dec AND l.component_id = v_extra;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't181_versions failed: the deactivated T181_EXTRA has % line(s) in the December run', v_count;
  END IF;
  SELECT count(*) INTO v_count
    FROM hr.pay_run_lines l JOIN hr.pay_run_employees re ON re.id = l.run_employee_id
   WHERE re.run_id = v_run_nov AND l.component_id = v_extra AND l.amount_poisha = 7000;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't181_versions failed: the November T181_EXTRA line is gone after deactivation (% rows)', v_count;
  END IF;

  -- Employee override on a component with override_level 'none' fails.
  PERFORM set_config('app.user_id', v_sa::text, true);
  v_state := NULL;
  BEGIN
    INSERT INTO hr.employee_pay_components (employee_id, component_id, override_fixed_poisha, effective_from, reason)
    VALUES (v_emp, v_welfare, 5000, '2026-11-01', 'T181 override on a none-level component');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't181_versions failed: an employee override on WELFARE (override_level none) was saved';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%override_level%' THEN
    RAISE EXCEPTION 't181_versions failed: override expected 23514 "override_level", got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't181_versions failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't181_versions failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t181_versions
