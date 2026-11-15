-- t200_access: officer E at a branch of zone A (with a self-service user) and officer G
-- at a branch of zone B, both on basic 5441000, each with one TA bill.
--   * E's self-service user sees exactly one TA bill (E's own) and none of G's.
--   * A zone user (salary_allowances view, office tree of zone A) sees E's bill and not
--     G's.
--   * Fiscal year 2050 has test tax tables (as in t198); BASIC is taxable and INCOME_TAX
--     is in officers_all. A July 2050 run for both is calculated: E's user sees no
--     v_yearly_tax_certificate row. After a second user finalises it, E's user sees
--     exactly one certificate row - E's own for 2050 - and none for G.
-- Fiscal year 2050 must not exist before the test.
-- Needs the seeds db/seed/021_payroll.sql and db/seed/022_salary_bonus_tax.sql.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't200_access';
SET LOCAL app.enc_key    = 't200-dummy-key-not-a-real-secret';

DO $$
DECLARE
  v_sa       uuid;
  v_maker    uuid;
  v_self     uuid;
  v_zoneu    uuid;
  v_role     uuid;
  v_dist     uuid;
  v_ho       uuid;
  v_div      uuid;
  v_zone_a   uuid;
  v_zone_b   uuid;
  v_br_a     uuid;
  v_br_b     uuid;
  v_scale    uuid;
  v_grade    uuid;
  v_payroll  uuid;
  v_group    uuid;
  v_cycle    uuid;
  v_cal      uuid;
  v_run      uuid;
  v_ee       uuid;
  v_eg       uuid;
  v_id       uuid;
  v_fix      uuid;
  v_from     date;
  v_bill_e   uuid;
  v_bill_g   uuid;
  v_count    integer;
  r          record;
  v_state    text;
  v_msg      text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't200_access failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT id INTO v_payroll FROM hr.payrolls WHERE payroll_code = 'officers';
  SELECT id INTO v_group   FROM hr.pay_groups WHERE group_code = 'officers_all';
  IF v_payroll IS NULL OR v_group IS NULL
     OR NOT EXISTS (SELECT 1 FROM hr.pay_components WHERE component_code = 'INCOME_TAX') THEN
    RAISE EXCEPTION 't200_access failed: payroll or tax seed missing (run migrate.ps1 -Seed)';
  END IF;
  IF EXISTS (SELECT 1 FROM hr.tax_years WHERE fiscal_year = 2050) THEN
    RAISE EXCEPTION 't200_access failed: fiscal year 2050 already exists; the test needs it unused';
  END IF;

  -- Offices: zones A and B with a branch each.
  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T200-HO', 'T200 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T200-DV', 'T200 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T200-ZA', 'T200 Zone A', 'zone', v_div, v_dist) RETURNING id INTO v_zone_a;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T200-ZB', 'T200 Zone B', 'zone', v_div, v_dist) RETURNING id INTO v_zone_b;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T200-BA', 'T200 Branch A', 'branch', v_zone_a, v_dist) RETURNING id INTO v_br_a;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T200-BB', 'T200 Branch B', 'branch', v_zone_b, v_dist) RETURNING id INTO v_br_b;

  -- Tax: 2050 tables, BASIC taxable, INCOME_TAX in officers_all.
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

  -- DA rates for the TA bills.
  UPDATE hr.ta_da_rates SET effective_to = effective_from + 1 WHERE effective_to IS NULL;
  SELECT coalesce(max(effective_to), DATE '2000-01-01') INTO v_from FROM hr.ta_da_rates;
  IF v_from > DATE '2026-10-05' THEN
    RAISE EXCEPTION 't200_access failed: existing DA rates run until %, after the test journeys', v_from;
  END IF;
  INSERT INTO hr.ta_da_rates (grade_from, grade_to, da_per_day_poisha, effective_from)
  VALUES (1, 20, 50000, v_from);

  -- Users: maker (payroll_runs, salary_allowances, pay_fixation, income_tax), zone A
  -- viewer of salary_allowances.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t200_maker', 'T200 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, res.id, true, p.c, p.e
    FROM hr.resources res
    JOIN (VALUES ('payroll_runs', true, true), ('salary_allowances', true, true), ('pay_fixation', true, false),
                 ('income_tax', true, true), ('employee_records', false, false))
         AS p (code, c, e) ON p.code = res.resource_code;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t200_maker', 'T200 Maker', '$argon2id$t200m') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t200_zone', 'T200 Zone viewer') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view)
  SELECT v_role, res.id, true FROM hr.resources res WHERE res.resource_code IN ('salary_allowances', 'employee_records');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t200_zone', 'T200 Zone user', '$argon2id$t200z') RETURNING id INTO v_zoneu;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id)
  VALUES (v_zoneu, v_role, 'office_tree', v_zone_a);

  -- Employees E (zone A) and G (zone B).
  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t200_scale', 'T200 Pay Scale', '2005-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 6, 5441000, 5441000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);
  FOR r IN SELECT * FROM (VALUES ('E', v_br_a, 1), ('G', v_br_b, 2)) AS t (tag, br, n) ORDER BY n LOOP
    PERFORM set_config('app.user_id', v_sa::text, true);
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T200-' || r.tag, '200' || r.n, '2000-01-01', 'ssc', 'male', '2025-01-01', r.br) RETURNING id INTO v_id;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, r.br, d.id, p.id, 'appointment', '2025-01-01'
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '2025-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
    PERFORM hr.set_bank_account(v_id, 'Rajshahi Krishi Unnayan Bank', 'T200 Branch', '200000000000' || r.n, NULL, '2025-01-01');
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
    VALUES (v_id, v_grade, 1, 5441000, 'initial', '2025-01-01') RETURNING id INTO v_fix;
    INSERT INTO hr.employee_tax_profiles (employee_id, fiscal_year, taxpayer_category, area,
                                          declared_investment_poisha, other_income_poisha)
    VALUES (v_id, 2050, 'general', 'city_corp', 10000000, 0);
    PERFORM set_config('app.user_id', v_sa::text, true);
    UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;
    IF r.tag = 'E' THEN v_ee := v_id; ELSE v_eg := v_id; END IF;
  END LOOP;

  -- E's self-service user.
  INSERT INTO hr.app_users (username, display_name, password_hash, employee_id)
  VALUES ('t200_self', 'T200 Employee E', '$argon2id$t200s', v_ee) RETURNING id INTO v_self;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind)
  SELECT v_self, ro.id, 'own_record' FROM hr.roles ro WHERE ro.role_code = 'employee_self_service';

  -- TA bills: E drafts own; the maker drafts G's.
  PERFORM set_config('app.user_id', v_self::text, true);
  INSERT INTO hr.ta_bills (employee_id, purpose) VALUES (v_ee, 'T200 E visit') RETURNING id INTO v_bill_e;
  INSERT INTO hr.ta_bill_lines (bill_id, journey_date, from_place, to_place, travel_mode, fare_poisha)
  VALUES (v_bill_e, '2026-10-05', 'Rajshahi', 'Natore', 'bus', 20000);
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.ta_bills (employee_id, purpose) VALUES (v_eg, 'T200 G visit') RETURNING id INTO v_bill_g;
  INSERT INTO hr.ta_bill_lines (bill_id, journey_date, from_place, to_place, travel_mode, fare_poisha)
  VALUES (v_bill_g, '2026-10-05', 'Rangpur', 'Dinajpur', 'bus', 30000);

  -- Self-service: own bill only.
  PERFORM set_config('app.user_id', v_self::text, true);
  SELECT count(*) INTO v_count FROM hr.ta_bills WHERE id IN (v_bill_e, v_bill_g);
  IF v_count <> 1 OR NOT EXISTS (SELECT 1 FROM hr.ta_bills WHERE id = v_bill_e) THEN
    RAISE EXCEPTION 't200_access failed: the employee sees % of the two bills, expected only their own', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.ta_bill_lines l WHERE l.bill_id = v_bill_g;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't200_access failed: the employee sees % line(s) of another employee''s bill', v_count;
  END IF;

  -- Zone A user: zone A bills only.
  PERFORM set_config('app.user_id', v_zoneu::text, true);
  IF NOT EXISTS (SELECT 1 FROM hr.ta_bills WHERE id = v_bill_e) THEN
    RAISE EXCEPTION 't200_access failed: the zone A user does not see the zone A bill';
  END IF;
  IF EXISTS (SELECT 1 FROM hr.ta_bills WHERE id = v_bill_g) THEN
    RAISE EXCEPTION 't200_access failed: the zone A user sees the zone B bill';
  END IF;

  -- July 2050 run, calculated: no certificate for the employee yet.
  PERFORM set_config('app.user_id', v_sa::text, true);
  INSERT INTO hr.pay_cycles (cycle_code, cycle_kind, name_en)
  VALUES ('t200_monthly', 'normal', 'T200 Monthly') RETURNING id INTO v_cycle;
  INSERT INTO hr.pay_calendars (cycle_id, period_key, period_start, period_end, pay_date)
  VALUES (v_cycle, '2050-07', '2050-07-01', '2050-07-31', '2050-07-31') RETURNING id INTO v_cal;
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_runs (payroll_id, calendar_id, office_scope_id)
  VALUES (v_payroll, v_cal, v_div) RETURNING id INTO v_run;
  PERFORM hr.calculate_pay_run(v_run);
  PERFORM set_config('app.user_id', v_self::text, true);
  SELECT count(*) INTO v_count FROM hr.v_yearly_tax_certificate c WHERE c.fiscal_year = 2050;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't200_access failed: the employee sees % certificate row(s) before finalisation', v_count;
  END IF;

  -- Finalised: own certificate only.
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_runs SET status = 'approved' WHERE id = v_run;
  UPDATE hr.pay_runs SET status = 'finalised' WHERE id = v_run;
  PERFORM set_config('app.user_id', v_self::text, true);
  SELECT count(*) INTO v_count FROM hr.v_yearly_tax_certificate c WHERE c.fiscal_year = 2050 AND c.employee_id = v_ee;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't200_access failed: the employee sees % own certificate row(s) after finalisation, expected 1', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.v_yearly_tax_certificate c WHERE c.employee_id <> v_ee;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't200_access failed: the employee sees % certificate row(s) of other employees', v_count;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't200_access failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't200_access failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t200_access
