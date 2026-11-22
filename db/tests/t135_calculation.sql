-- t135_calculation: claims of Tk 50,000 (5000000 poisha) treated 2026-08-01 under rules
-- at 8000 bps check out at:
--   no caps                                                  -> 4000000;
--   max_per_claim Tk 30,000                                  -> 3000000;
--   max_per_year Tk 40,000 with Tk 20,000 approved this year -> 2000000.
-- After that claim is approved too, a further claim under the same yearly cap gets 0 and
-- its calc_note names the yearly cap.
-- Submitter, checker and approver are three different users.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't135_calculation';

DO $$
DECLARE
  v_sa     uuid;
  v_sub    uuid;
  v_chk    uuid;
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
  v_t_none uuid;
  v_t_clm  uuid;
  v_t_year uuid;
  v_id     uuid;
  v_amt    bigint;
  v_note   text;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't135_calculation failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T135-HO', 'T135 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T135-DV', 'T135 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T135-ZN', 'T135 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T135-BR', 'T135 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- Submitter (also makes the pay fixation) and checker; superadmin approves.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t135_staff', 'T135 Staff') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, r.resource_code <> 'employee_records', r.resource_code = 'medical_claims', false
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'pay_fixation', 'medical_claims');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t135_sub', 'T135 Submitter', '$argon2id$t135a') RETURNING id INTO v_sub;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t135_chk', 'T135 Checker', '$argon2id$t135b') RETURNING id INTO v_chk;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_sub, v_role, 'all_offices'), (v_chk, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T135-1', '1351', '1985-01-01', 'ssc', 'male', '2010-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2010-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2010-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t135_scale', 'T135 Pay Scale', '2015-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 9, 2500000, 2500000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);
  PERFORM set_config('app.user_id', v_sub::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_emp, v_grade, 1, 2500000, 'initial', '2020-01-01') RETURNING id INTO v_fix;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;

  -- Three test claim types at 8000 bps: no caps, per-claim cap, yearly cap.
  INSERT INTO hr.medical_claim_types (claim_type_code, name_en) VALUES ('t135_none', 'T135 No caps') RETURNING id INTO v_t_none;
  INSERT INTO hr.medical_claim_types (claim_type_code, name_en) VALUES ('t135_claim', 'T135 Claim cap') RETURNING id INTO v_t_clm;
  INSERT INTO hr.medical_claim_types (claim_type_code, name_en) VALUES ('t135_year', 'T135 Year cap') RETURNING id INTO v_t_year;
  INSERT INTO hr.medical_eligibility_rules (claim_type_id, grade_from, grade_to, covers, reimburse_bps,
                                            max_per_claim_poisha, max_per_year_poisha, effective_from)
  VALUES (v_t_none, 1, 20, 'both', 8000, NULL,    NULL,    '2000-01-01'),
         (v_t_clm,  1, 20, 'both', 8000, 3000000, NULL,    '2000-01-01'),
         (v_t_year, 1, 20, 'both', 8000, NULL,    4000000, '2000-01-01');

  -- Case 1: no caps.
  PERFORM set_config('app.user_id', v_sub::text, true);
  INSERT INTO hr.medical_claims (employee_id, claim_type_id, patient_kind, patient_name, treatment_from,
                                 treatment_to, claimed_amount_poisha)
  VALUES (v_emp, v_t_none, 'self', 'T135 Patient', '2026-08-01', '2026-08-01', 5000000) RETURNING id INTO v_id;
  PERFORM set_config('app.user_id', v_chk::text, true);
  UPDATE hr.medical_claims SET status = 'checked' WHERE id = v_id;
  SELECT eligible_amount_poisha INTO v_amt FROM hr.medical_claims WHERE id = v_id;
  IF v_amt IS DISTINCT FROM 4000000 THEN
    RAISE EXCEPTION 't135_calculation failed: no caps gave %, expected 4000000', v_amt;
  END IF;

  -- Case 2: per-claim cap Tk 30,000.
  PERFORM set_config('app.user_id', v_sub::text, true);
  INSERT INTO hr.medical_claims (employee_id, claim_type_id, patient_kind, patient_name, treatment_from,
                                 treatment_to, claimed_amount_poisha)
  VALUES (v_emp, v_t_clm, 'self', 'T135 Patient', '2026-08-01', '2026-08-01', 5000000) RETURNING id INTO v_id;
  PERFORM set_config('app.user_id', v_chk::text, true);
  UPDATE hr.medical_claims SET status = 'checked' WHERE id = v_id;
  SELECT eligible_amount_poisha, calc_note INTO v_amt, v_note FROM hr.medical_claims WHERE id = v_id;
  IF v_amt IS DISTINCT FROM 3000000 OR v_note NOT LIKE '%per-claim cap%' THEN
    RAISE EXCEPTION 't135_calculation failed: per-claim cap gave % (%), expected 3000000 naming the per-claim cap', v_amt, v_note;
  END IF;

  -- Case 3: yearly cap Tk 40,000 after Tk 20,000 approved this fiscal year.
  -- The first claim: Tk 25,000 x 80% = Tk 20,000, checked and approved.
  PERFORM set_config('app.user_id', v_sub::text, true);
  INSERT INTO hr.medical_claims (employee_id, claim_type_id, patient_kind, patient_name, treatment_from,
                                 treatment_to, claimed_amount_poisha)
  VALUES (v_emp, v_t_year, 'self', 'T135 Patient', '2026-07-15', '2026-07-15', 2500000) RETURNING id INTO v_id;
  PERFORM set_config('app.user_id', v_chk::text, true);
  UPDATE hr.medical_claims SET status = 'checked' WHERE id = v_id;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.medical_claims SET status = 'approved' WHERE id = v_id;

  PERFORM set_config('app.user_id', v_sub::text, true);
  INSERT INTO hr.medical_claims (employee_id, claim_type_id, patient_kind, patient_name, treatment_from,
                                 treatment_to, claimed_amount_poisha)
  VALUES (v_emp, v_t_year, 'self', 'T135 Patient', '2026-08-01', '2026-08-01', 5000000) RETURNING id INTO v_id;
  PERFORM set_config('app.user_id', v_chk::text, true);
  UPDATE hr.medical_claims SET status = 'checked' WHERE id = v_id;
  SELECT eligible_amount_poisha, calc_note INTO v_amt, v_note FROM hr.medical_claims WHERE id = v_id;
  IF v_amt IS DISTINCT FROM 2000000 OR v_note NOT LIKE '%yearly cap%' THEN
    RAISE EXCEPTION 't135_calculation failed: yearly cap gave % (%), expected 2000000 naming the yearly cap', v_amt, v_note;
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.medical_claims SET status = 'approved' WHERE id = v_id;

  -- Capped out: Tk 40,000 already approved; another claim's preview is 0.
  PERFORM set_config('app.user_id', v_sub::text, true);
  INSERT INTO hr.medical_claims (employee_id, claim_type_id, patient_kind, patient_name, treatment_from,
                                 treatment_to, claimed_amount_poisha)
  VALUES (v_emp, v_t_year, 'self', 'T135 Patient', '2026-09-01', '2026-09-01', 1000000) RETURNING id INTO v_id;
  v_amt := hr.calculate_medical_claim(v_id);
  SELECT calc_note INTO v_note FROM hr.medical_claims WHERE id = v_id;
  IF v_amt IS DISTINCT FROM 0 OR v_note NOT LIKE '%yearly cap 4000000 applied%' THEN
    RAISE EXCEPTION 't135_calculation failed: capped-out claim gave % (%), expected 0 naming the yearly cap', v_amt, v_note;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't135_calculation failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't135_calculation failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t135_calculation
