-- t27_permissions: has_permission follows role_permissions; two roles combine to the
-- most open; an ended assignment grants nothing; action 'delete' raises
-- invalid_parameter_value (22023).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't27_permissions';

DO $$
DECLARE
  v_sa    uuid;
  v_user  uuid;
  v_leave uuid;
  v_r1    uuid;
  v_r2    uuid;
  v_r3    uuid;
  v_bool  boolean;
  v_state text;
  v_msg   text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't27_permissions failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_leave FROM hr.resources WHERE resource_code = 'leave';

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t27_r1', 'T27 Role 1') RETURNING id INTO v_r1;
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t27_r2', 'T27 Role 2') RETURNING id INTO v_r2;
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t27_r3', 'T27 Role 3') RETURNING id INTO v_r3;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create)
  VALUES (v_r1, v_leave, true, true);
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_approve)
  VALUES (v_r2, v_leave, true, true);
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_export)
  VALUES (v_r3, v_leave, true, true);

  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t27_user', 'T27 User', '$argon2id$t27')
  RETURNING id INTO v_user;

  -- Role 1 only.
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_user, v_r1, 'own_record');
  IF NOT hr.has_permission('leave', 'create', v_user) THEN
    RAISE EXCEPTION 't27_permissions failed: role 1 should grant leave create';
  END IF;
  IF hr.has_permission('leave', 'approve', v_user) THEN
    RAISE EXCEPTION 't27_permissions failed: role 1 alone should not grant leave approve';
  END IF;

  -- Roles 1 and 2 combine.
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_user, v_r2, 'own_record');
  IF NOT (hr.has_permission('leave', 'create', v_user) AND hr.has_permission('leave', 'approve', v_user)) THEN
    RAISE EXCEPTION 't27_permissions failed: roles 1 and 2 together should grant leave create and approve';
  END IF;

  -- Role 3 ended yesterday grants nothing.
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind, valid_from, valid_to)
  VALUES (v_user, v_r3, 'own_record', current_date - 10, current_date - 1);
  IF hr.has_permission('leave', 'export', v_user) THEN
    RAISE EXCEPTION 't27_permissions failed: an assignment that ended yesterday still grants leave export';
  END IF;

  -- Unknown action.
  v_state := NULL;
  BEGIN
    v_bool := hr.has_permission('leave', 'delete', v_user);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't27_permissions failed: has_permission with action delete did not raise';
  ELSIF v_state <> '22023' THEN
    RAISE EXCEPTION 't27_permissions failed: action delete expected invalid_parameter_value (22023), got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't27_permissions failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't27_permissions failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t27_permissions
