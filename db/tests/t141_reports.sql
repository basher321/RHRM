-- t141_reports: hr.v_medical_claims_by_year counts approved and paid claims only, per
-- fiscal year. Fiscal year 2025 (treated 2025-09-01): approved Tk 1,000 and paid
-- Tk 2,000, plus a submitted Tk 500 and a rejected Tk 700 that are left out -> 2 claims,
-- claimed 300000, passed 300000. Fiscal year 2026 (treated 2026-08-01): one approved
-- Tk 3,000 -> 1 claim, 300000.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't141_reports';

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
  v_type   uuid;
  v_id     uuid;
  r        record;
  v_n      integer;
  v_claims integer;
  v_cl     bigint;
  v_pa     bigint;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't141_reports failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T141-HO', 'T141 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T141-DV', 'T141 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T141-ZN', 'T141 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T141-BR', 'T141 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t141_staff', 'T141 Staff') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r2.id, true, r2.resource_code <> 'employee_records', r2.resource_code = 'medical_claims', false
    FROM hr.resources r2 WHERE r2.resource_code IN ('employee_records', 'pay_fixation', 'medical_claims');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t141_sub', 'T141 Submitter', '$argon2id$t141a') RETURNING id INTO v_sub;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t141_chk', 'T141 Checker', '$argon2id$t141b') RETURNING id INTO v_chk;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_sub, v_role, 'all_offices'), (v_chk, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T141-1', '1411', '1985-01-01', 'ssc', 'male', '2010-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2010-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2010-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t141_scale', 'T141 Pay Scale', '2015-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 9, 2500000, 2500000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);
  PERFORM set_config('app.user_id', v_sub::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_emp, v_grade, 1, 2500000, 'initial', '2020-01-01') RETURNING id INTO v_fix;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;

  INSERT INTO hr.medical_claim_types (claim_type_code, name_en) VALUES ('t141_type', 'T141 Type') RETURNING id INTO v_type;
  INSERT INTO hr.medical_eligibility_rules (claim_type_id, grade_from, grade_to, covers, reimburse_bps, effective_from)
  VALUES (v_type, 1, 20, 'both', 10000, '2000-01-01');

  FOR r IN
    SELECT * FROM (VALUES
      (DATE '2025-09-01', 100000::bigint, 'approved'),
      (DATE '2025-09-01', 200000,         'paid'),
      (DATE '2025-09-01',  50000,         'submitted'),
      (DATE '2025-09-01',  70000,         'rejected'),
      (DATE '2026-08-01', 300000,         'approved')
    ) AS x (t_date, amount, target)
  LOOP
    PERFORM set_config('app.user_id', v_sub::text, true);
    INSERT INTO hr.medical_claims (employee_id, claim_type_id, patient_kind, patient_name, treatment_from,
                                   treatment_to, claimed_amount_poisha)
    VALUES (v_emp, v_type, 'self', 'T141 Patient', r.t_date, r.t_date, r.amount) RETURNING id INTO v_id;
    PERFORM set_config('app.user_id', v_chk::text, true);
    IF r.target = 'rejected' THEN
      UPDATE hr.medical_claims SET status = 'rejected', reject_reason = 'T141 no bills' WHERE id = v_id;
    ELSIF r.target <> 'submitted' THEN
      UPDATE hr.medical_claims SET status = 'checked' WHERE id = v_id;
      PERFORM set_config('app.user_id', v_sa::text, true);
      UPDATE hr.medical_claims SET status = 'approved' WHERE id = v_id;
      IF r.target = 'paid' THEN
        UPDATE hr.medical_claims SET status = 'paid', paid_on = '2025-10-01', paid_via = 'payroll' WHERE id = v_id;
      END IF;
    END IF;
  END LOOP;

  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT count(*) INTO v_n FROM hr.v_medical_claims_by_year WHERE employee_id = v_emp;
  IF v_n <> 2 THEN
    RAISE EXCEPTION 't141_reports failed: % summary rows, expected 2 (fiscal years 2025 and 2026)', v_n;
  END IF;
  SELECT claims, claimed_total_poisha, passed_total_poisha INTO v_claims, v_cl, v_pa
    FROM hr.v_medical_claims_by_year WHERE employee_id = v_emp AND fiscal_year = 2025;
  IF v_claims IS DISTINCT FROM 2 OR v_cl IS DISTINCT FROM 300000 OR v_pa IS DISTINCT FROM 300000 THEN
    RAISE EXCEPTION 't141_reports failed: fiscal year 2025 gives % claims, claimed %, passed %; expected 2, 300000, 300000',
      v_claims, v_cl, v_pa;
  END IF;
  SELECT claims, claimed_total_poisha, passed_total_poisha INTO v_claims, v_cl, v_pa
    FROM hr.v_medical_claims_by_year WHERE employee_id = v_emp AND fiscal_year = 2026;
  IF v_claims IS DISTINCT FROM 1 OR v_cl IS DISTINCT FROM 300000 OR v_pa IS DISTINCT FROM 300000 THEN
    RAISE EXCEPTION 't141_reports failed: fiscal year 2026 gives % claims, claimed %, passed %; expected 1, 300000, 300000',
      v_claims, v_cl, v_pa;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't141_reports failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't141_reports failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t141_reports
