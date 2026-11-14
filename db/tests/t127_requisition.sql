-- t127_requisition: a branch user (own office, create on training) requests training
-- for an employee of that branch; a request for an employee of another zone fails
-- (23514 "not in the requesting office"); after acceptance, confirming a nomination
-- that carries the requisition_id marks the requisition 'fulfilled'.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't127_requisition';

DO $$
DECLARE
  v_sa      uuid;
  v_bu      uuid;
  v_role    uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_zone_a  uuid;
  v_zone_b  uuid;
  v_br_a    uuid;
  v_br_b    uuid;
  v_ea      uuid;
  v_eb      uuid;
  v_id      uuid;
  v_course  uuid;
  v_rti     uuid;
  v_req     uuid;
  v_batch   uuid;
  v_nom     uuid;
  v_status  text;
  r         record;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't127_requisition failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T127-HO', 'T127 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T127-DV', 'T127 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T127-ZA', 'T127 Zone A', 'zone', v_div, v_dist) RETURNING id INTO v_zone_a;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T127-ZB', 'T127 Zone B', 'zone', v_div, v_dist) RETURNING id INTO v_zone_b;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T127-BA', 'T127 Branch A', 'branch', v_zone_a, v_dist) RETURNING id INTO v_br_a;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T127-BB', 'T127 Branch B', 'branch', v_zone_b, v_dist) RETURNING id INTO v_br_b;

  FOR r IN SELECT * FROM (VALUES ('A', 1), ('B', 2)) AS t (tag, n) ORDER BY n LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T127-' || r.tag, '127' || r.n, '1990-01-01', 'ssc', 'male', '2020-01-01',
            CASE r.tag WHEN 'A' THEN v_br_a ELSE v_br_b END)
    RETURNING id INTO v_id;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, CASE r.tag WHEN 'A' THEN v_br_a ELSE v_br_b END, d.id, p.id, 'appointment', '2020-01-01'
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '2020-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
    IF r.tag = 'A' THEN v_ea := v_id; ELSE v_eb := v_id; END IF;
  END LOOP;

  INSERT INTO hr.training_courses (course_code, title_en, trainee_level)
  VALUES ('T127-C1', 'T127 Course', 'all') RETURNING id INTO v_course;
  SELECT id INTO v_rti FROM hr.training_institutes WHERE institute_code = 'rti';

  -- Branch user of branch A.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t127_branch', 'T127 Branch') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create)
  SELECT v_role, res.id, true, res.resource_code = 'training'
    FROM hr.resources res WHERE res.resource_code IN ('employee_records', 'training');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t127_branch', 'T127 Branch User', '$argon2id$t127') RETURNING id INTO v_bu;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id) VALUES (v_bu, v_role, 'own_office', v_br_a);

  -- Own-branch request works.
  PERFORM set_config('app.user_id', v_bu::text, true);
  INSERT INTO hr.training_requisitions (office_id, employee_id, course_id, fiscal_year, reason)
  VALUES (v_br_a, v_ea, v_course, 2040, 'T127 needs the course') RETURNING id INTO v_req;

  -- An employee of another zone fails.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.training_requisitions (office_id, employee_id, course_id, fiscal_year)
    VALUES (v_br_a, v_eb, v_course, 2040);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't127_requisition failed: a request for an employee of another zone was accepted';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%not in the requesting office%' THEN
    RAISE EXCEPTION 't127_requisition failed: other-zone request expected 23514 "not in the requesting office", got %: %', v_state, v_msg;
  END IF;

  -- Accepted, then fulfilled by a confirmed nomination.
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.training_requisitions SET status = 'accepted' WHERE id = v_req;
  INSERT INTO hr.training_batches (batch_code, course_id, institute_id, delivery, start_date, end_date, capacity)
  VALUES ('T127-B1', v_course, v_rti, 'in_house', '2040-08-05', '2040-08-09', 10) RETURNING id INTO v_batch;
  UPDATE hr.training_batches SET status = 'nominations_open' WHERE id = v_batch;
  INSERT INTO hr.training_nominations (batch_id, employee_id, requisition_id) VALUES (v_batch, v_ea, v_req)
  RETURNING id INTO v_nom;
  UPDATE hr.training_nominations SET status = 'confirmed' WHERE id = v_nom;

  SELECT status INTO v_status FROM hr.training_requisitions WHERE id = v_req;
  IF v_status IS DISTINCT FROM 'fulfilled' THEN
    RAISE EXCEPTION 't127_requisition failed: after the confirmation the requisition is %, expected fulfilled', v_status;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't127_requisition failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't127_requisition failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t127_requisition
