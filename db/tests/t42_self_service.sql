-- t42_self_service: an employee_self_service user linked to employee A sees A's record
-- and addresses only, and none of employee B. Also: a linked user with no role at all
-- still sees their own record (edge case: no employee_records view permission).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't42_self_service';

DO $$
DECLARE
  v_sa     uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone   uuid;
  v_branch uuid;
  v_a      uuid;
  v_b      uuid;
  v_c      uuid;
  v_ess    uuid;
  v_plain  uuid;
  v_count  int;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't42_self_service failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T42-HO', 'T42 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T42-DV', 'T42 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T42-ZN', 'T42 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T42-BR', 'T42 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T42-A', '4201', '1988-01-01', 'ssc', 'female', '2012-01-01', v_branch) RETURNING id INTO v_a;
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T42-B', '4201', '1989-01-01', 'ssc', 'male', '2013-01-01', v_branch) RETURNING id INTO v_b;
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T42-C', '4201', '1990-01-01', 'ssc', 'male', '2014-01-01', v_branch) RETURNING id INTO v_c;

  INSERT INTO hr.employee_addresses (employee_id, address_kind, line_en, geo_district_id, effective_from)
  VALUES (v_a, 'permanent', 'T42 Address A', v_dist, '2012-01-01'),
         (v_b, 'permanent', 'T42 Address B', v_dist, '2013-01-01');

  -- Self-service user linked to A.
  INSERT INTO hr.app_users (username, display_name, password_hash, home_office_id, employee_id)
  VALUES ('t42_ess', 'T42 Self Service', '$argon2id$t42', v_branch, v_a) RETURNING id INTO v_ess;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind)
  SELECT v_ess, r.id, 'own_record' FROM hr.roles r WHERE r.role_code = 'employee_self_service';

  -- A user with no role, linked to C.
  INSERT INTO hr.app_users (username, display_name, password_hash, home_office_id, employee_id)
  VALUES ('t42_plain', 'T42 No Role', '$argon2id$t42', v_branch, v_c) RETURNING id INTO v_plain;

  -- As the self-service user.
  PERFORM set_config('app.user_id', v_ess::text, true);
  SELECT count(*) INTO v_count FROM hr.employees WHERE id = v_a;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't42_self_service failed: the self-service user cannot see their own record';
  END IF;
  SELECT count(*) INTO v_count FROM hr.employees WHERE id IN (v_b, v_c);
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't42_self_service failed: the self-service user sees another employee';
  END IF;
  SELECT count(*) INTO v_count FROM hr.employee_addresses WHERE employee_id = v_a;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't42_self_service failed: the self-service user sees % of their own addresses, expected 1', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.employee_addresses WHERE employee_id = v_b;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't42_self_service failed: the self-service user sees employee B''s address';
  END IF;

  -- As the user with no role.
  PERFORM set_config('app.user_id', v_plain::text, true);
  SELECT count(*) INTO v_count FROM hr.employees WHERE id = v_c;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't42_self_service failed: a linked user without employee_records view cannot see their own record';
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't42_self_service failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't42_self_service failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t42_self_service
