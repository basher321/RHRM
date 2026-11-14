-- t33_system_guard: deactivating super_admin fails (23514); ending the last super_admin
-- assignment fails (23514, message names super_admin); a granter cannot assign a wider
-- scope than their own (RLS, 42501).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't33_system_guard';

DO $$
DECLARE
  v_sa      uuid;
  v_super   uuid;
  v_sa_row  uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_zone    uuid;
  v_zone2   uuid;
  v_users   uuid;
  v_role    uuid;
  v_granter uuid;
  v_target  uuid;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't33_system_guard failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT id INTO v_super FROM hr.roles WHERE role_code = 'super_admin';

  -- 1. Deactivating super_admin.
  v_state := NULL;
  BEGIN
    UPDATE hr.roles SET is_active = false WHERE id = v_super;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't33_system_guard failed: the super_admin role was deactivated';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't33_system_guard failed: deactivating super_admin expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;

  -- 2. Ending the last super_admin assignment. Other current ones are ended first, so the
  --    superadmin's own assignment is the last.
  SELECT id INTO v_sa_row
    FROM hr.user_roles
   WHERE user_id = v_sa AND role_id = v_super AND scope_kind = 'all_offices';
  UPDATE hr.user_roles SET valid_to = current_date
   WHERE role_id = v_super AND id <> v_sa_row AND valid_to IS NULL;

  v_state := NULL;
  BEGIN
    UPDATE hr.user_roles SET valid_to = current_date WHERE id = v_sa_row;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't33_system_guard failed: the last super_admin assignment was ended';
  ELSIF v_state <> '23514' OR position('super_admin' IN v_msg) = 0 THEN
    RAISE EXCEPTION 't33_system_guard failed: ending the last super_admin expected 23514 naming super_admin, got %: %', v_state, v_msg;
  END IF;

  -- 3. A zone-scoped granter cannot grant a wider scope.
  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T33-HO', 'T33 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T33-DV', 'T33 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T33-ZN', 'T33 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T33-ZN2', 'T33 Zone 2', 'zone', v_div, v_dist) RETURNING id INTO v_zone2;

  SELECT id INTO v_users FROM hr.resources WHERE resource_code = 'users_roles';
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t33_granter', 'T33 Granter') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  VALUES (v_role, v_users, true, true, true);

  INSERT INTO hr.app_users (username, display_name, password_hash, home_office_id)
  VALUES ('t33_granter', 'T33 Granter', '$argon2id$t33', v_zone) RETURNING id INTO v_granter;
  INSERT INTO hr.app_users (username, display_name, password_hash, home_office_id)
  VALUES ('t33_target', 'T33 Target', '$argon2id$t33', v_zone) RETURNING id INTO v_target;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id)
  VALUES (v_granter, v_role, 'office_tree', v_zone);

  PERFORM set_config('app.user_id', v_granter::text, true);

  v_state := NULL;
  BEGIN
    INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id)
    VALUES (v_target, v_role, 'all_offices', NULL);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't33_system_guard failed: a zone-scoped granter granted all_offices';
  ELSIF v_state <> '42501' THEN
    RAISE EXCEPTION 't33_system_guard failed: granting all_offices expected RLS violation (42501), got %: %', v_state, v_msg;
  END IF;

  v_state := NULL;
  BEGIN
    INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id)
    VALUES (v_target, v_role, 'office_tree', v_zone2);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't33_system_guard failed: a zone-scoped granter granted another zone';
  ELSIF v_state <> '42501' THEN
    RAISE EXCEPTION 't33_system_guard failed: granting another zone expected RLS violation (42501), got %: %', v_state, v_msg;
  END IF;

  -- Control: the same granter may grant its own zone.
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id)
  VALUES (v_target, v_role, 'office_tree', v_zone);
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't33_system_guard failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't33_system_guard failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t33_system_guard
