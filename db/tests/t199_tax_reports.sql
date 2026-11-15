-- t199_tax_reports: fiscal year 2050 with the same test tables as t198 (slabs general
-- 3,50,000 @ 0 / 1,00,000 @ 5% / 4,00,000 @ 10% / rest @ 15%; exempt 3333 bps cap
-- 45000000; rebate 300 / 1500 bps cap 100000000; minimum tax city_corp 500000). Only
-- BASIC is taxable; INCOME_TAX is in officers_all. Officers E and F (basic 5441000,
-- profile general / city_corp, investment 10000000) each have finalised July and August
-- 2050 runs with INCOME_TAX 41700 each month.
--   * v_yearly_tax_certificate for E: total_tax_deducted_poisha 83400, equal to the sum
--     of the 2 month-wise amounts in monthly_deductions.
--   * F's other income is then raised to 200000000 (Tk 20,00,000). close_tax_year(2050)
--     recomputes from actual lines (2 x 5441000 = 10882000 taxable salary):
--       E: taxable_income 7255029, below the first slab -> net 0, deducted 83400,
--          difference -83400 -> an approved 'income_tax' payable of 83400, pay_via payroll;
--       F: taxable_income 210882000 - 3626971 = 207255029, gross_tax 22838254,
--          rebate 1500000, net 21338254, deducted 83400, difference 21254854 -> an
--          approved 'income_tax_claim' receivable of 21254854.
--   * The tax year is 'closed' and changing a 2050 slab fails with 23514 mentioning
--     'closed'.
-- Fiscal year 2050 must not exist before the test.
-- Needs the seeds db/seed/021_payroll.sql and db/seed/022_salary_bonus_tax.sql.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't199_tax_reports';
SET LOCAL app.enc_key    = 't199-dummy-key-not-a-real-secret';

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
  v_group    uuid;
  v_cycle    uuid;
  v_cal      uuid;
  v_run      uuid;
  v_ee       uuid;
  v_ef       uuid;
  v_id       uuid;
  v_fix      uuid;
  v_cert     record;
  v_close    record;
  v_sum      bigint;
  v_n        integer;
  v_count    integer;
  v_amount   bigint;
  v_status   text;
  r          record;
  v_state    text;
  v_msg      text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't199_tax_reports failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT id INTO v_payroll FROM hr.payrolls WHERE payroll_code = 'officers';
  SELECT id INTO v_group   FROM hr.pay_groups WHERE group_code = 'officers_all';
  IF v_payroll IS NULL OR v_group IS NULL
     OR NOT EXISTS (SELECT 1 FROM hr.pay_components WHERE component_code = 'INCOME_TAX') THEN
    RAISE EXCEPTION 't199_tax_reports failed: payroll or tax seed missing (run migrate.ps1 -Seed)';
  END IF;
  IF EXISTS (SELECT 1 FROM hr.tax_years WHERE fiscal_year = 2050) THEN
    RAISE EXCEPTION 't199_tax_reports failed: fiscal year 2050 already exists; the test needs it unused';
  END IF;

  UPDATE hr.pay_components SET is_taxable = (component_code = 'BASIC')
   WHERE is_taxable OR component_code = 'BASIC';
  INSERT INTO hr.pay_group_components (group_id, component_id)
  SELECT v_group, c.id FROM hr.pay_components c
   WHERE c.component_code = 'INCOME_TAX'
     AND NOT EXISTS (SELECT 1 FROM hr.pay_group_components gc WHERE gc.group_id = v_group AND gc.component_id = c.id);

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

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T199-HO', 'T199 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T199-DV', 'T199 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T199-ZN', 'T199 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T199-BR', 'T199 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t199_maker', 'T199 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, res.id, true, p.c, p.e
    FROM hr.resources res
    JOIN (VALUES ('payroll_runs', true, true), ('pay_fixation', true, false), ('income_tax', true, true),
                 ('employee_records', false, false)) AS p (code, c, e) ON p.code = res.resource_code;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t199_maker', 'T199 Maker', '$argon2id$t199') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t199_scale', 'T199 Pay Scale', '2005-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 6, 5441000, 5441000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);

  FOR r IN SELECT * FROM (VALUES ('E', 1), ('F', 2)) AS t (tag, n) ORDER BY n LOOP
    PERFORM set_config('app.user_id', v_sa::text, true);
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T199-' || r.tag, '199' || r.n, '2000-01-01', 'ssc', 'male', '2025-01-01', v_branch) RETURNING id INTO v_id;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, v_branch, d.id, p.id, 'appointment', '2025-01-01'
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '2025-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
    PERFORM hr.set_bank_account(v_id, 'Rajshahi Krishi Unnayan Bank', 'T199 Branch', '199000000000' || r.n, NULL, '2025-01-01');
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
    VALUES (v_id, v_grade, 1, 5441000, 'initial', '2025-01-01') RETURNING id INTO v_fix;
    INSERT INTO hr.employee_tax_profiles (employee_id, fiscal_year, taxpayer_category, area,
                                          declared_investment_poisha, other_income_poisha)
    VALUES (v_id, 2050, 'general', 'city_corp', 10000000, 0);
    PERFORM set_config('app.user_id', v_sa::text, true);
    UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;
    IF r.tag = 'E' THEN v_ee := v_id; ELSE v_ef := v_id; END IF;
  END LOOP;

  -- July and August 2050 runs, each calculated by the maker and finalised by superadmin.
  INSERT INTO hr.pay_cycles (cycle_code, cycle_kind, name_en)
  VALUES ('t199_monthly', 'normal', 'T199 Monthly') RETURNING id INTO v_cycle;
  FOR r IN SELECT * FROM (VALUES ('2050-07', DATE '2050-07-01', DATE '2050-07-31', 1),
                                 ('2050-08', DATE '2050-08-01', DATE '2050-08-31', 2)) AS t (k, s, e, n)
           ORDER BY n
  LOOP
    PERFORM set_config('app.user_id', v_sa::text, true);
    INSERT INTO hr.pay_calendars (cycle_id, period_key, period_start, period_end, pay_date)
    VALUES (v_cycle, r.k, r.s, r.e, r.e) RETURNING id INTO v_cal;
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.pay_runs (payroll_id, calendar_id, office_scope_id)
    VALUES (v_payroll, v_cal, v_div) RETURNING id INTO v_run;
    PERFORM hr.calculate_pay_run(v_run);
    SELECT count(*) INTO v_count
      FROM hr.pay_run_lines l
      JOIN hr.pay_run_employees re ON re.id = l.run_employee_id
      JOIN hr.pay_components c ON c.id = l.component_id
     WHERE re.run_id = v_run AND c.component_code = 'INCOME_TAX' AND l.amount_poisha = 41700;
    IF v_count <> 2 THEN
      RAISE EXCEPTION 't199_tax_reports failed: % run has % INCOME_TAX lines of 41700, expected 2', r.k, v_count;
    END IF;
    PERFORM set_config('app.user_id', v_sa::text, true);
    UPDATE hr.pay_runs SET status = 'approved' WHERE id = v_run;
    UPDATE hr.pay_runs SET status = 'finalised' WHERE id = v_run;
  END LOOP;

  -- Yearly certificate: total = sum of month-wise deductions.
  SELECT * INTO v_cert FROM hr.v_yearly_tax_certificate c WHERE c.employee_id = v_ee AND c.fiscal_year = 2050;
  IF v_cert.employee_id IS NULL THEN
    RAISE EXCEPTION 't199_tax_reports failed: no yearly tax certificate row for E in 2050';
  END IF;
  SELECT coalesce(sum((m ->> 'amount_poisha')::bigint), 0), count(*) INTO v_sum, v_n
    FROM jsonb_array_elements(v_cert.monthly_deductions) AS m;
  IF v_cert.total_tax_deducted_poisha IS DISTINCT FROM 83400 OR v_sum <> 83400 OR v_n <> 2 THEN
    RAISE EXCEPTION 't199_tax_reports failed: certificate total % with % month(s) summing to %, expected 83400 from 2 months',
      v_cert.total_tax_deducted_poisha, v_n, v_sum;
  END IF;

  -- F has more income than declared; close the year.
  UPDATE hr.employee_tax_profiles SET other_income_poisha = 200000000 WHERE employee_id = v_ef AND fiscal_year = 2050;
  v_n := 0;
  FOR v_close IN SELECT * FROM hr.close_tax_year(2050::smallint) LOOP
    IF v_close.employee_id IN (v_ee, v_ef) THEN v_n := v_n + 1; END IF;
    IF v_close.employee_id = v_ee
       AND (v_close.net_tax <> 0 OR v_close.deducted <> 83400 OR v_close.difference <> -83400) THEN
      RAISE EXCEPTION 't199_tax_reports failed: close for E net % deducted % difference %, expected 0 83400 -83400',
        v_close.net_tax, v_close.deducted, v_close.difference;
    ELSIF v_close.employee_id = v_ef
       AND (v_close.net_tax <> 21338254 OR v_close.deducted <> 83400 OR v_close.difference <> 21254854) THEN
      RAISE EXCEPTION 't199_tax_reports failed: close for F net % deducted % difference %, expected 21338254 83400 21254854',
        v_close.net_tax, v_close.deducted, v_close.difference;
    END IF;
  END LOOP;
  IF v_n <> 2 THEN
    RAISE EXCEPTION 't199_tax_reports failed: close_tax_year returned % of the 2 test employees', v_n;
  END IF;

  -- Over-deduction -> payable; under-deduction -> receivable.
  SELECT count(*), max(amount_poisha) INTO v_count, v_amount FROM hr.employee_payables
   WHERE employee_id = v_ee AND payable_kind = 'income_tax' AND pay_via = 'payroll' AND status = 'approved';
  IF v_count <> 1 OR v_amount <> 83400 THEN
    RAISE EXCEPTION 't199_tax_reports failed: E has % approved income_tax payable(s) of %, expected one of 83400',
      v_count, v_amount;
  END IF;
  SELECT count(*), max(amount_poisha) INTO v_count, v_amount FROM hr.employee_receivables
   WHERE employee_id = v_ef AND receivable_kind = 'income_tax_claim' AND status = 'approved';
  IF v_count <> 1 OR v_amount <> 21254854 THEN
    RAISE EXCEPTION 't199_tax_reports failed: F has % approved income_tax_claim receivable(s) of %, expected one of 21254854',
      v_count, v_amount;
  END IF;
  SELECT count(*) INTO v_count FROM hr.employee_receivables WHERE employee_id = v_ee;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't199_tax_reports failed: the over-deducted E also got a receivable';
  END IF;

  -- The closed year's slabs cannot change.
  SELECT status INTO v_status FROM hr.tax_years WHERE fiscal_year = 2050;
  IF v_status <> 'closed' THEN
    RAISE EXCEPTION 't199_tax_reports failed: tax year 2050 is %, expected closed', v_status;
  END IF;
  v_state := NULL;
  BEGIN
    UPDATE hr.tax_slabs SET rate_bps = 600 WHERE fiscal_year = 2050 AND taxpayer_category = 'general' AND slab_order = 2;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't199_tax_reports failed: a slab of the closed year 2050 was changed';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%closed%' THEN
    RAISE EXCEPTION 't199_tax_reports failed: changing a closed year''s slab expected 23514 "closed", got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't199_tax_reports failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't199_tax_reports failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t199_tax_reports
