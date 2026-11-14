-- t111_exemption: on Tuesday 2026-11-10 with no punches, an approved tour gives 'tour';
-- an unapproved tour gives 'absent'; the creator (who also holds approve) cannot approve
-- their own exemption (23514 "creator cannot approve").
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't111_exemption';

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
  v_e1      uuid;
  v_e2      uuid;
  v_id      uuid;
  v_x1      uuid;
  v_x2      uuid;
  v_status  text;
  v_appr    uuid;
  i         int;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't111_exemption failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T111-HO', 'T111 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T111-DV', 'T111 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T111-ZN', 'T111 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T111-BR', 'T111 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- The maker also holds approve, so the creator rule itself is tested.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t111_maker', 'T111 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, r.resource_code = 'attendance', r.resource_code = 'attendance',
         r.resource_code = 'attendance'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'attendance');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t111_maker', 'T111 Maker', '$argon2id$t111') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  FOR i IN 1..2 LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T111-' || i, '111' || i, '1990-01-01', 'ssc', 'male', '2020-01-01', v_branch) RETURNING id INTO v_id;
    IF i = 1 THEN v_e1 := v_id; ELSE v_e2 := v_id; END IF;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, v_branch, d.id, p.id, 'appointment', '2020-01-01'
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '2020-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
  END LOOP;

  -- The maker records a tour for each employee.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.attendance_exemptions (employee_id, exemption_kind, from_date, to_date, reason)
  VALUES (v_e1, 'tour', '2026-11-10', '2026-11-10', 'T111 tour 1') RETURNING id INTO v_x1;
  INSERT INTO hr.attendance_exemptions (employee_id, exemption_kind, from_date, to_date, reason)
  VALUES (v_e2, 'tour', '2026-11-10', '2026-11-10', 'T111 tour 2') RETURNING id INTO v_x2;

  -- The creator cannot approve.
  v_state := NULL;
  BEGIN
    UPDATE hr.attendance_exemptions SET approved_by = v_maker WHERE id = v_x1;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't111_exemption failed: the creator approved their own exemption';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%creator cannot approve%' THEN
    RAISE EXCEPTION 't111_exemption failed: creator approving expected 23514 "creator cannot approve", got %: %', v_state, v_msg;
  END IF;

  -- Another user approves the first exemption only.
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.attendance_exemptions SET approved_by = v_sa WHERE id = v_x1;
  SELECT approved_by INTO v_appr FROM hr.attendance_exemptions WHERE id = v_x1;
  IF v_appr IS DISTINCT FROM v_sa THEN
    RAISE EXCEPTION 't111_exemption failed: the approved exemption has approved_by %, expected superadmin', v_appr;
  END IF;

  PERFORM hr.process_attendance('2026-11-10', v_branch);
  SELECT day_status INTO v_status FROM hr.attendance_days WHERE employee_id = v_e1 AND att_date = '2026-11-10';
  IF v_status IS DISTINCT FROM 'tour' THEN
    RAISE EXCEPTION 't111_exemption failed: the approved tour gave %, expected tour', v_status;
  END IF;
  SELECT day_status INTO v_status FROM hr.attendance_days WHERE employee_id = v_e2 AND att_date = '2026-11-10';
  IF v_status IS DISTINCT FROM 'absent' THEN
    RAISE EXCEPTION 't111_exemption failed: the unapproved tour gave %, expected absent', v_status;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't111_exemption failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't111_exemption failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t111_exemption
