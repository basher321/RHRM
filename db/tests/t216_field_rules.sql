-- t216_field_rules: is_required with access 'read' fails (CHECK, 23514); with 'edit' works.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't216_field_rules';

DO $$
DECLARE
  v_sa    uuid;
  v_role  uuid;
  v_res   uuid;
  v_rule  uuid;
  v_req   boolean;
  v_state text;
  v_msg   text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't216_field_rules failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t216_role', 'T216 Role') RETURNING id INTO v_role;
  SELECT id INTO v_res FROM hr.resources WHERE resource_code = 'employee_records';

  -- 'read' + required: refused.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.field_rules (role_id, resource_id, field_name, access, is_required)
    VALUES (v_role, v_res, 'mobile', 'read', true);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS DISTINCT FROM '23514' THEN
    RAISE EXCEPTION 't216_field_rules failed: read + required expected 23514, got %: %', v_state, v_msg;
  END IF;

  -- 'edit' + required: accepted.
  INSERT INTO hr.field_rules (role_id, resource_id, field_name, access, is_required)
  VALUES (v_role, v_res, 'mobile', 'edit', true) RETURNING id, is_required INTO v_rule, v_req;
  IF NOT v_req THEN
    RAISE EXCEPTION 't216_field_rules failed: is_required was not stored';
  END IF;

  -- Default is not required; turning an existing required rule to 'read' is refused.
  INSERT INTO hr.field_rules (role_id, resource_id, field_name, access)
  VALUES (v_role, v_res, 'email', 'read') RETURNING is_required INTO v_req;
  IF v_req THEN
    RAISE EXCEPTION 't216_field_rules failed: is_required default is not false';
  END IF;
  v_state := NULL;
  BEGIN
    UPDATE hr.field_rules SET access = 'read' WHERE id = v_rule;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS DISTINCT FROM '23514' THEN
    RAISE EXCEPTION 't216_field_rules failed: required rule changed to read expected 23514, got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't216_field_rules failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't216_field_rules failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t216_field_rules
