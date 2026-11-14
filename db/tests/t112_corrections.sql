-- t112_corrections: an employee (self-service user linked to their record) with a single
-- 09:00 punch on Tuesday 2026-11-10 has missing_out; they submit a correction with
-- requested_out 17:00; they cannot approve it (42501 "needs approve on attendance"); a
-- supervisor approves; the day becomes manual with last_out 17:00 local, missing_out
-- false, worked 480, present; processing the day again keeps it unchanged.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't112_corrections';

DO $$
DECLARE
  v_sa      uuid;
  v_self    uuid;
  v_super   uuid;
  v_role    uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_zone    uuid;
  v_branch  uuid;
  v_emp     uuid;
  v_corr    uuid;
  v_day     hr.attendance_days%ROWTYPE;
  v_before  text;
  v_after   text;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't112_corrections failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T112-HO', 'T112 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T112-DV', 'T112 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T112-ZN', 'T112 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T112-BR', 'T112 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T112-1', '1121', '1990-01-01', 'ssc', 'female', '2020-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2020-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2020-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
  INSERT INTO hr.employee_device_ids (employee_id, device_kind, enrol_id, valid_from)
  VALUES (v_emp, 'biometric', 'T112-ENR-1', '2026-01-01');

  -- The employee's own self-service user.
  INSERT INTO hr.app_users (username, display_name, password_hash, employee_id)
  VALUES ('t112_self', 'T112 Employee', '$argon2id$t112s', v_emp) RETURNING id INTO v_self;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind)
  SELECT v_self, r.id, 'own_record' FROM hr.roles r WHERE r.role_code = 'employee_self_service';

  -- A supervisor with view, edit and approve on attendance.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t112_supervisor', 'T112 Supervisor') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, false, r.resource_code = 'attendance', r.resource_code = 'attendance'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'attendance');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t112_supervisor', 'T112 Supervisor', '$argon2id$t112v') RETURNING id INTO v_super;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_super, v_role, 'all_offices');

  -- A single punch: missing out.
  PERFORM hr.import_punches('t112', NULL, jsonb_build_array(
    jsonb_build_object('device_kind', 'biometric', 'enrol_id', 'T112-ENR-1', 'punched_at', '2026-11-10 09:00+06')));
  PERFORM hr.process_attendance('2026-11-10', v_branch);
  SELECT * INTO v_day FROM hr.attendance_days WHERE employee_id = v_emp AND att_date = '2026-11-10';
  IF v_day.missing_out IS DISTINCT FROM true THEN
    RAISE EXCEPTION 't112_corrections failed: a single punch did not give missing_out';
  END IF;

  -- The employee submits a correction for the missing out-punch.
  PERFORM set_config('app.user_id', v_self::text, true);
  INSERT INTO hr.attendance_corrections (employee_id, att_date, requested_out, reason)
  VALUES (v_emp, '2026-11-10', '17:00', 'T112 forgot to punch out') RETURNING id INTO v_corr;

  -- ...and cannot approve it.
  v_state := NULL;
  BEGIN
    UPDATE hr.attendance_corrections SET status = 'approved' WHERE id = v_corr;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't112_corrections failed: the employee approved their own correction';
  ELSIF v_state <> '42501' OR v_msg NOT LIKE '%needs approve on attendance%' THEN
    RAISE EXCEPTION 't112_corrections failed: employee approving expected 42501 "needs approve on attendance", got %: %', v_state, v_msg;
  END IF;

  -- The supervisor approves.
  PERFORM set_config('app.user_id', v_super::text, true);
  UPDATE hr.attendance_corrections SET status = 'approved', decision_note = 'T112 ok' WHERE id = v_corr;
  SELECT * INTO v_day FROM hr.attendance_days WHERE employee_id = v_emp AND att_date = '2026-11-10';
  IF v_day.is_manual IS DISTINCT FROM true
     OR (v_day.last_out AT TIME ZONE 'Asia/Dhaka')::time IS DISTINCT FROM time '17:00'
     OR (v_day.first_in AT TIME ZONE 'Asia/Dhaka')::time IS DISTINCT FROM time '09:00'
     OR v_day.missing_out IS DISTINCT FROM false OR v_day.worked_minutes IS DISTINCT FROM 480
     OR v_day.day_status IS DISTINCT FROM 'present' THEN
    RAISE EXCEPTION 't112_corrections failed: after approval manual % in % out % missing_out % worked % status %',
      v_day.is_manual, v_day.first_in, v_day.last_out, v_day.missing_out, v_day.worked_minutes, v_day.day_status;
  END IF;

  -- Reprocessing keeps the manual row.
  SELECT d::text INTO v_before FROM hr.attendance_days d WHERE d.employee_id = v_emp AND d.att_date = '2026-11-10';
  PERFORM hr.process_attendance('2026-11-10', v_branch);
  SELECT d::text INTO v_after FROM hr.attendance_days d WHERE d.employee_id = v_emp AND d.att_date = '2026-11-10';
  IF v_after IS DISTINCT FROM v_before THEN
    RAISE EXCEPTION 't112_corrections failed: reprocessing changed the manual row';
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't112_corrections failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't112_corrections failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t112_corrections
