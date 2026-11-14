-- t107_import: importing the same 3 punches twice gives rows_inserted 3, then
-- rows_inserted 0 and rows_duplicate 3, and the 3 punches are stored once; a user
-- without create on attendance cannot import (42501 "needs create on attendance").
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't107_import';

DO $$
DECLARE
  v_sa     uuid;
  v_viewer uuid;
  v_role   uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone   uuid;
  v_branch uuid;
  v_emp    uuid;
  v_rows   jsonb;
  v_import uuid;
  v_imp    hr.attendance_imports%ROWTYPE;
  v_count  int;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't107_import failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T107-HO', 'T107 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T107-DV', 'T107 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T107-ZN', 'T107 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T107-BR', 'T107 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- A user with view (not create) on attendance.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t107_viewer', 'T107 Viewer') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view)
  SELECT v_role, r.id, true FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'attendance');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t107_viewer', 'T107 Viewer', '$argon2id$t107') RETURNING id INTO v_viewer;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_viewer, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T107-1', '1071', '1990-01-01', 'ssc', 'male', '2020-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_device_ids (employee_id, device_kind, enrol_id, valid_from)
  VALUES (v_emp, 'biometric', 'T107-ENR-1', '2026-01-01');

  v_rows := jsonb_build_array(
    jsonb_build_object('device_kind', 'biometric', 'enrol_id', 'T107-ENR-1', 'punched_at', '2026-11-10 09:00+06'),
    jsonb_build_object('device_kind', 'biometric', 'enrol_id', 'T107-ENR-1', 'punched_at', '2026-11-10 13:00+06'),
    jsonb_build_object('device_kind', 'biometric', 'enrol_id', 'T107-ENR-1', 'punched_at', '2026-11-10 17:00+06'));

  -- First import.
  v_import := hr.import_punches('t107', 'first.csv', v_rows);
  SELECT * INTO v_imp FROM hr.attendance_imports WHERE id = v_import;
  IF v_imp.rows_inserted <> 3 OR v_imp.rows_duplicate <> 0 THEN
    RAISE EXCEPTION 't107_import failed: first import inserted % duplicate %, expected 3 and 0',
      v_imp.rows_inserted, v_imp.rows_duplicate;
  END IF;

  -- Same punches again.
  v_import := hr.import_punches('t107', 'second.csv', v_rows);
  SELECT * INTO v_imp FROM hr.attendance_imports WHERE id = v_import;
  IF v_imp.rows_inserted <> 0 OR v_imp.rows_duplicate <> 3 THEN
    RAISE EXCEPTION 't107_import failed: second import inserted % duplicate %, expected 0 and 3',
      v_imp.rows_inserted, v_imp.rows_duplicate;
  END IF;
  SELECT count(*) INTO v_count FROM hr.attendance_punches WHERE enrol_id = 'T107-ENR-1';
  IF v_count <> 3 THEN
    RAISE EXCEPTION 't107_import failed: % punches stored, expected 3', v_count;
  END IF;

  -- No create permission.
  PERFORM set_config('app.user_id', v_viewer::text, true);
  v_state := NULL;
  BEGIN
    PERFORM hr.import_punches('t107', 'viewer.csv', v_rows);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't107_import failed: a user without create on attendance imported punches';
  ELSIF v_state <> '42501' OR v_msg NOT LIKE '%needs create on attendance%' THEN
    RAISE EXCEPTION 't107_import failed: import without create expected 42501 "needs create on attendance", got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't107_import failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't107_import failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t107_import
