-- t218_views: v_role_permission_grid has roles x resources rows (false where no
-- permission row); v_audit_log shows the username for an audited change;
-- v_users_with_roles lists current roles and no password column.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't218_views';

DO $$
DECLARE
  v_sa        uuid;
  v_role      uuid;
  v_dist      uuid;
  v_ho        uuid;
  v_div       uuid;
  v_roles     bigint;
  v_resources bigint;
  v_rows      bigint;
  v_count     bigint;
  v_username  text;
  v_text      text;
  v_state     text;
  v_msg       text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't218_views failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  -- Grid: a new role with no permission rows still has one row per resource.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t218_role', 'T218 Role') RETURNING id INTO v_role;
  SELECT count(*) INTO v_roles FROM hr.roles;
  SELECT count(*) INTO v_resources FROM hr.resources;
  SELECT count(*) INTO v_rows FROM hr.v_role_permission_grid;
  IF v_rows <> v_roles * v_resources THEN
    RAISE EXCEPTION 't218_views failed: grid has % rows, expected % x % = %',
      v_rows, v_roles, v_resources, v_roles * v_resources;
  END IF;
  SELECT count(*) INTO v_count
    FROM hr.v_role_permission_grid
   WHERE role_id = v_role
     AND NOT (can_view OR can_create OR can_edit OR can_approve OR can_export)
     AND permission_id IS NULL;
  IF v_count <> v_resources THEN
    RAISE EXCEPTION 't218_views failed: new role has % all-false rows, expected %', v_count, v_resources;
  END IF;
  SELECT count(*) INTO v_count
    FROM hr.v_role_permission_grid g
   WHERE g.role_code = 'super_admin' AND NOT g.can_approve;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't218_views failed: super_admin lacks approve on % resources in the grid', v_count;
  END IF;

  -- Audit view: an office change made as superadmin shows the username.
  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T218-HO', 'T218 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T218-DV', 'T218 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  UPDATE hr.offices SET name_en = 'T218 Division renamed' WHERE id = v_div;

  SELECT username INTO v_username
    FROM hr.v_audit_log
   WHERE table_name = 'hr.offices' AND row_id = v_div AND action = 'update';
  IF v_username IS DISTINCT FROM 'superadmin' THEN
    RAISE EXCEPTION 't218_views failed: audit view shows username %, expected superadmin', v_username;
  END IF;
  SELECT count(*) INTO v_count
    FROM hr.v_audit_log
   WHERE row_id = v_div AND 'name_en' = ANY (changed_columns) AND occurred_at_dhaka IS NOT NULL;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't218_views failed: audit view has % update rows with name_en changed, expected 1', v_count;
  END IF;

  -- Users view: superadmin's current role is listed; there is no password column.
  SELECT roles_text INTO v_text FROM hr.v_users_with_roles WHERE id = v_sa;
  IF v_text NOT LIKE '%super_admin@all_offices%' THEN
    RAISE EXCEPTION 't218_views failed: superadmin roles_text is %', v_text;
  END IF;
  SELECT count(*) INTO v_count
    FROM information_schema.columns
   WHERE table_schema = 'hr' AND table_name = 'v_users_with_roles' AND column_name LIKE '%password_hash%';
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't218_views failed: v_users_with_roles exposes a password hash column';
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't218_views failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't218_views failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t218_views
