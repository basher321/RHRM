-- t128_nomination: capacity 1 - a second confirmation fails (23514 "at capacity"); an
-- employee confirmed in one batch cannot be confirmed in an overlapping batch (23514
-- "overlaps"); an employee on PRL cannot be nominated (23514 "Only an active employee");
-- nominating into a completed batch fails (23514 "Nominations are taken only").
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't128_nomination';

DO $$
DECLARE
  v_sa      uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_zone    uuid;
  v_branch  uuid;
  v_emp     uuid[] := '{}';
  v_id      uuid;
  v_course  uuid;
  v_rti     uuid;
  v_cap     uuid;
  v_x       uuid;
  v_y       uuid;
  v_z       uuid;
  v_n2      uuid;
  v_ny      uuid;
  v_role    uuid;
  v_chk     uuid;
  i         int;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't128_nomination failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T128-HO', 'T128 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T128-DV', 'T128 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T128-ZN', 'T128 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T128-BR', 'T128 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- Employees 1..5 employed; 6 on PRL.
  FOR i IN 1..6 LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T128-' || i, '128' || i, '1990-01-01', 'ssc', 'male', '2020-01-01', v_branch) RETURNING id INTO v_id;
    v_emp := v_emp || v_id;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, v_branch, d.id, p.id, 'appointment', '2020-01-01'
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '2020-01-01' FROM hr.employment_statuses s
     WHERE s.status_code = CASE WHEN i = 6 THEN 'prl' ELSE 'employed' END;
  END LOOP;

  -- A second user with approve (issues the order of the batch the superadmin makes).
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t128_checker', 'T128 Checker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, true, true, true FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'training');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t128_checker', 'T128 Checker', '$argon2id$t128') RETURNING id INTO v_chk;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_chk, v_role, 'all_offices');

  INSERT INTO hr.training_courses (course_code, title_en, trainee_level)
  VALUES ('T128-C1', 'T128 Course', 'all') RETURNING id INTO v_course;
  SELECT id INTO v_rti FROM hr.training_institutes WHERE institute_code = 'rti';

  -- Capacity 1.
  INSERT INTO hr.training_batches (batch_code, course_id, institute_id, delivery, start_date, end_date, capacity)
  VALUES ('T128-CAP', v_course, v_rti, 'in_house', '2040-08-05', '2040-08-09', 1) RETURNING id INTO v_cap;
  UPDATE hr.training_batches SET status = 'nominations_open' WHERE id = v_cap;
  INSERT INTO hr.training_nominations (batch_id, employee_id) VALUES (v_cap, v_emp[1]);
  INSERT INTO hr.training_nominations (batch_id, employee_id) VALUES (v_cap, v_emp[2]) RETURNING id INTO v_n2;
  UPDATE hr.training_nominations SET status = 'confirmed' WHERE batch_id = v_cap AND employee_id = v_emp[1];
  v_state := NULL;
  BEGIN
    UPDATE hr.training_nominations SET status = 'confirmed' WHERE id = v_n2;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't128_nomination failed: a confirmation beyond capacity was accepted';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%at capacity%' THEN
    RAISE EXCEPTION 't128_nomination failed: over capacity expected 23514 "at capacity", got %: %', v_state, v_msg;
  END IF;

  -- Overlap: X 2040-09-01..05, Y 2040-09-03..07.
  INSERT INTO hr.training_batches (batch_code, course_id, institute_id, delivery, start_date, end_date, capacity)
  VALUES ('T128-X', v_course, v_rti, 'in_house', '2040-09-01', '2040-09-05', 10) RETURNING id INTO v_x;
  INSERT INTO hr.training_batches (batch_code, course_id, institute_id, delivery, start_date, end_date, capacity)
  VALUES ('T128-Y', v_course, v_rti, 'in_house', '2040-09-03', '2040-09-07', 10) RETURNING id INTO v_y;
  UPDATE hr.training_batches SET status = 'nominations_open' WHERE id IN (v_x, v_y);
  INSERT INTO hr.training_nominations (batch_id, employee_id) VALUES (v_x, v_emp[3]);
  INSERT INTO hr.training_nominations (batch_id, employee_id) VALUES (v_y, v_emp[3]) RETURNING id INTO v_ny;
  UPDATE hr.training_nominations SET status = 'confirmed' WHERE batch_id = v_x AND employee_id = v_emp[3];
  v_state := NULL;
  BEGIN
    UPDATE hr.training_nominations SET status = 'confirmed' WHERE id = v_ny;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't128_nomination failed: a confirmation in an overlapping batch was accepted';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%overlaps%' THEN
    RAISE EXCEPTION 't128_nomination failed: overlap expected 23514 "overlaps", got %: %', v_state, v_msg;
  END IF;

  -- PRL employee.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.training_nominations (batch_id, employee_id) VALUES (v_x, v_emp[6]);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't128_nomination failed: an employee on PRL was nominated';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%Only an active employee%' THEN
    RAISE EXCEPTION 't128_nomination failed: PRL nomination expected 23514 "Only an active employee", got %: %', v_state, v_msg;
  END IF;

  -- Completed batch: open, nominate, confirm, order, run, complete.
  INSERT INTO hr.training_batches (batch_code, course_id, institute_id, delivery, start_date, end_date, capacity)
  VALUES ('T128-Z', v_course, v_rti, 'in_house', '2040-10-01', '2040-10-05', 10) RETURNING id INTO v_z;
  UPDATE hr.training_batches SET status = 'nominations_open' WHERE id = v_z;
  INSERT INTO hr.training_nominations (batch_id, employee_id) VALUES (v_z, v_emp[4]);
  UPDATE hr.training_nominations SET status = 'confirmed' WHERE batch_id = v_z;
  -- The superadmin made the batch, so a second user (the checker) issues the order.
  PERFORM set_config('app.user_id', v_chk::text, true);
  UPDATE hr.training_batches SET status = 'ordered' WHERE id = v_z;
  UPDATE hr.training_batches SET status = 'running' WHERE id = v_z;
  UPDATE hr.training_batches SET status = 'completed' WHERE id = v_z;
  PERFORM set_config('app.user_id', v_sa::text, true);
  v_state := NULL;
  BEGIN
    INSERT INTO hr.training_nominations (batch_id, employee_id) VALUES (v_z, v_emp[5]);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't128_nomination failed: a nomination into a completed batch was accepted';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%Nominations are taken only%' THEN
    RAISE EXCEPTION 't128_nomination failed: completed batch expected 23514 "Nominations are taken only", got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't128_nomination failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't128_nomination failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t128_nomination
