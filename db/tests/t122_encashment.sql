-- t122_encashment: earned balance 600 days and basic Tk 50,000 (a test pay scale with a
-- single 5000000-poisha step, since Tk 50,000 is not a step of the current scale): the
-- proposal gives days_x100 54000 (540-day limit) and amount 90000000 poisha
-- (Tk 9,00,000); approval writes an 'encashed' debit of 54000; a second approved
-- encashment fails (23505 on leave_encashments_one_approved_uq).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't122_encashment';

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
  v_earned  uuid;
  v_enc     uuid;
  v_enc2    uuid;
  v_row     hr.leave_encashments%ROWTYPE;
  v_state   text;
  v_msg     text;
  v_con     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't122_encashment failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T122-HO', 'T122 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T122-DV', 'T122 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T122-ZN', 'T122 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T122-BR', 'T122 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- Maker: create on leave and pay_fixation.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t122_maker', 'T122 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create)
  SELECT v_role, r.id, true, r.resource_code <> 'employee_records'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'leave', 'pay_fixation');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t122_maker', 'T122 Maker', '$argon2id$t122') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T122-1', '1221', '1966-01-01', 'ssc', 'male', '1990-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '1990-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '1990-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  -- Basic Tk 50,000: a test scale whose grade has one step of 5000000 poisha.
  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t122_scale', 'T122 Pay Scale', '2020-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 1, 5000000, 5000000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_emp, v_grade, 1, 5000000, 'initial', '2020-01-01') RETURNING id INTO v_fix;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;

  -- Earned balance of 600 days.
  SELECT id INTO v_earned FROM hr.leave_types WHERE leave_code = 'earned_full';
  INSERT INTO hr.leave_ledger (employee_id, leave_type_id, entry_date, entry_kind, entry_side, days_x100, remarks)
  VALUES (v_emp, v_earned, '2026-01-01', 'opening', 'credit', 60000, 'T122 opening');

  -- Proposal.
  PERFORM set_config('app.user_id', v_maker::text, true);
  v_enc := hr.propose_leave_encashment(v_emp, '2026-11-01');
  SELECT * INTO v_row FROM hr.leave_encashments WHERE id = v_enc;
  IF v_row.status <> 'draft' OR v_row.balance_before_x100 <> 60000 OR v_row.days_x100 <> 54000
     OR v_row.basic_poisha <> 5000000 OR v_row.amount_poisha <> 90000000 THEN
    RAISE EXCEPTION 't122_encashment failed: proposal is % balance % days % basic % amount %, expected draft 60000 54000 5000000 90000000',
      v_row.status, v_row.balance_before_x100, v_row.days_x100, v_row.basic_poisha, v_row.amount_poisha;
  END IF;

  -- Approval writes the 'encashed' debit.
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.leave_encashments SET status = 'approved' WHERE id = v_enc;
  IF NOT EXISTS (SELECT 1 FROM hr.leave_ledger l
                  WHERE l.encashment_id = v_enc AND l.entry_kind = 'encashed' AND l.entry_side = 'debit'
                    AND l.days_x100 = 54000 AND l.entry_date = '2026-11-01') THEN
    RAISE EXCEPTION 't122_encashment failed: approval wrote no encashed debit of 54000';
  END IF;

  -- A second approved encashment fails.
  PERFORM set_config('app.user_id', v_maker::text, true);
  v_enc2 := hr.propose_leave_encashment(v_emp, '2026-11-02');
  PERFORM set_config('app.user_id', v_sa::text, true);
  v_state := NULL;
  BEGIN
    UPDATE hr.leave_encashments SET status = 'approved' WHERE id = v_enc2;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_con = CONSTRAINT_NAME;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't122_encashment failed: a second encashment was approved';
  ELSIF v_state <> '23505' OR v_con IS DISTINCT FROM 'leave_encashments_one_approved_uq' THEN
    RAISE EXCEPTION 't122_encashment failed: second approval expected 23505 on leave_encashments_one_approved_uq, got % on %: %',
      v_state, v_con, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't122_encashment failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't122_encashment failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t122_encashment
