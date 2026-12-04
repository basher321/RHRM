-- t198_tax_annual: fiscal year 2050 with the test's own tables:
--   slabs 'general': Tk 3,50,000 @ 0, Tk 1,00,000 @ 5%, Tk 4,00,000 @ 10%, rest @ 15%;
--   rules: exempt_bps 3333, exempt_cap Tk 4,50,000 (45000000); rebate_income_bps 300,
--   rebate_investment_bps 1500, rebate_cap Tk 10,00,000 (100000000); minimum tax
--   city_corp 500000, other_city 400000, other_area 300000.
-- One officer (born 2000, joined 2025, basic 5441000) with profile general / city_corp,
-- declared investment 10000000, other income 0. For this test only BASIC is taxable,
-- and INCOME_TAX is in officers_all (added if the seed has not put it there).
-- July 2050 run (months_left 12, current taxable 5441000):
--   taxable_salary 65292000; exemption half_up(65292000 x 3333 / 10000) = 21761824
--   (below the cap); taxable_income 43530176; gross_tax by the slabs half_up(8530176 x 500 / 10000)
--   = 426509; rebate least(1305905, 1500000, 100000000) = 1305905 (income-based);
--   426509 - 1305905 is below 0 -> 0, raised to the city_corp minimum 500000;
--   monthly_tds = ceil(500000 / 1200) x 100 = 41700 = the run's INCOME_TAX line.
-- Direct calls on 2050-07-31, before the July run is finalised:
--   current 20000000: taxable_salary 240000000, exemption capped 45000000,
--     taxable_income 195000000, gross_tax 21000000, rebate 1500000 (investment),
--     net_tax 19500000, monthly_tds 1625000;
--   current 100000: taxable_income 800040 is below the first slab, gross_tax 0 and
--     net_tax 0 (no minimum tax), monthly_tds 0.
-- After the July run is finalised, the August run's computation has months_left 11,
--   deducted_to_date 41700 and monthly_tds ceil(458300 / 1100) x 100 = 41700.
-- A July 2051 run (fiscal year 2051 has no rules) gives INCOME_TAX 0 with a calc_note
-- mentioning 'no tax rules', and the run still calculates.
-- Fiscal years 2050 and 2051 must not exist before the test.
-- Needs the seeds db/seed/021_payroll.sql and db/seed/022_salary_bonus_tax.sql.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't198_tax_annual';
SET LOCAL app.enc_key    = 't198-dummy-key-not-a-real-secret';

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
  v_group    uuid;
  v_cycle    uuid;
  v_cal_jul  uuid;
  v_cal_aug  uuid;
  v_cal_51   uuid;
  v_run_jul  uuid;
  v_run_aug  uuid;
  v_run_51   uuid;
  v_c        record;
  v_line     record;
  v_count    integer;
  v_state    text;
  v_msg      text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't198_tax_annual failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT id INTO v_payroll FROM hr.payrolls WHERE payroll_code = 'officers';
  SELECT id INTO v_group   FROM hr.pay_groups WHERE group_code = 'officers_all';
  IF v_payroll IS NULL OR v_group IS NULL
     OR NOT EXISTS (SELECT 1 FROM hr.pay_components WHERE component_code = 'INCOME_TAX') THEN
    RAISE EXCEPTION 't198_tax_annual failed: payroll or tax seed missing (run migrate.ps1 -Seed)';
  END IF;
  IF EXISTS (SELECT 1 FROM hr.tax_years WHERE fiscal_year IN (2050, 2051)) THEN
    RAISE EXCEPTION 't198_tax_annual failed: fiscal year 2050 or 2051 already exists; the test needs them unused';
  END IF;

  -- Only BASIC is taxable here; INCOME_TAX is in officers_all.
  UPDATE hr.pay_components SET is_taxable = (component_code = 'BASIC')
   WHERE is_taxable OR component_code = 'BASIC';
  INSERT INTO hr.pay_group_components (group_id, component_id)
  SELECT v_group, c.id FROM hr.pay_components c
   WHERE c.component_code = 'INCOME_TAX'
     AND NOT EXISTS (SELECT 1 FROM hr.pay_group_components gc WHERE gc.group_id = v_group AND gc.component_id = c.id);

  -- Tax tables for 2050.
  INSERT INTO hr.tax_years (fiscal_year) VALUES (2050);
  INSERT INTO hr.tax_slabs (fiscal_year, taxpayer_category, slab_order, slab_width_poisha, rate_bps) VALUES
    (2050, 'general', 1, 35000000, 0),
    (2050, 'general', 2, 10000000, 500),
    (2050, 'general', 3, 40000000, 1000),
    (2050, 'general', 4, NULL,     1500);
  INSERT INTO hr.tax_rules (fiscal_year, exempt_bps, exempt_cap_poisha, rebate_income_bps, rebate_investment_bps,
                            rebate_cap_poisha, min_tax_city_corp_poisha, min_tax_other_city_poisha,
                            min_tax_other_area_poisha)
  VALUES (2050, 3333, 45000000, 300, 1500, 100000000, 500000, 400000, 300000);

  -- Offices, maker, employee.
  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T198-HO', 'T198 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T198-DV', 'T198 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T198-ZN', 'T198 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T198-BR', 'T198 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t198_maker', 'T198 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, res.id, true, p.c, p.e
    FROM hr.resources res
    JOIN (VALUES ('payroll_runs', true, true), ('pay_fixation', true, false), ('income_tax', true, true),
                 ('employee_records', false, false)) AS p (code, c, e) ON p.code = res.resource_code;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t198_maker', 'T198 Maker', '$argon2id$t198') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T198-1', '1981', '2000-01-01', 'ssc', 'male', '2025-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2025-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2025-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t198_scale', 'T198 Pay Scale', '2005-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 6, 5441000, 5441000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_emp, v_grade, 1, 5441000, 'initial', '2025-01-01') RETURNING id INTO v_fix;
  INSERT INTO hr.employee_tax_profiles (employee_id, fiscal_year, taxpayer_category, area,
                                        declared_investment_poisha, other_income_poisha)
  VALUES (v_emp, 2050, 'general', 'city_corp', 10000000, 0);
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;
  PERFORM hr.set_bank_account(v_emp, 'Rajshahi Krishi Unnayan Bank', 'T198 Branch', '1980000000001', NULL, '2025-01-01');

  INSERT INTO hr.pay_cycles (cycle_code, cycle_kind, name_en)
  VALUES ('t198_monthly', 'normal', 'T198 Monthly') RETURNING id INTO v_cycle;
  INSERT INTO hr.pay_calendars (cycle_id, period_key, period_start, period_end, pay_date)
  VALUES (v_cycle, '2050-07', '2050-07-01', '2050-07-31', '2050-07-31') RETURNING id INTO v_cal_jul;
  INSERT INTO hr.pay_calendars (cycle_id, period_key, period_start, period_end, pay_date)
  VALUES (v_cycle, '2050-08', '2050-08-01', '2050-08-31', '2050-08-31') RETURNING id INTO v_cal_aug;
  INSERT INTO hr.pay_calendars (cycle_id, period_key, period_start, period_end, pay_date)
  VALUES (v_cycle, '2051-07', '2051-07-01', '2051-07-31', '2051-07-31') RETURNING id INTO v_cal_51;

  -- July 2050 run.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_runs (payroll_id, calendar_id, office_scope_id)
  VALUES (v_payroll, v_cal_jul, v_div) RETURNING id INTO v_run_jul;
  PERFORM hr.calculate_pay_run(v_run_jul);
  SELECT * INTO v_c FROM hr.tax_computations tc WHERE tc.employee_id = v_emp AND tc.run_id = v_run_jul;
  IF v_c.employee_id IS NULL THEN
    RAISE EXCEPTION 't198_tax_annual failed: no tax computation saved for the July run';
  END IF;
  IF v_c.months_left <> 12 OR v_c.taxable_salary_poisha <> 65292000 OR v_c.exemption_poisha <> 21761824
     OR v_c.taxable_income_poisha <> 43530176 OR v_c.gross_tax_poisha <> 426509 OR v_c.rebate_poisha <> 1305905
     OR v_c.net_tax_poisha <> 500000 OR v_c.deducted_to_date_poisha <> 0 OR v_c.monthly_tds_poisha <> 41700 THEN
    RAISE EXCEPTION 't198_tax_annual failed: July computation months % salary % exemption % taxable % gross % rebate % net % deducted % tds %, expected 12 65292000 21761824 43530176 426509 1305905 500000 0 41700',
      v_c.months_left, v_c.taxable_salary_poisha, v_c.exemption_poisha, v_c.taxable_income_poisha,
      v_c.gross_tax_poisha, v_c.rebate_poisha, v_c.net_tax_poisha, v_c.deducted_to_date_poisha, v_c.monthly_tds_poisha;
  END IF;
  SELECT l.amount_poisha, l.calc_note INTO v_line
    FROM hr.pay_run_lines l
    JOIN hr.pay_run_employees re ON re.id = l.run_employee_id
    JOIN hr.pay_components c ON c.id = l.component_id
   WHERE re.run_id = v_run_jul AND re.employee_id = v_emp AND c.component_code = 'INCOME_TAX';
  IF v_line.amount_poisha IS DISTINCT FROM 41700 THEN
    RAISE EXCEPTION 't198_tax_annual failed: July INCOME_TAX line = %, expected monthly_tds 41700', v_line.amount_poisha;
  END IF;

  -- Direct calls: exemption cap and investment rebate; income below the first slab.
  v_c := hr.compute_annual_tax(v_emp, 2050::smallint, '2050-07-31', 20000000);
  IF v_c.taxable_salary_poisha <> 240000000 OR v_c.exemption_poisha <> 45000000 OR v_c.taxable_income_poisha <> 195000000
     OR v_c.gross_tax_poisha <> 21000000 OR v_c.rebate_poisha <> 1500000 OR v_c.net_tax_poisha <> 19500000
     OR v_c.monthly_tds_poisha <> 1625000 THEN
    RAISE EXCEPTION 't198_tax_annual failed: Tk 2,00,000 a month gives salary % exemption % taxable % gross % rebate % net % tds %, expected 240000000 45000000 195000000 21000000 1500000 19500000 1625000',
      v_c.taxable_salary_poisha, v_c.exemption_poisha, v_c.taxable_income_poisha, v_c.gross_tax_poisha,
      v_c.rebate_poisha, v_c.net_tax_poisha, v_c.monthly_tds_poisha;
  END IF;
  v_c := hr.compute_annual_tax(v_emp, 2050::smallint, '2050-07-31', 100000);
  IF v_c.taxable_income_poisha <> 800040 OR v_c.gross_tax_poisha <> 0 OR v_c.net_tax_poisha <> 0
     OR v_c.monthly_tds_poisha <> 0 THEN
    RAISE EXCEPTION 't198_tax_annual failed: income below the first slab gives taxable % gross % net % tds %, expected 800040 0 0 0 (no minimum tax)',
      v_c.taxable_income_poisha, v_c.gross_tax_poisha, v_c.net_tax_poisha, v_c.monthly_tds_poisha;
  END IF;

  -- Finalise July; August spreads the remainder over 11 months.
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_runs SET status = 'approved' WHERE id = v_run_jul;
  UPDATE hr.pay_runs SET status = 'finalised' WHERE id = v_run_jul;
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_runs (payroll_id, calendar_id, office_scope_id)
  VALUES (v_payroll, v_cal_aug, v_div) RETURNING id INTO v_run_aug;
  PERFORM hr.calculate_pay_run(v_run_aug);
  SELECT * INTO v_c FROM hr.tax_computations tc WHERE tc.employee_id = v_emp AND tc.run_id = v_run_aug;
  IF v_c.months_left IS DISTINCT FROM 11 OR v_c.taxable_salary_poisha IS DISTINCT FROM 65292000
     OR v_c.net_tax_poisha IS DISTINCT FROM 500000 OR v_c.deducted_to_date_poisha IS DISTINCT FROM 41700
     OR v_c.monthly_tds_poisha IS DISTINCT FROM 41700 THEN
    RAISE EXCEPTION 't198_tax_annual failed: August computation months % salary % net % deducted % tds %, expected 11 65292000 500000 41700 41700',
      v_c.months_left, v_c.taxable_salary_poisha, v_c.net_tax_poisha, v_c.deducted_to_date_poisha, v_c.monthly_tds_poisha;
  END IF;

  -- A fiscal year with no rules: INCOME_TAX 0 with a note, the run still calculates.
  INSERT INTO hr.pay_runs (payroll_id, calendar_id, office_scope_id)
  VALUES (v_payroll, v_cal_51, v_div) RETURNING id INTO v_run_51;
  PERFORM hr.calculate_pay_run(v_run_51);
  IF (SELECT status FROM hr.pay_runs WHERE id = v_run_51) <> 'calculated' THEN
    RAISE EXCEPTION 't198_tax_annual failed: the July 2051 run did not calculate';
  END IF;
  SELECT l.amount_poisha, l.calc_note INTO v_line
    FROM hr.pay_run_lines l
    JOIN hr.pay_run_employees re ON re.id = l.run_employee_id
    JOIN hr.pay_components c ON c.id = l.component_id
   WHERE re.run_id = v_run_51 AND re.employee_id = v_emp AND c.component_code = 'INCOME_TAX';
  IF v_line.amount_poisha IS DISTINCT FROM 0 OR coalesce(v_line.calc_note, '') NOT LIKE '%no tax rules%' THEN
    RAISE EXCEPTION 't198_tax_annual failed: FY 2051 INCOME_TAX = % with note [%], expected 0 and a note "no tax rules"',
      v_line.amount_poisha, v_line.calc_note;
  END IF;
  SELECT count(*) INTO v_count FROM hr.tax_computations tc WHERE tc.run_id = v_run_51;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't198_tax_annual failed: % tax computation(s) saved for a year without rules', v_count;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't198_tax_annual failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't198_tax_annual failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t198_tax_annual
