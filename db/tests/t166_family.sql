-- t166_family: an employee who died in service on 2026-06-30 with verified gratuity and
-- pension declarations (wife 6000 first, son 4000) and basic 1000003 (test scale):
--   gross = round_half_up(1000003 x 9000 / 10000) = 900003,
--   commuted = round_half_up(900003 x 5000 / 10000) = 450002,
--   gratuity = 450002 x 230 = 103500460, monthly pension = 450001.
-- The death_in_service case has pension_kind 'family' and service_to 2026-06-30;
-- gratuity payees 62100276 (wife) + 41400184 (son) = 103500460; pension payees
-- 270001 (wife: 270000 + remainder 1) + 180000 (son) = 450001. For a deceased employee
-- without verified nominees the proposal fails (23514 "no verified gratuity nominee").
-- Needs step 17 (hr.observation_persons is read when a case is calculated).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't166_family';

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
  v_decl    uuid;
  v_scheme  uuid;
  v_from    date;
  v_code    text;
  v_row     hr.retirement_cases%ROWTYPE;
  v_count   integer;
  v_sum     bigint;
  r         record;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't166_family failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T166-HO', 'T166 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T166-DV', 'T166 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T166-ZN', 'T166 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T166-BR', 'T166 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  UPDATE hr.pension_service_slabs SET effective_to = effective_from + 1 WHERE effective_to IS NULL;
  SELECT coalesce(max(effective_to), DATE '2000-01-01') INTO v_from FROM hr.pension_service_slabs;
  INSERT INTO hr.pension_service_slabs (min_years, max_years, gross_pension_bps, is_provisional, effective_from)
  VALUES (25, NULL, 9000, false, v_from);

  -- Maker: view/create/edit on superannuation and nominees, view/create on
  -- service_events and pay_fixation, view on employee_records.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t166_maker', 'T166 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, r2.id, true, r2.resource_code <> 'employee_records',
         r2.resource_code IN ('superannuation', 'nominees')
    FROM hr.resources r2
   WHERE r2.resource_code IN ('employee_records', 'superannuation', 'nominees', 'service_events', 'pay_fixation');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t166_maker', 'T166 Maker', '$argon2id$t166') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  -- E1 (with nominees) and E2 (without): joined 1995, both die on 2026-06-30.
  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t166_scale', 'T166 Pay Scale', '2020-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 1, 1000003, 1000003) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);
  FOR r IN SELECT * FROM (VALUES (1), (2)) AS t (n) ORDER BY n LOOP
    PERFORM set_config('app.user_id', v_sa::text, true);
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T166-' || r.n, '166' || r.n, '1975-01-01', 'ssc', 'male', '1995-01-01', v_branch) RETURNING id INTO v_id;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, v_branch, d.id, p.id, 'appointment', '1995-01-01'
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '1995-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
    VALUES (v_id, v_grade, 1, 1000003, 'initial', '2020-01-01') RETURNING id INTO v_fix;
    PERFORM set_config('app.user_id', v_sa::text, true);
    UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;
    IF r.n = 1 THEN v_e1 := v_id; ELSE v_e2 := v_id; END IF;
  END LOOP;

  -- E1: verified gratuity and pension declarations, wife 6000 (first) and son 4000.
  FOREACH v_code IN ARRAY ARRAY['gratuity', 'pension'] LOOP
    SELECT id INTO v_scheme FROM hr.nominee_schemes WHERE scheme_code = v_code;
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.nominee_declarations (employee_id, scheme_id, declaration_date, effective_from)
    VALUES (v_e1, v_scheme, '2019-12-01', '2020-01-01') RETURNING id INTO v_decl;
    INSERT INTO hr.nominees (declaration_id, name_en, relation, date_of_birth, share_bps, id_kind, sort_order)
    VALUES (v_decl, 'T166 Wife', 'wife', '1978-01-01', 6000, 'nid', 1),
           (v_decl, 'T166 Son', 'son', '2000-06-01', 4000, 'nid', 2);
    UPDATE hr.nominee_declarations SET status = 'submitted' WHERE id = v_decl;
    PERFORM set_config('app.user_id', v_sa::text, true);
    UPDATE hr.nominee_declarations SET status = 'verified' WHERE id = v_decl;
  END LOOP;

  -- Both die on 2026-06-30.
  FOR r IN SELECT * FROM (VALUES (v_e1), (v_e2)) AS t (emp) LOOP
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.separations (order_date, employee_id, separation_kind, effective_date, date_of_death, reason)
    VALUES ('2026-07-05', r.emp, 'deceased', '2026-06-30', '2026-06-30', 'T166 death') RETURNING id INTO v_sep;
    PERFORM set_config('app.user_id', v_sa::text, true);
    UPDATE hr.separations SET status = 'issued' WHERE id = v_sep;
  END LOOP;

  -- E1: family case with exact 60/40 splits.
  PERFORM set_config('app.user_id', v_maker::text, true);
  v_case := hr.propose_retirement_case(v_e1, 'death_in_service', v_branch);
  SELECT * INTO v_row FROM hr.retirement_cases WHERE id = v_case;
  IF v_row.pension_kind <> 'family' OR v_row.service_to <> '2026-06-30' OR v_row.gratuity_net_poisha <> 103500460
     OR v_row.monthly_pension_poisha <> 450001 THEN
    RAISE EXCEPTION 't166_family failed: kind % service_to % gratuity_net % monthly %, expected family 2026-06-30 103500460 450001',
      v_row.pension_kind, v_row.service_to, v_row.gratuity_net_poisha, v_row.monthly_pension_poisha;
  END IF;
  SELECT count(*), sum(p.amount_poisha) INTO v_count, v_sum
    FROM hr.retirement_case_payees p WHERE p.case_id = v_case AND p.benefit = 'gratuity';
  IF v_count <> 2 OR v_sum <> v_row.gratuity_net_poisha
     OR NOT EXISTS (SELECT 1 FROM hr.retirement_case_payees p WHERE p.case_id = v_case AND p.benefit = 'gratuity'
                       AND p.payee_name = 'T166 Wife' AND p.share_bps = 6000 AND p.amount_poisha = 62100276)
     OR NOT EXISTS (SELECT 1 FROM hr.retirement_case_payees p WHERE p.case_id = v_case AND p.benefit = 'gratuity'
                       AND p.payee_name = 'T166 Son' AND p.share_bps = 4000 AND p.amount_poisha = 41400184) THEN
    RAISE EXCEPTION 't166_family failed: % gratuity payees summing to %, expected wife 62100276 + son 41400184 = 103500460',
      v_count, v_sum;
  END IF;
  SELECT count(*), sum(p.amount_poisha) INTO v_count, v_sum
    FROM hr.retirement_case_payees p WHERE p.case_id = v_case AND p.benefit = 'pension';
  IF v_count <> 2 OR v_sum <> v_row.monthly_pension_poisha
     OR NOT EXISTS (SELECT 1 FROM hr.retirement_case_payees p WHERE p.case_id = v_case AND p.benefit = 'pension'
                       AND p.payee_name = 'T166 Wife' AND p.share_bps = 6000 AND p.amount_poisha = 270001)
     OR NOT EXISTS (SELECT 1 FROM hr.retirement_case_payees p WHERE p.case_id = v_case AND p.benefit = 'pension'
                       AND p.payee_name = 'T166 Son' AND p.share_bps = 4000 AND p.amount_poisha = 180000) THEN
    RAISE EXCEPTION 't166_family failed: % pension payees summing to %, expected wife 270001 + son 180000 = 450001',
      v_count, v_sum;
  END IF;

  -- E2: no verified nominees.
  v_state := NULL;
  BEGIN
    PERFORM hr.propose_retirement_case(v_e2, 'death_in_service', v_branch);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't166_family failed: a family case without verified nominees was accepted';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%no verified gratuity nominee%' THEN
    RAISE EXCEPTION 't166_family failed: no nominees expected 23514 "no verified gratuity nominee", got %: %',
      v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't166_family failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't166_family failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t166_family
