-- t190_scale_access: 5,000 generated officers across 50 test branches (5 zones x 10
-- branches, 1,000 employees per zone), each with an issued fixation (basic 5441000)
-- and a bank account. Four test components are added to officers_all, so the group has
-- 16 components (12 seeded, including the step 22 LUNCH_SUBSIDY, + 4):
--   T190_C1 earning   fixed 10000                              order 20
--   T190_C2 earning   percent_of BASIC at 1000 bps             order 30
--   T190_C3 earning   formula 'ROUND(HOUSE_RENT / 10, 1)'      order 40
--   T190_C4 deduction formula 'MIN(BASIC / 100, 5000)'         order 55
-- hr.calculate_pay_run for the test division processes 5,000 employees in under 60 s,
-- and hr.v_payslip for one employee returns in under 100 ms (both timings printed).
-- Access: a self-service user linked to employee T190-00001 sees no v_payslip row and no
-- run employee row of the run while it is calculated, and sees only their own payslip
-- rows after a second user finalises it; a zone user (payroll_runs view, office tree of
-- zone 1) sees exactly the 1,000 run employees of zone 1 and none outside it.
-- Needs the seed db/seed/021_payroll.sql.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't190_scale_access';
SET LOCAL app.enc_key    = 't190-dummy-key-not-a-real-secret';

