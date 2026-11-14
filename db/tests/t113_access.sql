-- t113_access: a zone user (office tree of zone A) sees the attendance days of zone A's
-- employees only; a self-service user sees only their own day; a branch user (own
-- office) sees no unmatched punch, while superadmin sees the test's unmatched punch.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't113_access';

DO $$
DECLARE
  v_sa      uuid;
  v_zoneu   uuid;
  v_branchu uuid;
  v_self    uuid;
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
  v_es      uuid;
  v_id      uuid;
  v_ids     uuid[];
  v_count   int;
  r         record;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't113_access failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T113-HO', 'T113 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T113-DV', 'T113 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T113-ZA', 'T113 Zone A', 'zone', v_div, v_dist) RETURNING id INTO v_zone_a;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T113-ZB', 'T113 Zone B', 'zone', v_div, v_dist) RETURNING id INTO v_zone_b;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T113-BA', 'T113 Branch A', 'branch', v_zone_a, v_dist) RETURNING id INTO v_br_a;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T113-BB', 'T113 Branch B', 'branch', v_zone_b, v_dist) RETURNING id INTO v_br_b;

  -- Employees: A and S (self-service) at branch A, B at branch B.
  FOR r IN SELECT * FROM (VALUES ('A', 1), ('B', 2), ('S', 3)) AS t (tag, n) ORDER BY n LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T113-' || r.tag, '113' || r.n, '1990-01-01', 'ssc', 'male', '2020-01-01',
            CASE r.tag WHEN 'B' THEN v_br_b ELSE v_br_a END)
    RETURNING id INTO v_id;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, CASE r.tag WHEN 'B' THEN v_br_b ELSE v_br_a END, d.id, p.id, 'appointment', '2020-01-01'
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '2020-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
    CASE r.tag WHEN 'A' THEN v_ea := v_id; WHEN 'B' THEN v_eb := v_id; ELSE v_es := v_id; END CASE;
  END LOOP;
  v_ids := ARRAY[v_ea, v_eb, v_es];

  -- One day row each (absent) and one unmatched punch.
  PERFORM hr.process_attendance('2026-11-10', v_div);
  PERFORM hr.import_punches('t113', NULL, jsonb_build_array(
    jsonb_build_object('device_kind', 'biometric', 'enrol_id', 'T113-ENR-UNKNOWN', 'punched_at', '2026-11-10 09:00+06')));

  -- Users: zone A (office tree), branch A (own office), self-service for S.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t113_viewer', 'T113 Viewer') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view)
  SELECT v_role, res.id, true FROM hr.resources res WHERE res.resource_code IN ('employee_records', 'attendance');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t113_zone', 'T113 Zone User', '$argon2id$t113z') RETURNING id INTO v_zoneu;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id) VALUES (v_zoneu, v_role, 'office_tree', v_zone_a);
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t113_branch', 'T113 Branch User', '$argon2id$t113b') RETURNING id INTO v_branchu;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id) VALUES (v_branchu, v_role, 'own_office', v_br_a);
  INSERT INTO hr.app_users (username, display_name, password_hash, employee_id)
  VALUES ('t113_self', 'T113 Employee', '$argon2id$t113s', v_es) RETURNING id INTO v_self;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind)
  SELECT v_self, ro.id, 'own_record' FROM hr.roles ro WHERE ro.role_code = 'employee_self_service';

  -- Superadmin: all three days and at least one unmatched punch (the control).
  SELECT count(*) INTO v_count FROM hr.attendance_days WHERE employee_id = ANY (v_ids) AND att_date = '2026-11-10';
  IF v_count <> 3 THEN
    RAISE EXCEPTION 't113_access failed: superadmin sees % test days, expected 3', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.v_unmatched_punches WHERE enrol_id = 'T113-ENR-UNKNOWN';
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't113_access failed: superadmin sees % unmatched test punches, expected 1', v_count;
  END IF;

  -- Zone A user: A and S, not B.
  PERFORM set_config('app.user_id', v_zoneu::text, true);
  SELECT count(*) INTO v_count FROM hr.attendance_days
   WHERE employee_id = ANY (v_ids) AND att_date = '2026-11-10' AND employee_id IN (v_ea, v_es);
  IF v_count <> 2 THEN
    RAISE EXCEPTION 't113_access failed: the zone user sees % zone A days, expected 2', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.attendance_days WHERE employee_id = v_eb;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't113_access failed: the zone user sees % days of the zone B employee, expected 0', v_count;
  END IF;

  -- Self-service user: only their own rows.
  PERFORM set_config('app.user_id', v_self::text, true);
  SELECT count(*) INTO v_count FROM hr.attendance_days WHERE employee_id = v_es;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't113_access failed: the self-service user sees % own days, expected 1', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.attendance_days WHERE employee_id <> v_es;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't113_access failed: the self-service user sees % days of other employees, expected 0', v_count;
  END IF;

  -- Branch user: no unmatched punches.
  PERFORM set_config('app.user_id', v_branchu::text, true);
  SELECT count(*) INTO v_count FROM hr.v_unmatched_punches;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't113_access failed: the branch user sees % unmatched punches in the view, expected 0', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.attendance_punches WHERE employee_id IS NULL;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't113_access failed: the branch user sees % unmatched punches in the table, expected 0', v_count;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't113_access failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't113_access failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t113_access
