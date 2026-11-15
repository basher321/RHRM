-- t164_pension_calc: last basic Tk 69,850 (6985000 poisha, a test scale with one step),
-- 31 years of service, the test's own 25+ slab at 9000 bps:
--   gross    = round_half_up(6985000 x 9000 / 10000) = 6286500
--   commuted = round_half_up(6286500 x 5000 / 10000) = 3143250
--   gratuity = 3143250 x 230                         = 722947500
--   monthly  = 6286500 - 3143250                     = 3143250
--   medical allowance = 250000; no deductions, so gratuity_net = 722947500;
--   pension_effective_from = the separation date 2026-07-01.
-- Needs step 17 (hr.observation_persons is read when a case is calculated).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't164_pension_calc';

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
  v_sep     uuid;
  v_case    uuid;
  v_from    date;
  v_row     hr.retirement_cases%ROWTYPE;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't164_pension_calc failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T164-HO', 'T164 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T164-DV', 'T164 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T164-ZN', 'T164 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T164-BR', 'T164 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- The test's own slab: close the existing open slabs, then 25+ years at 9000 bps.
  UPDATE hr.pension_service_slabs SET effective_to = effective_from + 1 WHERE effective_to IS NULL;
  SELECT coalesce(max(effective_to), DATE '2000-01-01') INTO v_from FROM hr.pension_service_slabs;
  INSERT INTO hr.pension_service_slabs (min_years, max_years, gross_pension_bps, is_provisional, effective_from)
  VALUES (25, NULL, 9000, false, v_from);

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t164_maker', 'T164 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, r2.id, true, r2.resource_code <> 'employee_records', r2.resource_code = 'superannuation'
    FROM hr.resources r2
   WHERE r2.resource_code IN ('employee_records', 'superannuation', 'service_events', 'pay_fixation');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t164_maker', 'T164 Maker', '$argon2id$t164') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T164-1', '1641', '1975-01-01', 'ssc', 'male', '1995-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '1995-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '1995-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  -- Basic Tk 69,850.
  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t164_scale', 'T164 Pay Scale', '2020-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 1, 6985000, 6985000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_emp, v_grade, 1, 6985000, 'initial', '2020-01-01') RETURNING id INTO v_fix;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;

  -- Separation from 2026-07-01 (service to 2026-06-30: 31 years 6 months).
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.separations (order_date, employee_id, separation_kind, effective_date, reason)
  VALUES ('2026-06-15', v_emp, 'resigned', '2026-07-01', 'T164 separation') RETURNING id INTO v_sep;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.separations SET status = 'issued' WHERE id = v_sep;

  PERFORM set_config('app.user_id', v_maker::text, true);
  v_case := hr.propose_retirement_case(v_emp, 'retirement', v_branch);
  SELECT * INTO v_row FROM hr.retirement_cases WHERE id = v_case;
  IF v_row.last_basic_poisha <> 6985000 OR v_row.gross_pension_bps <> 9000 THEN
    RAISE EXCEPTION 't164_pension_calc failed: last basic % slab %, expected 6985000 and 9000',
      v_row.last_basic_poisha, v_row.gross_pension_bps;
  END IF;
  IF v_row.gross_pension_poisha <> 6286500 OR v_row.commuted_pension_poisha <> 3143250
     OR v_row.gratuity_gross_poisha <> 722947500 OR v_row.monthly_pension_poisha <> 3143250 THEN
    RAISE EXCEPTION 't164_pension_calc failed: gross % commuted % gratuity % monthly %, expected 6286500 3143250 722947500 3143250',
      v_row.gross_pension_poisha, v_row.commuted_pension_poisha, v_row.gratuity_gross_poisha,
      v_row.monthly_pension_poisha;
  END IF;
  IF v_row.medical_allowance_poisha <> 250000 OR v_row.gratuity_deductions_poisha <> 0
     OR v_row.gratuity_net_poisha <> 722947500 OR v_row.pension_effective_from <> '2026-07-01' THEN
    RAISE EXCEPTION 't164_pension_calc failed: medical % deductions % net % pension from %, expected 250000 0 722947500 2026-07-01',
      v_row.medical_allowance_poisha, v_row.gratuity_deductions_poisha, v_row.gratuity_net_poisha,
      v_row.pension_effective_from;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't164_pension_calc failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't164_pension_calc failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t164_pension_calc
