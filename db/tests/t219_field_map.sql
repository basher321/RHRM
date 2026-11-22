-- t219_field_map: a role with nid_enc hidden and mobile required returns exactly those two
-- rows; a user with a second role gets the more open access.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't219_field_map';

DO $$
DECLARE
  v_sa    uuid;
  v_res   uuid;
  v_r1    uuid;
  v_r2    uuid;
  v_user  uuid;
  v_rows  text;
  v_state text;
  v_msg   text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't219_field_map failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_res FROM hr.resources WHERE resource_code = 'employee_records';

  -- R1: view + edit, nid_enc hidden, mobile edit and required.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t219_r1', 'T219 Role 1') RETURNING id INTO v_r1;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_edit) VALUES (v_r1, v_res, true, true);
  INSERT INTO hr.field_rules (role_id, resource_id, field_name, access, is_required)
  VALUES (v_r1, v_res, 'nid_enc', 'hidden', false),
         (v_r1, v_res, 'mobile', 'edit', true);

  -- R2: view only, nid_enc read.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t219_r2', 'T219 Role 2') RETURNING id INTO v_r2;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view) VALUES (v_r2, v_res, true);
  INSERT INTO hr.field_rules (role_id, resource_id, field_name, access)
  VALUES (v_r2, v_res, 'nid_enc', 'read');

  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t219_user', 'T219 User', '$argon2id$t219') RETURNING id INTO v_user;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_user, v_r1, 'all_offices');

  -- One role.
  PERFORM set_config('app.user_id', v_user::text, true);
  SELECT string_agg(format('%s:%s:%s', field_name, access, is_required::text), ',' ORDER BY field_name)
    INTO v_rows FROM hr.field_access_map('employee_records');
  IF v_rows IS DISTINCT FROM 'mobile:edit:true,nid_enc:hidden:false' THEN
    RAISE EXCEPTION 't219_field_map failed: one role gave %', v_rows;
  END IF;

  -- Two roles: nid_enc becomes 'read' (R2), mobile stays edit and required (R1).
  PERFORM set_config('app.user_id', v_sa::text, true);
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_user, v_r2, 'all_offices');
  PERFORM set_config('app.user_id', v_user::text, true);
  SELECT string_agg(format('%s:%s:%s', field_name, access, is_required::text), ',' ORDER BY field_name)
    INTO v_rows FROM hr.field_access_map('employee_records');
  IF v_rows IS DISTINCT FROM 'mobile:edit:true,nid_enc:read:false' THEN
    RAISE EXCEPTION 't219_field_map failed: two roles gave %', v_rows;
  END IF;

  -- Another resource with no rules for the user: no rows.
  SELECT count(*)::text INTO v_rows FROM hr.field_access_map('loans');
  IF v_rows <> '0' THEN
    RAISE EXCEPTION 't219_field_map failed: a resource without rules returned % rows', v_rows;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't219_field_map failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't219_field_map failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t219_field_map