DO $$
DECLARE
  v_sa       uuid;
  v_maker    uuid;
  v_selfu    uuid;
  v_zoneu    uuid;
  v_role     uuid;
  v_dist     uuid;
  v_ho       uuid;
  v_div      uuid;
  v_zone     uuid;
  v_zone1    uuid;
  v_branches uuid[] := '{}';
  v_id       uuid;
  v_officer  uuid;
  v_post     uuid;
  v_employed uuid;
  v_scale    uuid;
  v_grade    uuid;
  v_payroll  uuid;
  v_group    uuid;
  v_cycle    uuid;
  v_cal      uuid;
  v_run      uuid;
  v_self_emp uuid;
  v_t0       timestamptz;
  v_ms       numeric;
  v_n        integer;
  v_count    integer;
  z          integer;
  b          integer;
  v_state    text;
  v_msg      text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't190_scale_access failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT id INTO v_payroll FROM hr.payrolls WHERE payroll_code = 'officers';
  SELECT id INTO v_group   FROM hr.pay_groups WHERE group_code = 'officers_all';
  IF v_payroll IS NULL OR v_group IS NULL THEN
    RAISE EXCEPTION 't190_scale_access failed: payroll seed missing (run migrate.ps1 -Seed)';
  END IF;

  -- Offices: a division, 5 zones, 10 branches each.
  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T190-HO', 'T190 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T190-DV', 'T190 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  FOR z IN 1..5 LOOP
    INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
    VALUES ('T190-Z' || z, 'T190 Zone ' || z, 'zone', v_div, v_dist) RETURNING id INTO v_zone;
    IF z = 1 THEN v_zone1 := v_zone; END IF;
    FOR b IN 1..10 LOOP
      INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
      VALUES ('T190-Z' || z || '-B' || b, 'T190 Branch ' || z || '-' || b, 'branch', v_zone, v_dist)
      RETURNING id INTO v_id;
      v_branches := v_branches || v_id;
    END LOOP;
  END LOOP;

  -- Users: maker (payroll_runs view/create/edit, pay_fixation view/create), a zone-1
  -- payroll viewer.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t190_maker', 'T190 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, res.id, true, p.c, p.e
    FROM hr.resources res
    JOIN (VALUES ('payroll_runs', true, true), ('pay_fixation', true, false), ('employee_records', false, false))
         AS p (code, c, e) ON p.code = res.resource_code;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t190_maker', 'T190 Maker', '$argon2id$t190m') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t190_zone', 'T190 Zone payroll viewer') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view)
  SELECT v_role, res.id, true FROM hr.resources res WHERE res.resource_code IN ('payroll_runs', 'employee_records');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t190_zone', 'T190 Zone user', '$argon2id$t190z') RETURNING id INTO v_zoneu;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id)
  VALUES (v_zoneu, v_role, 'office_tree', v_zone1);

  -- 5,000 officers (joined at 22-26), postings, status.
  SELECT id INTO v_officer  FROM hr.designations WHERE desig_code = 'officer';
  SELECT id INTO v_post     FROM hr.posts WHERE post_code = 'second_officer';
  SELECT id INTO v_employed FROM hr.employment_statuses WHERE status_code = 'employed';
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  SELECT 'T190-' || lpad(g::text, 5, '0'), '1900',
         make_date(1975 + (g % 20), 1 + (g % 12), 1 + (g % 28)), 'ssc',
         CASE WHEN g % 3 = 0 THEN 'female' ELSE 'male' END,
         make_date(1975 + (g % 20) + 22 + (g % 5), 1 + (g % 12), 1 + (g % 28)),
         v_branches[1 + (g % 50)]
    FROM generate_series(1, 5000) AS g;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT e.id, e.appointed_office_id, v_officer, v_post, 'appointment', e.joining_date
    FROM hr.employees e WHERE e.employee_no LIKE 'T190-%';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT e.id, v_employed, e.joining_date FROM hr.employees e WHERE e.employee_no LIKE 'T190-%';

  -- Pay: one test scale step of 5441000; fixations by the maker, issued by superadmin.
  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t190_scale', 'T190 Pay Scale', '1990-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 6, 5441000, 5441000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  SELECT e.id, v_grade, 1, 5441000, 'initial', e.joining_date
    FROM hr.employees e WHERE e.employee_no LIKE 'T190-%';
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations f SET status = 'issued'
    FROM hr.employees e WHERE e.id = f.employee_id AND e.employee_no LIKE 'T190-%' AND f.status = 'draft';
  PERFORM hr.set_bank_account(e.id, 'Rajshahi Krishi Unnayan Bank', NULL,
                              '190' || lpad(right(e.employee_no, 5), 10, '0'), NULL, e.joining_date)
     FROM hr.employees e WHERE e.employee_no LIKE 'T190-%';

  -- Self-service user linked to T190-00001 (a zone 1 branch).
  SELECT id INTO v_self_emp FROM hr.employees WHERE employee_no = 'T190-00001';
  INSERT INTO hr.app_users (username, display_name, password_hash, employee_id)
  VALUES ('t190_self', 'T190 Employee', '$argon2id$t190s', v_self_emp) RETURNING id INTO v_selfu;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind)
  SELECT v_selfu, ro.id, 'own_record' FROM hr.roles ro WHERE ro.role_code = 'employee_self_service';

  -- Four test components: officers_all then has 16.
  INSERT INTO hr.pay_components (component_code, name_en, component_kind) VALUES
    ('T190_C1', 'T190 Fixed', 'earning'), ('T190_C2', 'T190 Percent', 'earning'),
    ('T190_C3', 'T190 Formula', 'earning'), ('T190_C4', 'T190 Deduction', 'deduction');
  INSERT INTO hr.pay_component_versions (component_id, effective_from, calc_type, fixed_poisha, rate_bps,
                                         base_component_code, formula, processing_order, proration)
  SELECT c.id, '2000-01-01', v.calc, v.fixed, v.rate, v.base, v.formula, v.ord, v.pror
    FROM hr.pay_components c
    JOIN (VALUES ('T190_C1', 'fixed',      10000::bigint, NULL::integer, NULL::text, NULL::text,                  20::smallint, 'paid_days'),
                 ('T190_C2', 'percent_of', NULL,          1000,          'BASIC',    NULL,                        30,           'none'),
                 ('T190_C3', 'formula',    NULL,          NULL,          NULL,       'ROUND(HOUSE_RENT / 10, 1)', 40,           'none'),
                 ('T190_C4', 'formula',    NULL,          NULL,          NULL,       'MIN(BASIC / 100, 5000)',    55,           'none'))
         AS v (code, calc, fixed, rate, base, formula, ord, pror) ON v.code = c.component_code;
  INSERT INTO hr.pay_group_components (group_id, component_id)
  SELECT v_group, c.id FROM hr.pay_components c WHERE c.component_code IN ('T190_C1', 'T190_C2', 'T190_C3', 'T190_C4');
  SELECT count(*) INTO v_count
    FROM hr.pay_group_components gc JOIN hr.pay_components c ON c.id = gc.component_id AND c.is_active
   WHERE gc.group_id = v_group;
  IF v_count <> 16 THEN
    RAISE EXCEPTION 't190_scale_access failed: officers_all has % active components, expected 16', v_count;
  END IF;

  INSERT INTO hr.pay_cycles (cycle_code, cycle_kind, name_en)
  VALUES ('t190_monthly', 'normal', 'T190 Monthly') RETURNING id INTO v_cycle;
  INSERT INTO hr.pay_calendars (cycle_id, period_key, period_start, period_end, pay_date)
  VALUES (v_cycle, '2026-11', '2026-11-01', '2026-11-30', '2026-11-30') RETURNING id INTO v_cal;

  -- Timed calculation.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_runs (payroll_id, calendar_id, office_scope_id)
  VALUES (v_payroll, v_cal, v_div) RETURNING id INTO v_run;
  v_t0 := clock_timestamp();
  v_n  := hr.calculate_pay_run(v_run);
  v_ms := round(extract(epoch FROM (clock_timestamp() - v_t0)) * 1000, 1);
  RAISE NOTICE 't190_scale_access: calculate_pay_run for % employees with 16 components took % ms', v_n, v_ms;
  IF v_n <> 5000 THEN
    RAISE EXCEPTION 't190_scale_access failed: calculate_pay_run processed % employees, expected 5000', v_n;
  END IF;
  IF v_ms >= 60000 THEN
    RAISE EXCEPTION 't190_scale_access failed: calculate_pay_run took % ms, limit 60000 ms', v_ms;
  END IF;

  -- Self-service user before finalisation: nothing.
  PERFORM set_config('app.user_id', v_selfu::text, true);
  SELECT count(*) INTO v_count FROM hr.v_payslip p WHERE p.run_id = v_run;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't190_scale_access failed: the employee sees % payslip row(s) before finalisation', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.pay_run_employees re WHERE re.run_id = v_run;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't190_scale_access failed: the employee sees % run employee row(s) before finalisation', v_count;
  END IF;

  -- Finalise (a second user).
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_runs SET status = 'approved' WHERE id = v_run;
  UPDATE hr.pay_runs SET status = 'finalised' WHERE id = v_run;

  -- Timed payslip for one employee.
  v_t0 := clock_timestamp();
  SELECT count(*) INTO v_count FROM hr.v_payslip p WHERE p.employee_id = v_self_emp AND p.run_id = v_run;
  v_ms := round(extract(epoch FROM (clock_timestamp() - v_t0)) * 1000, 1);
  RAISE NOTICE 't190_scale_access: v_payslip for one employee took % ms (% rows)', v_ms, v_count;
  IF v_count = 0 THEN
    RAISE EXCEPTION 't190_scale_access failed: v_payslip returned no rows for T190-00001';
  END IF;
  IF v_ms >= 100 THEN
    RAISE EXCEPTION 't190_scale_access failed: v_payslip for one employee took % ms, limit 100 ms', v_ms;
  END IF;

  -- Self-service user after finalisation: own payslip only.
  PERFORM set_config('app.user_id', v_selfu::text, true);
  SELECT count(*) INTO v_count FROM hr.v_payslip p WHERE p.run_id = v_run;
  IF v_count = 0 THEN
    RAISE EXCEPTION 't190_scale_access failed: the employee sees no payslip rows after finalisation';
  END IF;
  SELECT count(*) INTO v_count FROM hr.v_payslip p WHERE p.run_id = v_run AND p.employee_id <> v_self_emp;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't190_scale_access failed: the employee sees % payslip row(s) of other employees', v_count;
  END IF;

  -- Zone user: the 1,000 run employees of zone 1 only.
  PERFORM set_config('app.user_id', v_zoneu::text, true);
  SELECT count(*) INTO v_count FROM hr.pay_run_employees re WHERE re.run_id = v_run;
  IF v_count <> 1000 THEN
    RAISE EXCEPTION 't190_scale_access failed: the zone user sees % run employees, expected 1000', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.pay_run_employees re
   WHERE re.run_id = v_run AND re.office_id NOT IN (SELECT hr.office_descendants(v_zone1));
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't190_scale_access failed: the zone user sees % run employee(s) outside zone 1', v_count;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't190_scale_access failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't190_scale_access failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t190_scale_access
