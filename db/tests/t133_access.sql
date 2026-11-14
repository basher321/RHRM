-- t133_access: a self-service user sees only their own nomination and can give their
-- own trainee feedback; a zone user (office tree of zone A, view on training) sees zone
-- A's nominations and none from zone B.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't133_access';

DO $$
DECLARE
  v_sa      uuid;
  v_maker   uuid;
  v_self    uuid;
  v_zoneu   uuid;
  v_role    uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_zone_a  uuid;
  v_zone_b  uuid;
  v_br_a    uuid;
  v_br_b    uuid;
  v_es      uuid;
  v_ea      uuid;
  v_eb      uuid;
  v_id      uuid;
  v_course  uuid;
  v_rti     uuid;
  v_batch   uuid;
  v_nom_s   uuid;
  v_count   integer;
  r         record;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't133_access failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T133-HO', 'T133 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T133-DV', 'T133 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T133-ZA', 'T133 Zone A', 'zone', v_div, v_dist) RETURNING id INTO v_zone_a;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T133-ZB', 'T133 Zone B', 'zone', v_div, v_dist) RETURNING id INTO v_zone_b;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T133-BA', 'T133 Branch A', 'branch', v_zone_a, v_dist) RETURNING id INTO v_br_a;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T133-BB', 'T133 Branch B', 'branch', v_zone_b, v_dist) RETURNING id INTO v_br_b;

  -- Employees: S (self-service) and A at branch A, B at branch B.
  FOR r IN SELECT * FROM (VALUES ('S', 1), ('A', 2), ('B', 3)) AS t (tag, n) ORDER BY n LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T133-' || r.tag, '133' || r.n, '1990-01-01', 'ssc', 'male', '2020-01-01',
            CASE r.tag WHEN 'B' THEN v_br_b ELSE v_br_a END)
    RETURNING id INTO v_id;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, CASE r.tag WHEN 'B' THEN v_br_b ELSE v_br_a END, d.id, p.id, 'appointment', '2020-01-01'
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '2020-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
    CASE r.tag WHEN 'S' THEN v_es := v_id; WHEN 'A' THEN v_ea := v_id; ELSE v_eb := v_id; END CASE;
  END LOOP;

  -- Users: maker, self-service for S, zone A viewer.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t133_maker', 'T133 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, res.id, true, res.resource_code = 'training', res.resource_code = 'training'
    FROM hr.resources res WHERE res.resource_code IN ('employee_records', 'training');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t133_maker', 'T133 Maker', '$argon2id$t133m') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.app_users (username, display_name, password_hash, employee_id)
  VALUES ('t133_self', 'T133 Employee', '$argon2id$t133s', v_es) RETURNING id INTO v_self;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind)
  SELECT v_self, ro.id, 'own_record' FROM hr.roles ro WHERE ro.role_code = 'employee_self_service';

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t133_zone', 'T133 Zone Viewer') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view)
  SELECT v_role, res.id, true FROM hr.resources res WHERE res.resource_code IN ('employee_records', 'training');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t133_zone', 'T133 Zone User', '$argon2id$t133z') RETURNING id INTO v_zoneu;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id) VALUES (v_zoneu, v_role, 'office_tree', v_zone_a);

  INSERT INTO hr.training_courses (course_code, title_en, trainee_level)
  VALUES ('T133-C1', 'T133 Course', 'all') RETURNING id INTO v_course;
  SELECT id INTO v_rti FROM hr.training_institutes WHERE institute_code = 'rti';

  -- One batch with all three; S attends it.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.training_batches (batch_code, course_id, institute_id, delivery, start_date, end_date, capacity)
  VALUES ('T133-B1', v_course, v_rti, 'in_house', '2026-09-06', '2026-09-10', 10) RETURNING id INTO v_batch;
  UPDATE hr.training_batches SET status = 'nominations_open' WHERE id = v_batch;
  INSERT INTO hr.training_nominations (batch_id, employee_id) VALUES (v_batch, v_es) RETURNING id INTO v_nom_s;
  INSERT INTO hr.training_nominations (batch_id, employee_id) VALUES (v_batch, v_ea), (v_batch, v_eb);
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.training_nominations SET status = 'confirmed' WHERE batch_id = v_batch;
  UPDATE hr.training_batches SET status = 'ordered' WHERE id = v_batch;
  UPDATE hr.training_nominations SET status = 'released', release_date = '2026-09-01' WHERE batch_id = v_batch;
  UPDATE hr.training_batches SET status = 'running' WHERE id = v_batch;
  UPDATE hr.training_nominations SET status = 'attended' WHERE id = v_nom_s;

  -- Self-service user: own nomination only, and own trainee feedback.
  PERFORM set_config('app.user_id', v_self::text, true);
  SELECT count(*) INTO v_count FROM hr.training_nominations WHERE employee_id = v_es;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't133_access failed: the self-service user sees % own nominations, expected 1', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.training_nominations WHERE employee_id <> v_es;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't133_access failed: the self-service user sees % nominations of others, expected 0', v_count;
  END IF;
  INSERT INTO hr.training_feedback (nomination_id, feedback_kind, rating_x100, comments)
  VALUES (v_nom_s, 'trainee', 400, 'T133 good');
  SELECT count(*) INTO v_count FROM hr.training_feedback WHERE nomination_id = v_nom_s AND feedback_kind = 'trainee';
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't133_access failed: the self-service user does not see their own feedback';
  END IF;

  -- Zone A user: S and A, not B.
  PERFORM set_config('app.user_id', v_zoneu::text, true);
  SELECT count(*) INTO v_count FROM hr.training_nominations WHERE employee_id IN (v_es, v_ea);
  IF v_count <> 2 THEN
    RAISE EXCEPTION 't133_access failed: the zone user sees % zone A nominations, expected 2', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.training_nominations WHERE employee_id = v_eb;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't133_access failed: the zone user sees % zone B nominations, expected 0', v_count;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't133_access failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't133_access failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t133_access
