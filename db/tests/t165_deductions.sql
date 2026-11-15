-- t165_deductions: the t164 case (gratuity 722947500) for an employee with an audit
-- liability of 500000, 100000 recovered: proposing adds one 'audit_liability' line of
-- 400000 referencing '<audit_no> para 1', gratuity_deductions becomes 400000 and
-- gratuity_net 722547500, and the self payee's gratuity amount follows; a manual 'other'
-- line of 722547501 (more than the gratuity left) fails (23514 on
-- retirement_cases_gratuity_net_poisha_check).
-- Needs step 17 (hr.audits, hr.audit_observations, hr.observation_persons).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't165_deductions';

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
  v_audit   uuid;
  v_obs     uuid;
  v_audit_no text;
  v_from    date;
  v_row     hr.retirement_cases%ROWTYPE;
  v_count   integer;
  v_amount  bigint;
  v_state   text;
  v_msg     text;
  v_con     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't165_deductions failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T165-HO', 'T165 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T165-DV', 'T165 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T165-ZN', 'T165 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T165-BR', 'T165 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  UPDATE hr.pension_service_slabs SET effective_to = effective_from + 1 WHERE effective_to IS NULL;
  SELECT coalesce(max(effective_to), DATE '2000-01-01') INTO v_from FROM hr.pension_service_slabs;
  INSERT INTO hr.pension_service_slabs (min_years, max_years, gross_pension_bps, is_provisional, effective_from)
  VALUES (25, NULL, 9000, false, v_from);

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t165_maker', 'T165 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, r2.id, true, r2.resource_code <> 'employee_records', r2.resource_code = 'superannuation'
    FROM hr.resources r2
   WHERE r2.resource_code IN ('employee_records', 'superannuation', 'service_events', 'pay_fixation');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t165_maker', 'T165 Maker', '$argon2id$t165') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T165-1', '1651', '1975-01-01', 'ssc', 'male', '1995-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '1995-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '1995-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t165_scale', 'T165 Pay Scale', '2020-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 1, 6985000, 6985000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_emp, v_grade, 1, 6985000, 'initial', '2020-01-01') RETURNING id INTO v_fix;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;

  -- Audit liability 500000, 100000 recovered (superadmin: audit_observations create).
  INSERT INTO hr.audits (audit_kind, audited_office_id, auditor_text, period_from, period_to, report_received_on)
  VALUES ('special', v_branch, 'T165 Special Audit', '2025-01-01', '2025-12-31', '2026-02-01')
  RETURNING id, audit_no INTO v_audit, v_audit_no;
  INSERT INTO hr.audit_observations (audit_id, source_kind, para_no, raised_by_kind, raised_by_office_id,
                                     concerned_office_id, title, description, irregularity_amount_poisha)
  VALUES (v_audit, 'audit_para', '1', 'icc', v_div, v_branch, 'T165 para 1', 'T165 shortage', 500000)
  RETURNING id INTO v_obs;
  INSERT INTO hr.observation_persons (observation_id, employee_id, person_role, liability_amount_poisha,
                                      liability_recovered_poisha)
  VALUES (v_obs, v_emp, 'responsible', 500000, 100000);

  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.separations (order_date, employee_id, separation_kind, effective_date, reason)
  VALUES ('2026-06-15', v_emp, 'resigned', '2026-07-01', 'T165 separation') RETURNING id INTO v_sep;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.separations SET status = 'issued' WHERE id = v_sep;

  -- The liability becomes a deduction line and lowers the net.
  PERFORM set_config('app.user_id', v_maker::text, true);
  v_case := hr.propose_retirement_case(v_emp, 'retirement', v_branch);
  SELECT count(*), max(d.amount_poisha) INTO v_count, v_amount
    FROM hr.retirement_case_deductions d
   WHERE d.case_id = v_case AND d.deduction_kind = 'audit_liability'
     AND d.reference = v_audit_no || ' para 1';
  IF v_count <> 1 OR v_amount <> 400000 THEN
    RAISE EXCEPTION 't165_deductions failed: % audit_liability lines (amount %) referencing "% para 1", expected 1 of 400000',
      v_count, v_amount, v_audit_no;
  END IF;
  SELECT * INTO v_row FROM hr.retirement_cases WHERE id = v_case;
  IF v_row.gratuity_gross_poisha <> 722947500 OR v_row.gratuity_deductions_poisha <> 400000
     OR v_row.gratuity_net_poisha <> 722547500 THEN
    RAISE EXCEPTION 't165_deductions failed: gross % deductions % net %, expected 722947500 400000 722547500',
      v_row.gratuity_gross_poisha, v_row.gratuity_deductions_poisha, v_row.gratuity_net_poisha;
  END IF;
  SELECT max(p.amount_poisha) INTO v_amount
    FROM hr.retirement_case_payees p WHERE p.case_id = v_case AND p.benefit = 'gratuity';
  IF v_amount IS DISTINCT FROM 722547500 THEN
    RAISE EXCEPTION 't165_deductions failed: the gratuity payee gets %, expected the net 722547500', v_amount;
  END IF;

  -- A manual deduction above the gratuity left fails.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.retirement_case_deductions (case_id, deduction_kind, amount_poisha, reference)
    VALUES (v_case, 'other', 722547501, 'T165 too large');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_con = CONSTRAINT_NAME;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't165_deductions failed: deductions above the gratuity were accepted';
  ELSIF v_state <> '23514' OR v_con IS DISTINCT FROM 'retirement_cases_gratuity_net_poisha_check' THEN
    RAISE EXCEPTION 't165_deductions failed: over-deduction expected 23514 on retirement_cases_gratuity_net_poisha_check, got % on %: %',
      v_state, v_con, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't165_deductions failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't165_deductions failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t165_deductions
