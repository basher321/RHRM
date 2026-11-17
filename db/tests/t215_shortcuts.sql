-- t215_shortcuts: a user can add a shortcut to a menu item they can see, not to one they
-- cannot see (RLS, 42501), and cannot read another user's shortcuts.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't215_shortcuts';

DO $$
DECLARE
  v_sa    uuid;
  v_u1    uuid;
  v_u2    uuid;
  v_leave uuid;
  v_admin uuid;
  v_count int;
  v_state text;
  v_msg   text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't215_shortcuts failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_leave FROM hr.menu_items WHERE menu_code = 'leave';
  SELECT id INTO v_admin FROM hr.menu_items WHERE menu_code = 'administration';
  IF v_leave IS NULL OR v_admin IS NULL THEN
    RAISE EXCEPTION 't215_shortcuts failed: menu items leave / administration not seeded';
  END IF;

  -- Two self-service users: they see 'leave' but not 'administration' (users_roles).
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t215_u1', 'T215 User 1', '$argon2id$t215') RETURNING id INTO v_u1;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t215_u2', 'T215 User 2', '$argon2id$t215') RETURNING id INTO v_u2;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind)
  SELECT u.id, r.id, 'own_record'
    FROM hr.roles r CROSS JOIN (VALUES (v_u1), (v_u2)) AS u (id)
   WHERE r.role_code = 'employee_self_service';

  -- U1: a visible item works.
  PERFORM set_config('app.user_id', v_u1::text, true);
  INSERT INTO hr.user_shortcuts (user_id, menu_item_id, sort_order) VALUES (v_u1, v_leave, 10);
  SELECT count(*) INTO v_count FROM hr.user_shortcuts;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't215_shortcuts failed: U1 sees % shortcuts, expected 1', v_count;
  END IF;

  -- U1: an item they cannot see is refused by RLS.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.user_shortcuts (user_id, menu_item_id) VALUES (v_u1, v_admin);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 't215_shortcuts failed: invisible item expected 42501, got %: %', v_state, v_msg;
  END IF;

  -- U2: cannot read U1's shortcut, and cannot add one in U1's name.
  PERFORM set_config('app.user_id', v_u2::text, true);
  SELECT count(*) INTO v_count FROM hr.user_shortcuts WHERE user_id = v_u1;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't215_shortcuts failed: U2 can read % of U1''s shortcuts', v_count;
  END IF;
  v_state := NULL;
  BEGIN
    INSERT INTO hr.user_shortcuts (user_id, menu_item_id) VALUES (v_u1, v_leave);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 't215_shortcuts failed: a shortcut for another user expected 42501, got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't215_shortcuts failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't215_shortcuts failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t215_shortcuts
