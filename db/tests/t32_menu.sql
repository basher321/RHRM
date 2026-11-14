-- t32_menu: hr.user_menu for an employee_self_service user shows employees and leave
-- but not payroll or administration; dashboard always shows.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't32_menu';

DO $$
DECLARE
  v_sa    uuid;
  v_user  uuid;
  v_menu  text[];
  v_state text;
  v_msg   text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't32_menu failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t32_ess', 'T32 Self Service', '$argon2id$t32') RETURNING id INTO v_user;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind)
  SELECT v_user, r.id, 'own_record' FROM hr.roles r WHERE r.role_code = 'employee_self_service';

  -- As the self-service user.
  PERFORM set_config('app.user_id', v_user::text, true);
  SELECT array_agg(m.menu_code) INTO v_menu FROM hr.user_menu() AS m;

  IF NOT (coalesce(v_menu, '{}') @> ARRAY['dashboard', 'employees', 'leave']) THEN
    RAISE EXCEPTION 't32_menu failed: menu % is missing dashboard, employees or leave', v_menu;
  END IF;
  IF coalesce(v_menu, '{}') && ARRAY['payroll', 'administration'] THEN
    RAISE EXCEPTION 't32_menu failed: menu % shows payroll or administration', v_menu;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't32_menu failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't32_menu failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t32_menu
