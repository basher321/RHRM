-- t223_device_key: hr.resolve_device_key returns the device for its key hash and nothing
-- for an inactive device; hr.set_device_key needs the device's office in scope.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't223_device_key';

DO $$
DECLARE
  v_sa    uuid;
  v_dist  uuid;
  v_ho    uuid;
  v_a     uuid;
  v_b     uuid;
  v_dev   uuid;
  v_role  uuid;
  v_user  uuid;
  v_hash  text := encode(sha256(convert_to('t223-key', 'UTF8')), 'hex');
  v_state text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't223_device_key failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T223-A', 'T223 Division A', 'division', v_ho, v_dist) RETURNING id INTO v_a;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T223-B', 'T223 Division B', 'division', v_ho, v_dist) RETURNING id INTO v_b;
  INSERT INTO hr.attendance_devices (device_code, device_kind, office_id)
  VALUES ('T223-DEV', 'biometric', v_a) RETURNING id INTO v_dev;

  PERFORM hr.set_device_key(v_dev, v_hash);
  IF hr.resolve_device_key(v_hash) IS DISTINCT FROM v_dev THEN
    RAISE EXCEPTION 't223_device_key failed: the key did not resolve to its device';
  END IF;
  IF hr.resolve_device_key(repeat('0', 64)) IS NOT NULL THEN
    RAISE EXCEPTION 't223_device_key failed: an unknown key resolved';
  END IF;
  UPDATE hr.attendance_devices SET is_active = false WHERE id = v_dev;
  IF hr.resolve_device_key(v_hash) IS NOT NULL THEN
    RAISE EXCEPTION 't223_device_key failed: an inactive device resolved';
  END IF;

  -- A user scoped to division B cannot set the key of a device in division A.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t223_role', 'T223 Role') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_edit)
  SELECT v_role, id, true, true FROM hr.resources WHERE resource_code = 'attendance';
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t223_user', 'T223 User', '$argon2id$t223') RETURNING id INTO v_user;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id) VALUES (v_user, v_role, 'office_tree', v_b);
  PERFORM set_config('app.user_id', v_user::text, true);
  v_state := NULL;
  BEGIN
    PERFORM hr.set_device_key(v_dev, v_hash);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
  END;
  IF v_state IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 't223_device_key failed: out-of-scope key change gave %', coalesce(v_state, 'success');
  END IF;
  RAISE NOTICE 't223_device_key passed';
END
$$;

ROLLBACK;
