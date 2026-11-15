-- t163_service: with the test's own 25+ slab (9000 bps): an employee born 1972-02-14
-- who joined 1998-03-01 and retires from 2032-02-14 has service 1998-03-01 ..
-- 2032-02-13 = 407 whole months, so qualifying_years_x100 = 40700 / 12 = 3391 and the
-- slab is 9000 bps; an employee who joined 2008-01-01 and retired voluntarily from
-- 2026-03-01 (218 months = 18 years) fails with 'no pension slab for 18 years' (23514).
-- Needs step 17 (hr.observation_persons is read when a case is calculated).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't163_service';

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
  v_e1      uuid;
  v_e2      uuid;
  v_id      uuid;
  v_scale   uuid;
  v_grade   uuid;
  v_fix     uuid;
  v_sep     uuid;
  v_case    uuid;
  v_from    date;
  v_row     hr.retirement_cases%ROWTYPE;
  r         record;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't163_service failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T163-HO', 'T163 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T163-DV', 'T163 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T163-ZN', 'T163 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T163-BR', 'T163 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- The test's own slab: close the existing open slabs, then 25+ years at 9000 bps.
  UPDATE hr.pension_service_slabs SET effective_to = effective_from + 1 WHERE effective_to IS NULL;
  SELECT coalesce(max(effective_to), DATE '2000-01-01') INTO v_from FROM hr.pension_service_slabs;
  INSERT INTO hr.pension_service_slabs (min_years, max_years, gross_pension_bps, is_provisional, effective_from)
  VALUES (25, NULL, 9000, false, v_from);

  -- Maker: view/create/edit on superannuation, view/create on service_events and
  -- pay_fixation, view on employee_records.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t163_maker', 'T163 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, r2.id, true, r2.resource_code <> 'employee_records', r2.resource_code = 'superannuation'
    FROM hr.resources r2
   WHERE r2.resource_code IN ('employee_records', 'superannuation', 'service_events', 'pay_fixation');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t163_maker', 'T163 Maker', '$argon2id$t163') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  -- E1: born 1972-02-14, joined 1998-03-01. E2: born 1980-01-01, joined 2008-01-01.
  FOR r IN SELECT * FROM (VALUES (1, DATE '1972-02-14', DATE '1998-03-01'),
                                 (2, DATE '1980-01-01', DATE '2008-01-01')) AS t (n, dob, joined) ORDER BY n LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T163-' || r.n, '163' || r.n, r.dob, 'ssc', 'male', r.joined, v_branch) RETURNING id INTO v_id;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, v_branch, d.id, p.id, 'appointment', r.joined
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, r.joined FROM hr.employment_statuses s WHERE s.status_code = 'employed';
    IF r.n = 1 THEN v_e1 := v_id; ELSE v_e2 := v_id; END IF;
  END LOOP;

  -- E1 basic 5000000 (a test scale with one step), open-ended.
  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t163_scale', 'T163 Pay Scale', '2020-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 1, 5000000, 5000000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_e1, v_grade, 1, 5000000, 'initial', '2020-01-01') RETURNING id INTO v_fix;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;

  -- Separations: E1 retired from 2032-02-14; E2 self-retired from 2026-03-01.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.separations (order_date, employee_id, separation_kind, effective_date, reason)
  VALUES ('2026-11-01', v_e1, 'retired', '2032-02-14', 'T163 retirement') RETURNING id INTO v_sep;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.separations SET status = 'issued' WHERE id = v_sep;
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.separations (order_date, employee_id, separation_kind, effective_date, reason)
  VALUES ('2026-02-15', v_e2, 'self_retired', '2026-03-01', 'T163 voluntary retirement') RETURNING id INTO v_sep;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.separations SET status = 'issued' WHERE id = v_sep;

  -- E1: 407 months -> 3391.
  PERFORM set_config('app.user_id', v_maker::text, true);
  v_case := hr.propose_retirement_case(v_e1, 'retirement', v_branch);
  SELECT * INTO v_row FROM hr.retirement_cases WHERE id = v_case;
  IF v_row.service_from <> '1998-03-01' OR v_row.service_to <> '2032-02-13'
     OR v_row.qualifying_years_x100 <> 3391 OR v_row.gross_pension_bps <> 9000 OR v_row.pension_kind <> 'self' THEN
    RAISE EXCEPTION 't163_service failed: service % .. % qualifying % slab % kind %, expected 1998-03-01 .. 2032-02-13 3391 9000 self',
      v_row.service_from, v_row.service_to, v_row.qualifying_years_x100, v_row.gross_pension_bps, v_row.pension_kind;
  END IF;

  -- E2: 18 years, only the 25+ slab.
  v_state := NULL;
  BEGIN
    PERFORM hr.propose_retirement_case(v_e2, 'voluntary_retirement', v_branch);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't163_service failed: an 18-year case was accepted with only the 25+ slab';
  ELSIF v_state <> '23514' OR v_msg <> 'no pension slab for 18 years' THEN
    RAISE EXCEPTION 't163_service failed: 18-year case expected 23514 "no pension slab for 18 years", got %: %',
      v_state, v_msg;
  END IF;
  IF EXISTS (SELECT 1 FROM hr.retirement_cases WHERE employee_id = v_e2) THEN
    RAISE EXCEPTION 't163_service failed: the failed proposal left a case row behind';
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't163_service failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't163_service failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t163_service
