-- t29_rls_users: a branch-scoped admin sees itself and users of its branch but not
-- users of another zone; inserting a user into another zone fails with RLS (42501).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't29_rls_users';

DO $$
DECLARE
  v_sa     uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone_a uuid;
  v_zone_b uuid;
  v_br_a   uuid;
  v_br_b   uuid;
  v_role   uuid;
  v_users  uuid;
  v_admin  uuid;
  v_ua     uuid;
  v_ub     uuid;
  v_count  int;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't29_rls_users failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  -- Test offices: division with zone A (branch A1) and zone B (branch B1).
  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T29-HO', 'T29 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T29-DV', 'T29 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T29-ZA', 'T29 Zone A', 'zone', v_div, v_dist) RETURNING id INTO v_zone_a;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T29-ZB', 'T29 Zone B', 'zone', v_div, v_dist) RETURNING id INTO v_zone_b;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T29-A1', 'T29 Branch A1', 'branch', v_zone_a, v_dist) RETURNING id INTO v_br_a;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T29-B1', 'T29 Branch B1', 'branch', v_zone_b, v_dist) RETURNING id INTO v_br_b;

  -- Branch admin role: view, create and edit users.
  SELECT id INTO v_users FROM hr.resources WHERE resource_code = 'users_roles';
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t29_admin', 'T29 Branch Admin') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  VALUES (v_role, v_users, true, true, true);

  INSERT INTO hr.app_users (username, display_name, password_hash, home_office_id)
  VALUES ('t29_admin', 'T29 Admin', '$argon2id$t29', v_br_a) RETURNING id INTO v_admin;
  INSERT INTO hr.app_users (username, display_name, password_hash, home_office_id)
  VALUES ('t29_user_a', 'T29 User A', '$argon2id$t29', v_br_a) RETURNING id INTO v_ua;
  INSERT INTO hr.app_users (username, display_name, password_hash, home_office_id)
  VALUES ('t29_user_b', 'T29 User B', '$argon2id$t29', v_br_b) RETURNING id INTO v_ub;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id)
  VALUES (v_admin, v_role, 'office_tree', v_br_a);

  -- Act as the branch admin.
  PERFORM set_config('app.user_id', v_admin::text, true);

  SELECT count(*) INTO v_count FROM hr.app_users WHERE id = v_admin;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't29_rls_users failed: the branch admin cannot see its own row';
  END IF;
  SELECT count(*) INTO v_count FROM hr.app_users WHERE id = v_ua;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't29_rls_users failed: the branch admin cannot see a user of its branch';
  END IF;
  SELECT count(*) INTO v_count FROM hr.app_users WHERE id = v_ub;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't29_rls_users failed: the branch admin can see a user of another zone';
  END IF;

  v_state := NULL;
  BEGIN
    INSERT INTO hr.app_users (username, display_name, password_hash, home_office_id)
    VALUES ('t29_intruder', 'T29 Intruder', '$argon2id$t29', v_br_b);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't29_rls_users failed: the branch admin inserted a user into another zone';
  ELSIF v_state <> '42501' THEN
    RAISE EXCEPTION 't29_rls_users failed: insert into another zone expected RLS violation (42501), got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't29_rls_users failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't29_rls_users failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t29_rls_users
