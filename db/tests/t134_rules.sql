-- t134_rules: for one claim type, a rule whose grade range and dates overlap an existing
-- rule fails (23P01 on medical_eligibility_rules_no_overlap); an overlapping grade range
-- with non-overlapping dates is accepted. hr.medical_rule_for picks the rule for the
-- grade held on the treatment date: grade 10 before a promotion on 2025-01-01 (rule
-- 'T134 grades 10-12', 5000 bps), grade 9 after it (rule 'T134 grades 1-9', 9000 bps).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't134_rules';

DO $$
DECLARE
  v_sa     uuid;
  v_maker  uuid;
  v_role   uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone   uuid;
  v_branch uuid;
  v_emp    uuid;
  v_scale  uuid;
  v_g10    uuid;
  v_g9     uuid;
  v_fix    uuid;
  v_type   uuid;
  v_rule   hr.medical_eligibility_rules;
  v_state  text;
  v_msg    text;
  v_con    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't134_rules failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T134-HO', 'T134 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T134-DV', 'T134 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T134-ZN', 'T134 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T134-BR', 'T134 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- A maker for the pay fixations (superadmin issues them).
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t134_maker', 'T134 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, r.id, true, r.resource_code = 'pay_fixation', false
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'pay_fixation');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t134_maker', 'T134 Maker', '$argon2id$t134') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T134-1', '1341', '1985-01-01', 'ssc', 'male', '2010-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2010-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2010-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  -- Grade 10 from 2020-01-01, grade 9 from 2025-01-01 (one-step test grades).
  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t134_scale', 'T134 Pay Scale', '2015-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 10, 2000000, 2000000) RETURNING id INTO v_g10;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 9, 2500000, 2500000) RETURNING id INTO v_g9;
  PERFORM hr.generate_grade_steps(v_g10);
  PERFORM hr.generate_grade_steps(v_g9);
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_emp, v_g10, 1, 2000000, 'initial', '2020-01-01') RETURNING id INTO v_fix;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_emp, v_g9, 1, 2500000, 'other', '2025-01-01') RETURNING id INTO v_fix;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;

  -- A test claim type with two rules (grades 10-12 and 1-9), both from 2000-01-01.
  INSERT INTO hr.medical_claim_types (claim_type_code, name_en)
  VALUES ('t134_type', 'T134 Claim Type') RETURNING id INTO v_type;
  INSERT INTO hr.medical_eligibility_rules (claim_type_id, grade_from, grade_to, covers, reimburse_bps,
                                            effective_from, remarks)
  VALUES (v_type, 10, 12, 'both', 5000, '2000-01-01', 'T134 grades 10-12'),
         (v_type, 1, 9, 'both', 9000, '2000-01-01', 'T134 grades 1-9');

  -- Overlap: grades 8-10 from 2020-01-01 overlaps both rules.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.medical_eligibility_rules (claim_type_id, grade_from, grade_to, covers, reimburse_bps, effective_from)
    VALUES (v_type, 8, 10, 'both', 7000, '2020-01-01');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_con = CONSTRAINT_NAME;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't134_rules failed: an overlapping rule was accepted';
  ELSIF v_state <> '23P01' OR v_con IS DISTINCT FROM 'medical_eligibility_rules_no_overlap' THEN
    RAISE EXCEPTION 't134_rules failed: overlap expected 23P01 on medical_eligibility_rules_no_overlap, got % on %: %',
      v_state, v_con, v_msg;
  END IF;

  -- Same grades, dates before both rules: accepted.
  INSERT INTO hr.medical_eligibility_rules (claim_type_id, grade_from, grade_to, covers, reimburse_bps,
                                            effective_from, effective_to)
  VALUES (v_type, 8, 10, 'both', 7000, '1990-01-01', '2000-01-01');

  -- Before the promotion: grade 10.
  v_rule := hr.medical_rule_for(v_emp, v_type, '2024-06-01');
  IF v_rule.id IS NULL OR v_rule.remarks IS DISTINCT FROM 'T134 grades 10-12' OR v_rule.reimburse_bps <> 5000 THEN
    RAISE EXCEPTION 't134_rules failed: on 2024-06-01 expected rule "T134 grades 10-12" (5000 bps), got % (%)',
      v_rule.remarks, v_rule.reimburse_bps;
  END IF;

  -- After the promotion: grade 9.
  v_rule := hr.medical_rule_for(v_emp, v_type, '2025-06-01');
  IF v_rule.id IS NULL OR v_rule.remarks IS DISTINCT FROM 'T134 grades 1-9' OR v_rule.reimburse_bps <> 9000 THEN
    RAISE EXCEPTION 't134_rules failed: on 2025-06-01 expected rule "T134 grades 1-9" (9000 bps), got % (%)',
      v_rule.remarks, v_rule.reimburse_bps;
  END IF;

  -- Before any pay fixation: no grade, no rule.
  v_rule := hr.medical_rule_for(v_emp, v_type, '2015-06-01');
  IF v_rule.id IS NOT NULL THEN
    RAISE EXCEPTION 't134_rules failed: on 2015-06-01 (no pay fixation) expected no rule, got %', v_rule.remarks;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't134_rules failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't134_rules failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t134_rules
