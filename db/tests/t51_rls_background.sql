-- t51_rls_background: a zone-scoped user sees education rows of employees in its zone
-- only; an employee_self_service user sees only their own rows and cannot insert rows
-- for another employee (RLS, 42501).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't51_rls_background';

DO $$
DECLARE
  v_sa     uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone1  uuid;
  v_zone2  uuid;
  v_br1    uuid;
  v_br2    uuid;
  v_e1     uuid;
  v_e2     uuid;
  v_ssc    uuid;
  v_dhaka  uuid;
  v_res    uuid;
  v_role   uuid;
  v_zuser  uuid;
  v_ess    uuid;
  v_count  int;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't51_rls_background failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_ssc   FROM hr.exam_levels WHERE level_code = 'ssc';
  SELECT id INTO v_dhaka FROM hr.education_boards WHERE board_code = 'dhaka';
  IF v_ssc IS NULL OR v_dhaka IS NULL THEN
    RAISE EXCEPTION 't51_rls_background failed: exam levels or boards not found (run migrate.ps1 -Seed)';
  END IF;

  -- Offices: division > zone 1 (branch 1), zone 2 (branch 2).
  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T51-HO', 'T51 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T51-DV', 'T51 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T51-Z1', 'T51 Zone 1', 'zone', v_div, v_dist) RETURNING id INTO v_zone1;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T51-Z2', 'T51 Zone 2', 'zone', v_div, v_dist) RETURNING id INTO v_zone2;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T51-B1', 'T51 Branch 1', 'branch', v_zone1, v_dist) RETURNING id INTO v_br1;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T51-B2', 'T51 Branch 2', 'branch', v_zone2, v_dist) RETURNING id INTO v_br2;

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T51-1', '5101', '1990-01-01', 'ssc', 'male', '2015-01-01', v_br1) RETURNING id INTO v_e1;
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T51-2', '5102', '1991-01-01', 'ssc', 'female', '2016-01-01', v_br2) RETURNING id INTO v_e2;

  INSERT INTO hr.employee_education (employee_id, exam_level_id, exam_name, institution, board_id,
                                     passing_year, result_type, gpa_x100, gpa_scale_x100)
  VALUES (v_e1, v_ssc, 'SSC', 'T51 School 1', v_dhaka, 2006, 'gpa', 450, 500),
         (v_e2, v_ssc, 'SSC', 'T51 School 2', v_dhaka, 2007, 'gpa', 420, 500);

  -- Zone 1 user with view on employee_records.
  SELECT id INTO v_res FROM hr.resources WHERE resource_code = 'employee_records';
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t51_zone_viewer', 'T51 Zone Viewer') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view) VALUES (v_role, v_res, true);
  INSERT INTO hr.app_users (username, display_name, password_hash, home_office_id)
  VALUES ('t51_zone_user', 'T51 Zone User', '$argon2id$t51', v_zone1) RETURNING id INTO v_zuser;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id)
  VALUES (v_zuser, v_role, 'office_tree', v_zone1);

  -- Self-service user linked to employee 1.
  INSERT INTO hr.app_users (username, display_name, password_hash, home_office_id, employee_id)
  VALUES ('t51_ess', 'T51 Self Service', '$argon2id$t51', v_br1, v_e1) RETURNING id INTO v_ess;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind)
  SELECT v_ess, r.id, 'own_record' FROM hr.roles r WHERE r.role_code = 'employee_self_service';

  -- As the zone user.
  PERFORM set_config('app.user_id', v_zuser::text, true);
  SELECT count(*) INTO v_count FROM hr.employee_education WHERE employee_id = v_e1;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't51_rls_background failed: zone user sees % education row(s) of its zone''s employee, expected 1', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.employee_education WHERE employee_id = v_e2;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't51_rls_background failed: zone user sees education rows of another zone''s employee';
  END IF;

  -- As the self-service user.
  PERFORM set_config('app.user_id', v_ess::text, true);
  SELECT count(*) INTO v_count FROM hr.employee_education WHERE employee_id = v_e1;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't51_rls_background failed: self-service user sees % of their own education rows, expected 1', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.employee_education WHERE employee_id <> v_e1;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't51_rls_background failed: self-service user sees % education row(s) of other employees', v_count;
  END IF;

  v_state := NULL;
  BEGIN
    INSERT INTO hr.employee_education (employee_id, exam_level_id, exam_name, institution, board_id,
                                       passing_year, result_type, gpa_x100, gpa_scale_x100)
    VALUES (v_e2, v_ssc, 'SSC (second)', 'T51 School', v_dhaka, 2007, 'gpa', 400, 500);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't51_rls_background failed: self-service user inserted a row for another employee';
  ELSIF v_state <> '42501' THEN
    RAISE EXCEPTION 't51_rls_background failed: insert for another employee expected RLS violation (42501), got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't51_rls_background failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't51_rls_background failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t51_rls_background
