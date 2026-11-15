-- t195_bonus: officers A (in service since 2010) and B (joined 2026-07-20), both on basic
-- 5441000. hr.create_bonus_run(officers, 'festival', 'T195-EIDF-2026', 2026-11-25,
-- test division), called by the maker, returns a draft run created_by the maker whose
-- component_codes = {BONUS_FESTIVAL}, on a calendar of a 'bonus' cycle with period
-- 2026-11-01 .. 2026-11-30 and pay_date 2026-11-25. After calculation the run contains
-- BONUS_FESTIVAL lines only (no BASIC, no deduction); A gets 5441000 (1 basic) and B,
-- with 4 whole months of service on 2026-11-30, gets 0.
-- Needs the seeds db/seed/021_payroll.sql and db/seed/022_salary_bonus_tax.sql.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't195_bonus';
SET LOCAL app.enc_key    = 't195-dummy-key-not-a-real-secret';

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
  v_scale    uuid;
  v_grade    uuid;
  v_payroll  uuid;
  v_ea       uuid;
  v_eb       uuid;
  v_id       uuid;
  v_fix      uuid;
  v_run      uuid;
  v_row      record;
  v_cal      record;
  v_codes    text[];
  v_amount   bigint;
  r          record;
  v_state    text;
  v_msg      text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't195_bonus failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT id INTO v_payroll FROM hr.payrolls WHERE payroll_code = 'officers';
  IF v_payroll IS NULL OR NOT EXISTS (SELECT 1 FROM hr.bonus_types WHERE bonus_code = 'festival') THEN
    RAISE EXCEPTION 't195_bonus failed: payroll or bonus seed missing (run migrate.ps1 -Seed)';
  END IF;

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T195-HO', 'T195 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T195-DV', 'T195 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T195-ZN', 'T195 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T195-BR', 'T195 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t195_maker', 'T195 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, res.id, true, p.c, p.e
    FROM hr.resources res
    JOIN (VALUES ('payroll_runs', true, true), ('pay_fixation', true, false), ('employee_records', false, false))
         AS p (code, c, e) ON p.code = res.resource_code;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t195_maker', 'T195 Maker', '$argon2id$t195') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t195_scale', 'T195 Pay Scale', '2005-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 6, 5441000, 5441000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);

  FOR r IN SELECT * FROM (VALUES ('A', DATE '1980-01-01', DATE '2010-01-01', 1),
                                 ('B', DATE '1998-01-01', DATE '2026-07-20', 2)) AS t (tag, dob, joined, n)
           ORDER BY n
  LOOP
    PERFORM set_config('app.user_id', v_sa::text, true);
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T195-' || r.tag, '195' || r.n, r.dob, 'ssc', 'male', r.joined, v_branch) RETURNING id INTO v_id;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, v_branch, d.id, p.id, 'appointment', r.joined
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, r.joined FROM hr.employment_statuses s WHERE s.status_code = 'employed';
    PERFORM hr.set_bank_account(v_id, 'Rajshahi Krishi Unnayan Bank', 'T195 Branch', '195000000000' || r.n, NULL, r.joined);
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
    VALUES (v_id, v_grade, 1, 5441000, 'initial', r.joined) RETURNING id INTO v_fix;
    PERFORM set_config('app.user_id', v_sa::text, true);
    UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;
    IF r.tag = 'A' THEN v_ea := v_id; ELSE v_eb := v_id; END IF;
  END LOOP;

  -- The bonus run.
  PERFORM set_config('app.user_id', v_maker::text, true);
  v_run := hr.create_bonus_run(v_payroll, 'festival', 'T195-EIDF-2026', '2026-11-25', v_div);
  SELECT * INTO v_row FROM hr.pay_runs WHERE id = v_run;
  IF v_row.status <> 'draft' OR v_row.created_by IS DISTINCT FROM v_maker
     OR v_row.component_codes IS DISTINCT FROM ARRAY['BONUS_FESTIVAL'] OR v_row.office_scope_id IS DISTINCT FROM v_div THEN
    RAISE EXCEPTION 't195_bonus failed: bonus run status % created_by % component_codes % scope %',
      v_row.status, v_row.created_by, v_row.component_codes, v_row.office_scope_id;
  END IF;
  SELECT cal.period_key, cal.period_start, cal.period_end, cal.pay_date, cy.cycle_kind INTO v_cal
    FROM hr.pay_calendars cal JOIN hr.pay_cycles cy ON cy.id = cal.cycle_id
   WHERE cal.id = v_row.calendar_id;
  IF v_cal.cycle_kind <> 'bonus' OR v_cal.period_key <> 'T195-EIDF-2026' OR v_cal.period_start <> DATE '2026-11-01'
     OR v_cal.period_end <> DATE '2026-11-30' OR v_cal.pay_date <> DATE '2026-11-25' THEN
    RAISE EXCEPTION 't195_bonus failed: calendar % % % .. % pay %, expected a bonus calendar T195-EIDF-2026 for November paid 2026-11-25',
      v_cal.cycle_kind, v_cal.period_key, v_cal.period_start, v_cal.period_end, v_cal.pay_date;
  END IF;

  PERFORM hr.calculate_pay_run(v_run);
  SELECT array_agg(DISTINCT c.component_code ORDER BY c.component_code) INTO v_codes
    FROM hr.pay_run_lines l
    JOIN hr.pay_run_employees re ON re.id = l.run_employee_id
    JOIN hr.pay_components c ON c.id = l.component_id
   WHERE re.run_id = v_run;
  IF v_codes IS DISTINCT FROM ARRAY['BONUS_FESTIVAL'] THEN
    RAISE EXCEPTION 't195_bonus failed: the bonus run has lines for %, expected only BONUS_FESTIVAL', v_codes;
  END IF;

  FOR r IN SELECT * FROM (VALUES (v_ea, 'A (full service)', 5441000::bigint),
                                 (v_eb, 'B (4 months)',     0)) AS t (emp, label, expected)
  LOOP
    v_amount := NULL;
    SELECT l.amount_poisha INTO v_amount
      FROM hr.pay_run_lines l
      JOIN hr.pay_run_employees re ON re.id = l.run_employee_id
      JOIN hr.pay_components c ON c.id = l.component_id
     WHERE re.run_id = v_run AND re.employee_id = r.emp AND c.component_code = 'BONUS_FESTIVAL';
    IF v_amount IS DISTINCT FROM r.expected THEN
      RAISE EXCEPTION 't195_bonus failed: % BONUS_FESTIVAL = %, expected %', r.label, v_amount, r.expected;
    END IF;
  END LOOP;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't195_bonus failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't195_bonus failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t195_bonus
