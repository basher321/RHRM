-- t167_case_flow: a draft retirement case (as in t164). The maker cannot approve it
-- (23514 "creator cannot approve"); a second user approves it, which sets approved_by,
-- and gratuity and pension despatch numbers 'DSP-...' (different) with dates; recording
-- the gratuity payment without a payment_ref fails (23514 "gratuity_paid_on and
-- gratuity_payment_ref"); recalculating the approved case fails (23514 "only while
-- draft"); with a payment_ref the case becomes 'gratuity_paid'.
-- Needs step 17 (hr.observation_persons is read when a case is calculated).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't167_case_flow';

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
    RAISE EXCEPTION 't167_case_flow failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T167-HO', 'T167 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T167-DV', 'T167 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T167-ZN', 'T167 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T167-BR', 'T167 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  UPDATE hr.pension_service_slabs SET effective_to = effective_from + 1 WHERE effective_to IS NULL;
  SELECT coalesce(max(effective_to), DATE '2000-01-01') INTO v_from FROM hr.pension_service_slabs;
  INSERT INTO hr.pension_service_slabs (min_years, max_years, gross_pension_bps, is_provisional, effective_from)
  VALUES (25, NULL, 9000, false, v_from);

  -- Maker: view/create/edit/approve on superannuation (so the maker-checker rule, not a
  -- missing permission, is what stops the maker), view/create on service_events and
  -- pay_fixation, view on employee_records.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t167_maker', 'T167 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r2.id, true, r2.resource_code <> 'employee_records',
         r2.resource_code = 'superannuation', r2.resource_code = 'superannuation'
    FROM hr.resources r2
   WHERE r2.resource_code IN ('employee_records', 'superannuation', 'service_events', 'pay_fixation');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t167_maker', 'T167 Maker', '$argon2id$t167') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T167-1', '1671', '1975-01-01', 'ssc', 'male', '1995-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '1995-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '1995-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t167_scale', 'T167 Pay Scale', '2020-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 1, 6985000, 6985000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_emp, v_grade, 1, 6985000, 'initial', '2020-01-01') RETURNING id INTO v_fix;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;

  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.separations (order_date, employee_id, separation_kind, effective_date, reason)
  VALUES ('2026-06-15', v_emp, 'resigned', '2026-07-01', 'T167 separation') RETURNING id INTO v_sep;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.separations SET status = 'issued' WHERE id = v_sep;

  PERFORM set_config('app.user_id', v_maker::text, true);
  v_case := hr.propose_retirement_case(v_emp, 'retirement', v_branch);

  -- The maker cannot approve.
  v_state := NULL;
  BEGIN
    UPDATE hr.retirement_cases SET status = 'approved' WHERE id = v_case;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't167_case_flow failed: the maker approved their own case';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%creator cannot approve%' THEN
    RAISE EXCEPTION 't167_case_flow failed: maker approval expected 23514 "creator cannot approve", got %: %', v_state, v_msg;
  END IF;

  -- A second user approves: despatch numbers and dates are set.
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.retirement_cases SET status = 'approved' WHERE id = v_case;
  SELECT * INTO v_row FROM hr.retirement_cases WHERE id = v_case;
  IF v_row.status <> 'approved' OR v_row.approved_by IS DISTINCT FROM v_sa OR v_row.approved_at IS NULL
     OR v_row.gratuity_despatch_no IS NULL OR v_row.gratuity_despatch_no NOT LIKE 'DSP-%'
     OR v_row.pension_despatch_no IS NULL OR v_row.pension_despatch_no NOT LIKE 'DSP-%'
     OR v_row.gratuity_despatch_no = v_row.pension_despatch_no
     OR v_row.gratuity_despatch_date IS NULL OR v_row.pension_despatch_date IS NULL THEN
    RAISE EXCEPTION 't167_case_flow failed: after approval status % approved_by % gratuity despatch % / % pension despatch % / %',
      v_row.status, v_row.approved_by, v_row.gratuity_despatch_no, v_row.gratuity_despatch_date,
      v_row.pension_despatch_no, v_row.pension_despatch_date;
  END IF;

  -- Paying without a payment_ref fails.
  PERFORM set_config('app.user_id', v_maker::text, true);
  v_state := NULL;
  BEGIN
    UPDATE hr.retirement_cases SET status = 'gratuity_paid', gratuity_paid_on = '2026-11-10' WHERE id = v_case;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't167_case_flow failed: a gratuity payment without payment_ref was accepted';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%gratuity_paid_on and gratuity_payment_ref%' THEN
    RAISE EXCEPTION 't167_case_flow failed: payment without ref expected 23514 "gratuity_paid_on and gratuity_payment_ref", got %: %',
      v_state, v_msg;
  END IF;

  -- The approved case cannot be recalculated.
  v_state := NULL;
  BEGIN
    PERFORM hr.recalculate_retirement_case(v_case);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't167_case_flow failed: an approved case was recalculated';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%can be recalculated only while draft%' THEN
    RAISE EXCEPTION 't167_case_flow failed: recalculation expected 23514 "can be recalculated only while draft", got %: %',
      v_state, v_msg;
  END IF;

  -- With a payment_ref the gratuity is recorded as paid.
  UPDATE hr.retirement_cases
     SET status = 'gratuity_paid', gratuity_paid_on = '2026-11-10', gratuity_payment_ref = 'T167-GRAT'
   WHERE id = v_case;
  SELECT * INTO v_row FROM hr.retirement_cases WHERE id = v_case;
  IF v_row.status <> 'gratuity_paid' THEN
    RAISE EXCEPTION 't167_case_flow failed: the case is %, expected gratuity_paid', v_row.status;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't167_case_flow failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't167_case_flow failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t167_case_flow
