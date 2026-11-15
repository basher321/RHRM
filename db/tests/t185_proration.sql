-- t185_proration: three officers on basic 5441000 in one November 2026 run (30 days):
--   J joins on 2026-11-16 (posting, status and fixation from that day): 15 days in
--     service -> paid_days_x100 1500, BASIC 5441000 x 15/30 = 2720500;
--   L has 3 days of approved leave without pay (2026-11-03 .. 2026-11-05):
--     v_monthly_unpaid_leave shows 300 for 2026-11 -> paid_days_x100 2700,
--     BASIC 5441000 x 27/30 = 4896900;
--   S is under an issued suspension from 2026-10-01 at the default 5000 bps:
--     paid_days_x100 3000, BASIC 5441000 x 5000/10000 = 2720500.
-- Needs the seed db/seed/021_payroll.sql.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't185_proration';
SET LOCAL app.enc_key    = 't185-dummy-key-not-a-real-secret';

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
  v_scale   uuid;
  v_grade   uuid;
  v_payroll uuid;
  v_cycle   uuid;
  v_cal     uuid;
  v_run     uuid;
  v_ej      uuid;
  v_el      uuid;
  v_es      uuid;
  v_id      uuid;
  v_app     uuid;
  v_sus     uuid;
  v_n       integer;
  v_unpaid  integer;
  v_paid    integer;
  v_basic   bigint;
  r         record;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't185_proration failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT id INTO v_payroll FROM hr.payrolls WHERE payroll_code = 'officers';
  IF v_payroll IS NULL THEN
    RAISE EXCEPTION 't185_proration failed: payroll seed missing (run migrate.ps1 -Seed)';
  END IF;

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T185-HO', 'T185 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T185-DV', 'T185 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T185-ZN', 'T185 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T185-BR', 'T185 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- Maker: payroll_runs view/create/edit, pay_fixation, leave and disciplinary_cases
  -- view/create, employee view.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t185_maker', 'T185 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, res.id, true, p.c, p.e
    FROM hr.resources res
    JOIN (VALUES ('payroll_runs', true, true), ('pay_fixation', true, false), ('leave', true, false),
                 ('disciplinary_cases', true, false), ('employee_records', false, false))
         AS p (code, c, e) ON p.code = res.resource_code;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t185_maker', 'T185 Maker', '$argon2id$t185') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t185_scale', 'T185 Pay Scale', '2005-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 6, 5441000, 5441000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);

  -- Employees J (joins 2026-11-16), L and S (since 2010).
  FOR r IN SELECT * FROM (VALUES ('J', DATE '1995-01-01', DATE '2026-11-16', 1),
                                 ('L', DATE '1980-01-01', DATE '2010-01-01', 2),
                                 ('S', DATE '1980-01-01', DATE '2010-01-01', 3)) AS t (tag, dob, joined, n)
           ORDER BY n
  LOOP
    PERFORM set_config('app.user_id', v_sa::text, true);
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T185-' || r.tag, '185' || r.n, r.dob, 'ssc', 'male', r.joined, v_branch) RETURNING id INTO v_id;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, v_branch, d.id, p.id, 'appointment', r.joined
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, r.joined FROM hr.employment_statuses s WHERE s.status_code = 'employed';
    PERFORM hr.set_bank_account(v_id, 'Rajshahi Krishi Unnayan Bank', 'T185 Branch', '185000000000' || r.n, NULL, r.joined);
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
    VALUES (v_id, v_grade, 1, 5441000, 'initial', r.joined) RETURNING id INTO v_app;
    PERFORM set_config('app.user_id', v_sa::text, true);
    UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_app;
    CASE r.tag WHEN 'J' THEN v_ej := v_id; WHEN 'L' THEN v_el := v_id; ELSE v_es := v_id; END CASE;
  END LOOP;

  -- L: 3 days of leave without pay, submitted by the maker, approved by superadmin.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.leave_applications (employee_id, leave_type_id, from_date, to_date, reason)
  SELECT v_el, t.id, '2026-11-03', '2026-11-05', 'T185 leave without pay'
    FROM hr.leave_types t WHERE t.leave_code = 'without_pay'
  RETURNING id INTO v_app;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.leave_applications SET status = 'approved' WHERE id = v_app;
  SELECT u.unpaid_days_x100 INTO v_unpaid FROM hr.v_monthly_unpaid_leave u
   WHERE u.employee_id = v_el AND u.year = 2026 AND u.month = 11;
  IF v_unpaid IS DISTINCT FROM 300 THEN
    RAISE EXCEPTION 't185_proration failed: v_monthly_unpaid_leave shows % for L, expected 300', v_unpaid;
  END IF;

  -- S: suspension from 2026-10-01 (default subsistence 5000 bps), issued by a second user.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.suspensions (order_date, employee_id, reason, effective_from)
  VALUES ('2026-10-01', v_es, 'T185 pending inquiry', '2026-10-01') RETURNING id INTO v_sus;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.suspensions SET status = 'issued' WHERE id = v_sus;

  -- The run.
  INSERT INTO hr.pay_cycles (cycle_code, cycle_kind, name_en)
  VALUES ('t185_monthly', 'normal', 'T185 Monthly') RETURNING id INTO v_cycle;
  INSERT INTO hr.pay_calendars (cycle_id, period_key, period_start, period_end, pay_date)
  VALUES (v_cycle, '2026-11', '2026-11-01', '2026-11-30', '2026-11-30') RETURNING id INTO v_cal;
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_runs (payroll_id, calendar_id, office_scope_id)
  VALUES (v_payroll, v_cal, v_div) RETURNING id INTO v_run;
  v_n := hr.calculate_pay_run(v_run);
  IF v_n <> 3 THEN
    RAISE EXCEPTION 't185_proration failed: calculate_pay_run processed % employees, expected 3', v_n;
  END IF;

  FOR r IN SELECT * FROM (VALUES (v_ej, 'J joiner',    1500, 2720500::bigint),
                                 (v_el, 'L 3 LWP',     2700, 4896900),
                                 (v_es, 'S suspended', 3000, 2720500)) AS t (emp, label, paid, basic)
  LOOP
    v_paid := NULL;
    v_basic := NULL;
    SELECT re.paid_days_x100, l.amount_poisha INTO v_paid, v_basic
      FROM hr.pay_run_employees re
      JOIN hr.pay_run_lines l ON l.run_employee_id = re.id
      JOIN hr.pay_components c ON c.id = l.component_id AND c.component_code = 'BASIC'
     WHERE re.run_id = v_run AND re.employee_id = r.emp;
    IF v_paid IS DISTINCT FROM r.paid OR v_basic IS DISTINCT FROM r.basic THEN
      RAISE EXCEPTION 't185_proration failed: % has paid_days_x100 % and BASIC %, expected % and %',
        r.label, v_paid, v_basic, r.paid, r.basic;
    END IF;
  END LOOP;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't185_proration failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't185_proration failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t185_proration
