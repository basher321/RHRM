-- t130_attendance: a batch on Tue 2026-11-03 .. Thu 2026-11-05 (past). Releasing the
-- trainee creates an approved 'training' exemption linked to the nomination (approved by
-- the releasing user); processing 2026-11-03 gives 'training'; withdrawing the released
-- trainee sets revoked_at and the reprocessed day is 'absent' (no punches).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't130_attendance';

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
  v_course  uuid;
  v_rti     uuid;
  v_batch   uuid;
  v_nom     uuid;
  v_ex      hr.attendance_exemptions%ROWTYPE;
  v_status  text;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't130_attendance failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T130-HO', 'T130 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T130-DV', 'T130 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T130-ZN', 'T130 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T130-BR', 'T130 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t130_maker', 'T130 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, r.id, true, r.resource_code = 'training', r.resource_code = 'training'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'training');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t130_maker', 'T130 Maker', '$argon2id$t130') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T130-1', '1301', '1990-01-01', 'ssc', 'male', '2020-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2020-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2020-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  INSERT INTO hr.training_courses (course_code, title_en, trainee_level)
  VALUES ('T130-C1', 'T130 Course', 'all') RETURNING id INTO v_course;
  SELECT id INTO v_rti FROM hr.training_institutes WHERE institute_code = 'rti';

  -- Batch made by the maker; the superadmin confirms and issues the order.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.training_batches (batch_code, course_id, institute_id, delivery, start_date, end_date, capacity)
  VALUES ('T130-B1', v_course, v_rti, 'in_house', '2026-11-03', '2026-11-05', 10) RETURNING id INTO v_batch;
  UPDATE hr.training_batches SET status = 'nominations_open' WHERE id = v_batch;
  INSERT INTO hr.training_nominations (batch_id, employee_id) VALUES (v_batch, v_emp) RETURNING id INTO v_nom;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.training_nominations SET status = 'confirmed' WHERE id = v_nom;
  UPDATE hr.training_batches SET status = 'ordered' WHERE id = v_batch;

  -- The maker releases the trainee.
  PERFORM set_config('app.user_id', v_maker::text, true);
  UPDATE hr.training_nominations SET status = 'released', release_date = '2026-11-01' WHERE id = v_nom;
  -- Exemptions are read with attendance view (the superadmin); the maker has training only.
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT * INTO v_ex FROM hr.attendance_exemptions WHERE training_nomination_id = v_nom;
  IF v_ex.id IS NULL OR v_ex.exemption_kind <> 'training' OR v_ex.approved_at IS NULL
     OR v_ex.approved_by IS DISTINCT FROM v_maker OR v_ex.revoked_at IS NOT NULL
     OR v_ex.from_date <> DATE '2026-11-03' OR v_ex.to_date <> DATE '2026-11-05' THEN
    RAISE EXCEPTION 't130_attendance failed: release gave exemption kind % approved_at % approved_by % revoked_at % dates % .. %',
      v_ex.exemption_kind, v_ex.approved_at, v_ex.approved_by, v_ex.revoked_at, v_ex.from_date, v_ex.to_date;
  END IF;

  -- Processing a batch day gives 'training'.
  PERFORM hr.process_attendance('2026-11-03', v_branch);
  SELECT day_status INTO v_status FROM hr.attendance_days WHERE employee_id = v_emp AND att_date = '2026-11-03';
  IF v_status IS DISTINCT FROM 'training' THEN
    RAISE EXCEPTION 't130_attendance failed: the batch day processed as %, expected training', v_status;
  END IF;

  -- Withdrawal revokes the exemption and the day becomes absent.
  PERFORM set_config('app.user_id', v_maker::text, true);
  UPDATE hr.training_nominations SET status = 'withdrawn' WHERE id = v_nom;
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT * INTO v_ex FROM hr.attendance_exemptions WHERE training_nomination_id = v_nom;
  IF v_ex.revoked_at IS NULL THEN
    RAISE EXCEPTION 't130_attendance failed: withdrawal did not revoke the training exemption';
  END IF;
  SELECT day_status INTO v_status FROM hr.attendance_days WHERE employee_id = v_emp AND att_date = '2026-11-03';
  IF v_status IS DISTINCT FROM 'absent' THEN
    RAISE EXCEPTION 't130_attendance failed: after withdrawal the batch day is %, expected absent', v_status;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't130_attendance failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't130_attendance failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t130_attendance
