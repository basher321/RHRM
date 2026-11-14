-- t121_attendance: Tue 2026-11-03 .. Thu 2026-11-05 are processed as absent (no
-- punches); approving earned leave for those past days reprocesses them to 'leave'; a
-- future approved leave (today + 3) shows 'leave' after hr.process_attendance.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't121_attendance';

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
  v_earned  uuid;
  v_app     uuid;
  v_future  date := current_date + 3;
  v_d       date;
  v_status  text;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't121_attendance failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T121-HO', 'T121 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T121-DV', 'T121 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T121-ZN', 'T121 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T121-BR', 'T121 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t121_maker', 'T121 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create)
  SELECT v_role, r.id, true, r.resource_code = 'leave'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'leave');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t121_maker', 'T121 Maker', '$argon2id$t121') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T121-1', '1211', '1990-01-01', 'ssc', 'male', '2020-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2020-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2020-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
  SELECT id INTO v_earned FROM hr.leave_types WHERE leave_code = 'earned_full';
  INSERT INTO hr.leave_ledger (employee_id, leave_type_id, entry_date, entry_kind, entry_side, days_x100, remarks)
  VALUES (v_emp, v_earned, '2026-01-01', 'opening', 'credit', 3000, 'T121 opening');

  -- Past days processed as absent.
  FOR v_d IN SELECT g::date FROM generate_series(DATE '2026-11-03', DATE '2026-11-05', interval '1 day') AS g LOOP
    PERFORM hr.process_attendance(v_d, v_branch);
    SELECT day_status INTO v_status FROM hr.attendance_days WHERE employee_id = v_emp AND att_date = v_d;
    IF v_status IS DISTINCT FROM 'absent' THEN
      RAISE EXCEPTION 't121_attendance failed: % before the leave is %, expected absent', v_d, v_status;
    END IF;
  END LOOP;

  -- Approving the past leave reprocesses those days.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.leave_applications (employee_id, leave_type_id, from_date, to_date, reason)
  VALUES (v_emp, v_earned, '2026-11-03', '2026-11-05', 'T121 past leave') RETURNING id INTO v_app;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.leave_applications SET status = 'approved' WHERE id = v_app;
  FOR v_d IN SELECT g::date FROM generate_series(DATE '2026-11-03', DATE '2026-11-05', interval '1 day') AS g LOOP
    SELECT day_status INTO v_status FROM hr.attendance_days WHERE employee_id = v_emp AND att_date = v_d;
    IF v_status IS DISTINCT FROM 'leave' THEN
      RAISE EXCEPTION 't121_attendance failed: % after approving the leave is %, expected leave', v_d, v_status;
    END IF;
  END LOOP;

  -- A future approved leave shows 'leave' once the day is processed.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.leave_applications (employee_id, leave_type_id, from_date, to_date, reason)
  VALUES (v_emp, v_earned, v_future, v_future, 'T121 future leave') RETURNING id INTO v_app;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.leave_applications SET status = 'approved' WHERE id = v_app;
  PERFORM hr.process_attendance(v_future, v_branch);
  SELECT day_status INTO v_status FROM hr.attendance_days WHERE employee_id = v_emp AND att_date = v_future;
  IF v_status IS DISTINCT FROM 'leave' THEN
    RAISE EXCEPTION 't121_attendance failed: the approved future day % processed as %, expected leave', v_future, v_status;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't121_attendance failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't121_attendance failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t121_attendance
