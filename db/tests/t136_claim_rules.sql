-- t136_claim_rules: each of these fails with 23514:
--   no rule for the employee's grade (rule for grades 1-5 only, employee grade 9) - at check;
--   a spouse claim under a 'self' rule                                            - at check;
--   short service (joined 2025-12-01, rule needs 24 months, treated 2026-08-01)   - at check;
--   a treatment date in the future (medical_claims_treatment_not_future_ck)       - at insert;
--   hospitalisation (needs_hospital) without hospital_name                        - at insert.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't136_claim_rules';

DO $$
DECLARE
  v_sa      uuid;
  v_sub     uuid;
  v_chk     uuid;
  v_role    uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_zone    uuid;
  v_branch  uuid;
  v_emp     uuid;
  v_new     uuid;
  v_scale   uuid;
  v_grade   uuid;
  v_fix     uuid;
  v_t_low   uuid;
  v_t_self  uuid;
  v_t_serv  uuid;
  v_t_hosp  uuid;
  v_id      uuid;
  v_case    text;
  v_state   text;
  v_msg     text;
  v_con     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't136_claim_rules failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T136-HO', 'T136 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T136-DV', 'T136 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T136-ZN', 'T136 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T136-BR', 'T136 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t136_staff', 'T136 Staff') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, r.resource_code <> 'employee_records', r.resource_code = 'medical_claims', false
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'pay_fixation', 'medical_claims');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t136_sub', 'T136 Submitter', '$argon2id$t136a') RETURNING id INTO v_sub;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t136_chk', 'T136 Checker', '$argon2id$t136b') RETURNING id INTO v_chk;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_sub, v_role, 'all_offices'), (v_chk, v_role, 'all_offices');

  -- Employee 1 joined 2010 (grade 9); employee 2 joined 2025-12-01 (grade 9).
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T136-1', '1361', '1985-01-01', 'ssc', 'male', '2010-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T136-2', '1362', '1995-01-01', 'ssc', 'female', '2025-12-01', v_branch) RETURNING id INTO v_new;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT x.id, v_branch, d.id, p.id, 'appointment', x.j
    FROM (VALUES (v_emp, DATE '2010-01-01'), (v_new, DATE '2025-12-01')) AS x (id, j),
         hr.designations d, hr.posts p
   WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT x.id, s.id, x.j
    FROM (VALUES (v_emp, DATE '2010-01-01'), (v_new, DATE '2025-12-01')) AS x (id, j),
         hr.employment_statuses s
   WHERE s.status_code = 'employed';

  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t136_scale', 'T136 Pay Scale', '2015-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 9, 2500000, 2500000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);
  PERFORM set_config('app.user_id', v_sub::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_emp, v_grade, 1, 2500000, 'initial', '2020-01-01') RETURNING id INTO v_fix;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;
  PERFORM set_config('app.user_id', v_sub::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_new, v_grade, 1, 2500000, 'initial', '2025-12-01') RETURNING id INTO v_fix;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;

  INSERT INTO hr.medical_claim_types (claim_type_code, name_en) VALUES ('t136_low', 'T136 Grades 1-5') RETURNING id INTO v_t_low;
  INSERT INTO hr.medical_claim_types (claim_type_code, name_en) VALUES ('t136_self', 'T136 Self only') RETURNING id INTO v_t_self;
  INSERT INTO hr.medical_claim_types (claim_type_code, name_en) VALUES ('t136_serv', 'T136 Service 24') RETURNING id INTO v_t_serv;
  INSERT INTO hr.medical_claim_types (claim_type_code, name_en, needs_hospital)
  VALUES ('t136_hosp', 'T136 Hospital', true) RETURNING id INTO v_t_hosp;
  INSERT INTO hr.medical_eligibility_rules (claim_type_id, grade_from, grade_to, covers, reimburse_bps,
                                            min_service_months, effective_from)
  VALUES (v_t_low,  1, 5,  'both', 10000, 0,  '2000-01-01'),
         (v_t_self, 1, 20, 'self', 10000, 0,  '2000-01-01'),
         (v_t_serv, 1, 20, 'both', 10000, 24, '2000-01-01'),
         (v_t_hosp, 1, 20, 'both', 10000, 0,  '2000-01-01');

  -- Three failures at check: the claim is submitted, then the checker checks it.
  FOR v_case IN SELECT unnest(ARRAY['no rule', 'spouse under self', 'short service']) LOOP
    PERFORM set_config('app.user_id', v_sub::text, true);
    INSERT INTO hr.medical_claims (employee_id, claim_type_id, patient_kind, patient_name, treatment_from,
                                   treatment_to, claimed_amount_poisha)
    VALUES (CASE v_case WHEN 'short service' THEN v_new ELSE v_emp END,
            CASE v_case WHEN 'no rule' THEN v_t_low WHEN 'spouse under self' THEN v_t_self ELSE v_t_serv END,
            CASE v_case WHEN 'spouse under self' THEN 'spouse' ELSE 'self' END,
            'T136 Patient', '2026-08-01', '2026-08-01', 1000000)
    RETURNING id INTO v_id;
    PERFORM set_config('app.user_id', v_chk::text, true);
    v_state := NULL;
    BEGIN
      UPDATE hr.medical_claims SET status = 'checked' WHERE id = v_id;
    EXCEPTION WHEN OTHERS THEN
      GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
    END;
    IF v_state IS NULL THEN
      RAISE EXCEPTION 't136_claim_rules failed: % was checked without an error', v_case;
    ELSIF v_state <> '23514'
          OR (v_case = 'no rule'           AND v_msg NOT LIKE '%no eligibility rule%')
          OR (v_case = 'spouse under self' AND v_msg NOT LIKE '%covers the employee only%')
          OR (v_case = 'short service'     AND v_msg NOT LIKE '%months of service%') THEN
      RAISE EXCEPTION 't136_claim_rules failed: % expected 23514 with a clear message, got %: %', v_case, v_state, v_msg;
    END IF;
  END LOOP;

  -- Future treatment date.
  PERFORM set_config('app.user_id', v_sub::text, true);
  v_state := NULL;
  BEGIN
    INSERT INTO hr.medical_claims (employee_id, claim_type_id, patient_kind, patient_name, treatment_from,
                                   treatment_to, claimed_amount_poisha)
    VALUES (v_emp, v_t_serv, 'self', 'T136 Patient', current_date + 1, current_date + 2, 1000000);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_con = CONSTRAINT_NAME;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't136_claim_rules failed: a future treatment date was accepted';
  ELSIF v_state <> '23514' OR v_con IS DISTINCT FROM 'medical_claims_treatment_not_future_ck' THEN
    RAISE EXCEPTION 't136_claim_rules failed: future date expected 23514 on medical_claims_treatment_not_future_ck, got % on %: %',
      v_state, v_con, v_msg;
  END IF;

  -- Hospitalisation without hospital_name.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.medical_claims (employee_id, claim_type_id, patient_kind, patient_name, treatment_from,
                                   treatment_to, claimed_amount_poisha)
    VALUES (v_emp, v_t_hosp, 'self', 'T136 Patient', '2026-08-01', '2026-08-03', 1000000);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't136_claim_rules failed: hospitalisation without a hospital was accepted';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%hospital_name is required%' THEN
    RAISE EXCEPTION 't136_claim_rules failed: missing hospital expected 23514 "hospital_name is required", got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't136_claim_rules failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't136_claim_rules failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t136_claim_rules
