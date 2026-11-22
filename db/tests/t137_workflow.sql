-- t137_workflow: three users with full medical_claims rights. The submitter cannot check
-- the claim; a second user checks it (eligible 1000000); the checker cannot approve; a
-- third user's approval with passed above eligible fails (23514 on
-- medical_claims_passed_not_above_eligible_ck), passed below eligible without a reason
-- fails (23514 on medical_claims_deduction_reason_ck); approval with a reason succeeds;
-- 'paid' without paid_on fails (23514 on medical_claims_paid_details_ck); payment with
-- details succeeds; a paid claim cannot change.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't137_workflow';

DO $$
DECLARE
  v_sa     uuid;
  v_sub    uuid;
  v_chk    uuid;
  v_apr    uuid;
  v_role   uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone   uuid;
  v_branch uuid;
  v_emp    uuid;
  v_scale  uuid;
  v_grade  uuid;
  v_fix    uuid;
  v_type   uuid;
  v_id     uuid;
  v_row    hr.medical_claims%ROWTYPE;
  v_state  text;
  v_msg    text;
  v_con    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't137_workflow failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T137-HO', 'T137 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T137-DV', 'T137 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T137-ZN', 'T137 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T137-BR', 'T137 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- Every user has every right on medical_claims, so each failure below comes from the
  -- different-user rules, not from missing permissions.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t137_staff', 'T137 Staff') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, r.resource_code <> 'employee_records', r.resource_code = 'medical_claims',
         r.resource_code = 'medical_claims'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'pay_fixation', 'medical_claims');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t137_sub', 'T137 Submitter', '$argon2id$t137a') RETURNING id INTO v_sub;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t137_chk', 'T137 Checker', '$argon2id$t137b') RETURNING id INTO v_chk;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t137_apr', 'T137 Approver', '$argon2id$t137c') RETURNING id INTO v_apr;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind)
  VALUES (v_sub, v_role, 'all_offices'), (v_chk, v_role, 'all_offices'), (v_apr, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T137-1', '1371', '1985-01-01', 'ssc', 'male', '2010-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2010-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2010-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t137_scale', 'T137 Pay Scale', '2015-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 9, 2500000, 2500000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);
  PERFORM set_config('app.user_id', v_sub::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_emp, v_grade, 1, 2500000, 'initial', '2020-01-01') RETURNING id INTO v_fix;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;

  INSERT INTO hr.medical_claim_types (claim_type_code, name_en) VALUES ('t137_type', 'T137 Type') RETURNING id INTO v_type;
  INSERT INTO hr.medical_eligibility_rules (claim_type_id, grade_from, grade_to, covers, reimburse_bps, effective_from)
  VALUES (v_type, 1, 20, 'both', 10000, '2000-01-01');

  PERFORM set_config('app.user_id', v_sub::text, true);
  INSERT INTO hr.medical_claims (employee_id, claim_type_id, patient_kind, patient_name, treatment_from,
                                 treatment_to, claimed_amount_poisha)
  VALUES (v_emp, v_type, 'self', 'T137 Patient', '2026-08-01', '2026-08-01', 1000000) RETURNING id INTO v_id;

  -- The submitter checks: fails.
  v_state := NULL;
  BEGIN
    UPDATE hr.medical_claims SET status = 'checked' WHERE id = v_id;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL OR v_msg NOT LIKE '%submitter cannot check%' THEN
    RAISE EXCEPTION 't137_workflow failed: the submitter checking expected "submitter cannot check", got %: %', v_state, v_msg;
  END IF;

  -- A second user checks.
  PERFORM set_config('app.user_id', v_chk::text, true);
  UPDATE hr.medical_claims SET status = 'checked' WHERE id = v_id;
  SELECT * INTO v_row FROM hr.medical_claims WHERE id = v_id;
  IF v_row.status <> 'checked' OR v_row.checked_by IS DISTINCT FROM v_chk OR v_row.eligible_amount_poisha IS DISTINCT FROM 1000000 THEN
    RAISE EXCEPTION 't137_workflow failed: after checking: status %, checked_by %, eligible %',
      v_row.status, v_row.checked_by, v_row.eligible_amount_poisha;
  END IF;

  -- The checker approves: fails.
  v_state := NULL;
  BEGIN
    UPDATE hr.medical_claims SET status = 'approved' WHERE id = v_id;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL OR v_msg NOT LIKE '%third user must approve%' THEN
    RAISE EXCEPTION 't137_workflow failed: the checker approving expected "third user must approve", got %: %', v_state, v_msg;
  END IF;

  -- A third user: passed above eligible fails.
  PERFORM set_config('app.user_id', v_apr::text, true);
  v_state := NULL;
  BEGIN
    UPDATE hr.medical_claims SET status = 'approved', passed_amount_poisha = 1000001 WHERE id = v_id;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_con = CONSTRAINT_NAME;
  END;
  IF v_state IS DISTINCT FROM '23514' OR v_con IS DISTINCT FROM 'medical_claims_passed_not_above_eligible_ck' THEN
    RAISE EXCEPTION 't137_workflow failed: passed above eligible expected 23514 on medical_claims_passed_not_above_eligible_ck, got % on %: %',
      v_state, v_con, v_msg;
  END IF;

  -- Passed below eligible without a reason fails.
  v_state := NULL;
  BEGIN
    UPDATE hr.medical_claims SET status = 'approved', passed_amount_poisha = 900000 WHERE id = v_id;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_con = CONSTRAINT_NAME;
  END;
  IF v_state IS DISTINCT FROM '23514' OR v_con IS DISTINCT FROM 'medical_claims_deduction_reason_ck' THEN
    RAISE EXCEPTION 't137_workflow failed: passed below eligible without reason expected 23514 on medical_claims_deduction_reason_ck, got % on %: %',
      v_state, v_con, v_msg;
  END IF;

  -- With a reason: approved.
  UPDATE hr.medical_claims SET status = 'approved', passed_amount_poisha = 900000,
                               deduction_reason = 'T137 non-prescribed items'
   WHERE id = v_id;
  SELECT * INTO v_row FROM hr.medical_claims WHERE id = v_id;
  IF v_row.status <> 'approved' OR v_row.approved_by IS DISTINCT FROM v_apr OR v_row.passed_amount_poisha <> 900000 THEN
    RAISE EXCEPTION 't137_workflow failed: after approval: status %, approved_by %, passed %',
      v_row.status, v_row.approved_by, v_row.passed_amount_poisha;
  END IF;

  -- 'paid' without paid_on fails.
  v_state := NULL;
  BEGIN
    UPDATE hr.medical_claims SET status = 'paid', paid_via = 'bank' WHERE id = v_id;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_con = CONSTRAINT_NAME;
  END;
  IF v_state IS DISTINCT FROM '23514' OR v_con IS DISTINCT FROM 'medical_claims_paid_details_ck' THEN
    RAISE EXCEPTION 't137_workflow failed: paid without paid_on expected 23514 on medical_claims_paid_details_ck, got % on %: %',
      v_state, v_con, v_msg;
  END IF;

  UPDATE hr.medical_claims SET status = 'paid', paid_on = '2026-10-01', paid_via = 'bank', payment_ref = 'T137-PAY'
   WHERE id = v_id;

  -- A paid claim cannot change.
  v_state := NULL;
  BEGIN
    UPDATE hr.medical_claims SET payment_ref = 'T137-OTHER' WHERE id = v_id;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS DISTINCT FROM '23514' OR v_msg NOT LIKE '%can no longer change%' THEN
    RAISE EXCEPTION 't137_workflow failed: changing a paid claim expected 23514 "can no longer change", got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't137_workflow failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't137_workflow failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t137_workflow
