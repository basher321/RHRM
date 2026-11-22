-- t138_privacy: a user who sees every employee (employee_records view, all offices) but
-- has no medical_claims view sees no claims, no claim register rows and no rules. A
-- self-service user submits a claim for their own employee without any medical_claims
-- permission, sees only their own claim (not the colleague's), cannot check it, and
-- withdraws it.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't138_privacy';

DO $$
DECLARE
  v_sa     uuid;
  v_maker  uuid;
  v_nov    uuid;
  v_self   uuid;
  v_role   uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone   uuid;
  v_branch uuid;
  v_emp1   uuid;
  v_emp2   uuid;
  v_scale  uuid;
  v_grade  uuid;
  v_fix    uuid;
  v_type   uuid;
  v_own    uuid;
  v_n      integer;
  v_status text;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't138_privacy failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T138-HO', 'T138 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T138-DV', 'T138 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T138-ZN', 'T138 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T138-BR', 'T138 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- Pay fixation maker.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t138_maker', 'T138 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create)
  SELECT v_role, r.id, true, r.resource_code = 'pay_fixation'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'pay_fixation');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t138_maker', 'T138 Maker', '$argon2id$t138m') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  -- A user who sees every employee but has no medical_claims permission.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t138_people', 'T138 People') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view)
  SELECT v_role, r.id, true FROM hr.resources r WHERE r.resource_code = 'employee_records';
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t138_nov', 'T138 No medical view', '$argon2id$t138n') RETURNING id INTO v_nov;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_nov, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T138-1', '1381', '1985-01-01', 'ssc', 'male', '2010-01-01', v_branch) RETURNING id INTO v_emp1;
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T138-2', '1382', '1986-01-01', 'ssc', 'female', '2011-01-01', v_branch) RETURNING id INTO v_emp2;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT x.id, v_branch, d.id, p.id, 'appointment', x.j
    FROM (VALUES (v_emp1, DATE '2010-01-01'), (v_emp2, DATE '2011-01-01')) AS x (id, j),
         hr.designations d, hr.posts p
   WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT x.id, s.id, x.j
    FROM (VALUES (v_emp1, DATE '2010-01-01'), (v_emp2, DATE '2011-01-01')) AS x (id, j),
         hr.employment_statuses s
   WHERE s.status_code = 'employed';

  -- Self-service user of employee 1.
  INSERT INTO hr.app_users (username, display_name, password_hash, employee_id)
  VALUES ('t138_self', 'T138 Self', '$argon2id$t138s', v_emp1) RETURNING id INTO v_self;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind)
  SELECT v_self, ro.id, 'own_record' FROM hr.roles ro WHERE ro.role_code = 'employee_self_service';

  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t138_scale', 'T138 Pay Scale', '2015-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 9, 2500000, 2500000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_emp1, v_grade, 1, 2500000, 'initial', '2020-01-01') RETURNING id INTO v_fix;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;

  INSERT INTO hr.medical_claim_types (claim_type_code, name_en) VALUES ('t138_type', 'T138 Type') RETURNING id INTO v_type;
  INSERT INTO hr.medical_eligibility_rules (claim_type_id, grade_from, grade_to, covers, reimburse_bps, effective_from)
  VALUES (v_type, 1, 20, 'both', 10000, '2000-01-01');

  -- A claim for employee 2 (the colleague), by superadmin.
  INSERT INTO hr.medical_claims (employee_id, claim_type_id, patient_kind, patient_name, treatment_from,
                                 treatment_to, claimed_amount_poisha)
  VALUES (v_emp2, v_type, 'self', 'T138 Colleague', '2026-08-01', '2026-08-01', 300000);

  -- The self-service user submits their own claim.
  PERFORM set_config('app.user_id', v_self::text, true);
  INSERT INTO hr.medical_claims (employee_id, claim_type_id, patient_kind, patient_name, treatment_from,
                                 treatment_to, claimed_amount_poisha)
  VALUES (v_emp1, v_type, 'spouse', 'T138 Spouse', '2026-08-02', '2026-08-02', 200000) RETURNING id INTO v_own;

  SELECT count(*) INTO v_n FROM hr.medical_claims WHERE employee_id IN (v_emp1, v_emp2);
  IF v_n <> 1 OR NOT EXISTS (SELECT 1 FROM hr.medical_claims WHERE id = v_own) THEN
    RAISE EXCEPTION 't138_privacy failed: the self-service user sees % claims, expected only their own', v_n;
  END IF;
  SELECT count(*) INTO v_n FROM hr.v_medical_claim_register WHERE employee_id IN (v_emp1, v_emp2);
  IF v_n <> 1 THEN
    RAISE EXCEPTION 't138_privacy failed: the self-service user sees % register rows, expected 1', v_n;
  END IF;

  -- The self-service user cannot check their own claim.
  v_state := NULL;
  BEGIN
    UPDATE hr.medical_claims SET status = 'checked' WHERE id = v_own;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't138_privacy failed: the self-service user checked their own claim';
  END IF;

  -- ... and withdraws it.
  UPDATE hr.medical_claims SET status = 'withdrawn' WHERE id = v_own;
  SELECT status INTO v_status FROM hr.medical_claims WHERE id = v_own;
  IF v_status IS DISTINCT FROM 'withdrawn' THEN
    RAISE EXCEPTION 't138_privacy failed: own claim is % after withdrawing, expected withdrawn', v_status;
  END IF;

  -- The user without medical_claims view sees both employees but no claims and no rules.
  PERFORM set_config('app.user_id', v_nov::text, true);
  IF NOT (hr.can_see_employee(v_emp1) AND hr.can_see_employee(v_emp2)) THEN
    RAISE EXCEPTION 't138_privacy failed: the employee_records user cannot see the employees';
  END IF;
  SELECT count(*) INTO v_n FROM hr.medical_claims WHERE employee_id IN (v_emp1, v_emp2);
  IF v_n <> 0 THEN
    RAISE EXCEPTION 't138_privacy failed: a user without medical_claims view sees % claims, expected 0', v_n;
  END IF;
  SELECT count(*) INTO v_n FROM hr.v_medical_claim_register WHERE employee_id IN (v_emp1, v_emp2);
  IF v_n <> 0 THEN
    RAISE EXCEPTION 't138_privacy failed: a user without medical_claims view sees % register rows, expected 0', v_n;
  END IF;
  SELECT count(*) INTO v_n FROM hr.medical_eligibility_rules WHERE claim_type_id = v_type;
  IF v_n <> 0 THEN
    RAISE EXCEPTION 't138_privacy failed: a user without medical_claims view sees % rules, expected 0', v_n;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't138_privacy failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't138_privacy failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t138_privacy
