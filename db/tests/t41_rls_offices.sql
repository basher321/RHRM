-- t41_rls_offices: a zone-scoped user sees employees of the zone and its branches, not
-- of another zone; addresses follow the same rule; the user cannot insert a posting
-- into another zone (RLS, 42501).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't41_rls_offices';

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
  v_e_zone uuid;   -- at zone 1
  v_e_br1  uuid;   -- at a branch of zone 1
  v_e_br2  uuid;   -- at a branch of zone 2
  v_res    uuid;
  v_role   uuid;
  v_user   uuid;
  v_count  int;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't41_rls_offices failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T41-HO', 'T41 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T41-DV', 'T41 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T41-Z1', 'T41 Zone 1', 'zone', v_div, v_dist) RETURNING id INTO v_zone1;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T41-Z2', 'T41 Zone 2', 'zone', v_div, v_dist) RETURNING id INTO v_zone2;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T41-B1', 'T41 Branch 1', 'branch', v_zone1, v_dist) RETURNING id INTO v_br1;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T41-B2', 'T41 Branch 2', 'branch', v_zone2, v_dist) RETURNING id INTO v_br2;

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T41-ZONE', '4101', '1980-01-01', 'ssc', 'male', '2005-01-01', v_zone1)
  RETURNING id INTO v_e_zone;
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T41-BR1', '4101', '1985-01-01', 'ssc', 'female', '2010-01-01', v_br1)
  RETURNING id INTO v_e_br1;
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T41-BR2', '4102', '1986-01-01', 'ssc', 'male', '2011-01-01', v_br2)
  RETURNING id INTO v_e_br2;

  INSERT INTO hr.employee_addresses (employee_id, address_kind, line_en, geo_district_id, effective_from)
  VALUES (v_e_br1, 'permanent', 'T41 Address 1', v_dist, '2010-01-01'),
         (v_e_br2, 'permanent', 'T41 Address 2', v_dist, '2011-01-01');

  -- Zone 1 user with view, create and edit on employee_records.
  SELECT id INTO v_res FROM hr.resources WHERE resource_code = 'employee_records';
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t41_zone_hr', 'T41 Zone HR') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  VALUES (v_role, v_res, true, true, true);
  INSERT INTO hr.app_users (username, display_name, password_hash, home_office_id)
  VALUES ('t41_zone_user', 'T41 Zone User', '$argon2id$t41', v_zone1) RETURNING id INTO v_user;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id)
  VALUES (v_user, v_role, 'office_tree', v_zone1);

  PERFORM set_config('app.user_id', v_user::text, true);

  SELECT count(*) INTO v_count FROM hr.employees WHERE id IN (v_e_zone, v_e_br1);
  IF v_count <> 2 THEN
    RAISE EXCEPTION 't41_rls_offices failed: zone user sees % of the 2 employees of its zone and branch', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.employees WHERE id = v_e_br2;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't41_rls_offices failed: zone user sees an employee of another zone';
  END IF;

  SELECT count(*) INTO v_count FROM hr.employee_addresses WHERE employee_id = v_e_br1;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't41_rls_offices failed: zone user sees % address(es) of its branch employee, expected 1', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.employee_addresses WHERE employee_id = v_e_br2;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't41_rls_offices failed: zone user sees an address of another zone''s employee';
  END IF;

  v_state := NULL;
  BEGIN
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    VALUES (v_e_br1, v_br2,
            (SELECT id FROM hr.designations WHERE desig_code = 'so'),
            (SELECT id FROM hr.posts WHERE post_code = 'second_officer'),
            'transfer', current_date);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't41_rls_offices failed: zone user inserted a posting into another zone';
  ELSIF v_state <> '42501' THEN
    RAISE EXCEPTION 't41_rls_offices failed: posting into another zone expected RLS violation (42501), got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't41_rls_offices failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't41_rls_offices failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t41_rls_offices
