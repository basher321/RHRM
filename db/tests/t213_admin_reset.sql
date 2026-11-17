-- t213_admin_reset: a branch admin cannot reset a user of another zone (42501); a zone
-- admin can; the reset ends the user's sessions and forces a password change; unlock
-- clears a lock.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't213_admin_reset';

DO $$
DECLARE
  v_sa      uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_zone_a  uuid;
  v_zone_b  uuid;
  v_br_a    uuid;
  v_br_b    uuid;
  v_users   uuid;
  v_role    uuid;
  v_br_adm  uuid;
  v_zn_adm  uuid;
  v_target  uuid;
  v_sid     uuid;
  v_user    record;
  v_reason  text;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't213_admin_reset failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  -- Offices: division with zone A (branch A1) and zone B (branch B1).
  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T213-HO', 'T213 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T213-DV', 'T213 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T213-ZA', 'T213 Zone A', 'zone', v_div, v_dist) RETURNING id INTO v_zone_a;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T213-ZB', 'T213 Zone B', 'zone', v_div, v_dist) RETURNING id INTO v_zone_b;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T213-A1', 'T213 Branch A1', 'branch', v_zone_a, v_dist) RETURNING id INTO v_br_a;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T213-B1', 'T213 Branch B1', 'branch', v_zone_b, v_dist) RETURNING id INTO v_br_b;

  -- User admin role: view, create and edit users.
  SELECT id INTO v_users FROM hr.resources WHERE resource_code = 'users_roles';
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t213_admin', 'T213 User Admin') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  VALUES (v_role, v_users, true, true, true);

  INSERT INTO hr.app_users (username, display_name, password_hash, home_office_id)
  VALUES ('t213_branch_admin', 'T213 Branch Admin', '$argon2id$t213', v_br_a) RETURNING id INTO v_br_adm;
  INSERT INTO hr.app_users (username, display_name, password_hash, home_office_id)
  VALUES ('t213_zone_admin', 'T213 Zone Admin', '$argon2id$t213', v_zone_b) RETURNING id INTO v_zn_adm;
  INSERT INTO hr.app_users (username, display_name, password_hash, home_office_id, must_change_password)
  VALUES ('t213_target', 'T213 Target', '$argon2id$t213-old', v_br_b, false) RETURNING id INTO v_target;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id)
  VALUES (v_br_adm, v_role, 'office_tree', v_br_a),
         (v_zn_adm, v_role, 'office_tree', v_zone_b);

  v_sid := hr.start_session(v_target, repeat('c', 64), '127.0.0.1', 't213');

  -- The branch admin of zone A cannot reset a user of zone B.
  PERFORM set_config('app.user_id', v_br_adm::text, true);
  v_state := NULL;
  BEGIN
    PERFORM hr.admin_reset_password(v_target, '$argon2id$t213-temp');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't213_admin_reset failed: a branch admin reset a user of another zone';
  ELSIF v_state <> '42501' THEN
    RAISE EXCEPTION 't213_admin_reset failed: reset outside scope expected 42501, got %: %', v_state, v_msg;
  END IF;
  -- Nor unlock one.
  v_state := NULL;
  BEGIN
    PERFORM hr.admin_unlock_user(v_target);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 't213_admin_reset failed: unlock outside scope expected 42501, got %: %', v_state, v_msg;
  END IF;

  -- The zone admin of zone B can.
  PERFORM set_config('app.user_id', v_zn_adm::text, true);
  PERFORM hr.admin_reset_password(v_target, '$argon2id$t213-temp');

  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT password_hash, must_change_password, status, failed_login_count, locked_until
    INTO v_user FROM hr.app_users WHERE id = v_target;
  IF v_user.password_hash <> '$argon2id$t213-temp' OR NOT v_user.must_change_password
     OR v_user.status <> 'active' THEN
    RAISE EXCEPTION 't213_admin_reset failed: after reset the user is %', row_to_json(v_user);
  END IF;

  PERFORM set_config('app.user_id', v_target::text, true);
  SELECT end_reason INTO v_reason FROM hr.user_sessions WHERE id = v_sid;
  IF v_reason IS DISTINCT FROM 'forced' THEN
    RAISE EXCEPTION 't213_admin_reset failed: the user''s session end_reason is %, expected forced', v_reason;
  END IF;

  -- Unlock clears a lock.
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.app_users
     SET status = 'locked', locked_until = now() + interval '30 minutes', failed_login_count = 5
   WHERE id = v_target;

  PERFORM set_config('app.user_id', v_zn_adm::text, true);
  PERFORM hr.admin_unlock_user(v_target);

  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT status, failed_login_count, locked_until INTO v_user FROM hr.app_users WHERE id = v_target;
  IF v_user.status <> 'active' OR v_user.failed_login_count <> 0 OR v_user.locked_until IS NOT NULL THEN
    RAISE EXCEPTION 't213_admin_reset failed: after unlock the user is %', row_to_json(v_user);
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't213_admin_reset failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't213_admin_reset failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t213_admin_reset
