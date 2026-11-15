-- t162_encash_pay: earned balance 600 days and basic Tk 50,000 (test scale): an approved
-- encashment of 540 days (54000) is paid. A user without approve on superannuation
-- cannot pay it (42501 "needs approve on superannuation"); superadmin pays it with
-- paid_on, payment_ref and the paying office, and despatch_no 'DSP-...' and
-- despatch_date are filled. v_leave_encashment_register shows months_due '18.00', the
-- despatch number and status 'paid'.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't162_encash_pay';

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
  v_row     hr.leave_encashments%ROWTYPE;
  v_reg     record;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't162_encash_pay failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T162-HO', 'T162 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T162-DV', 'T162 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T162-ZN', 'T162 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T162-BR', 'T162 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- Maker: create on leave and pay_fixation, view on employee_records; nothing on
  -- superannuation.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t162_maker', 'T162 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create)
  SELECT v_role, r.id, true, r.resource_code <> 'employee_records'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'leave', 'pay_fixation');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t162_maker', 'T162 Maker', '$argon2id$t162') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T162-1', '1621', '1966-01-01', 'ssc', 'male', '1990-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_names (employee_id, name_en, father_name_en, mother_name_en, effective_from)
  VALUES (v_emp, 'T162 Employee', 'T162 Father', 'T162 Mother', '1990-01-01');
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '1990-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '1990-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  -- Basic Tk 50,000.
  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t162_scale', 'T162 Pay Scale', '2020-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 1, 5000000, 5000000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_emp, v_grade, 1, 5000000, 'initial', '2020-01-01') RETURNING id INTO v_fix;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;

  -- 600 days earned; a 540-day encashment approved by a second user.
  SELECT id INTO v_earned FROM hr.leave_types WHERE leave_code = 'earned_full';
  INSERT INTO hr.leave_ledger (employee_id, leave_type_id, entry_date, entry_kind, entry_side, days_x100, remarks)
  VALUES (v_emp, v_earned, '2026-01-01', 'opening', 'credit', 60000, 'T162 opening');
  PERFORM set_config('app.user_id', v_maker::text, true);
  v_enc := hr.propose_leave_encashment(v_emp, '2026-11-01');
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.leave_encashments SET status = 'approved' WHERE id = v_enc;

  -- Paying without approve on superannuation fails.
  PERFORM set_config('app.user_id', v_maker::text, true);
  v_state := NULL;
  BEGIN
    UPDATE hr.leave_encashments
       SET status = 'paid', paid_on = '2026-11-10', payment_ref = 'T162-PAY', paying_office_id = v_branch
     WHERE id = v_enc;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't162_encash_pay failed: a user without approve on superannuation paid the encashment';
  ELSIF v_state <> '42501' OR v_msg NOT LIKE '%needs approve on superannuation%' THEN
    RAISE EXCEPTION 't162_encash_pay failed: unauthorised payment expected 42501 "needs approve on superannuation", got %: %',
      v_state, v_msg;
  END IF;

  -- Superadmin pays it with despatch details.
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.leave_encashments
     SET status = 'paid', paid_on = '2026-11-10', payment_ref = 'T162-PAY', paying_office_id = v_branch
   WHERE id = v_enc;
  SELECT * INTO v_row FROM hr.leave_encashments WHERE id = v_enc;
  IF v_row.status <> 'paid' OR v_row.days_x100 <> 54000 OR v_row.despatch_no IS NULL
     OR v_row.despatch_no NOT LIKE 'DSP-%' OR v_row.despatch_date IS NULL OR v_row.paid_on <> '2026-11-10'
     OR v_row.payment_ref <> 'T162-PAY' OR v_row.paying_office_id IS DISTINCT FROM v_branch THEN
    RAISE EXCEPTION 't162_encash_pay failed: paid row status % days % despatch % / % paid_on % ref % office %',
      v_row.status, v_row.days_x100, v_row.despatch_no, v_row.despatch_date, v_row.paid_on, v_row.payment_ref,
      v_row.paying_office_id;
  END IF;

  -- The register shows 18.00 months due.
  SELECT * INTO v_reg FROM hr.v_leave_encashment_register r WHERE r.encashment_id = v_enc;
  IF v_reg.months_due IS DISTINCT FROM '18.00' OR v_reg.despatch_no IS DISTINCT FROM v_row.despatch_no
     OR v_reg.status IS DISTINCT FROM 'paid' OR v_reg.name_en IS DISTINCT FROM 'T162 Employee' THEN
    RAISE EXCEPTION 't162_encash_pay failed: register months_due % despatch % status % name %, expected 18.00 % paid T162 Employee',
      v_reg.months_due, v_reg.despatch_no, v_reg.status, v_reg.name_en, v_row.despatch_no;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't162_encash_pay failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't162_encash_pay failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t162_encash_pay
