-- t28_scope: office_tree on a zone covers the zone and its branches; own_office covers
-- only the zone; all_offices covers every office.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't28_scope';

DO $$
DECLARE
  v_sa     uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone   uuid;
  v_zone2  uuid;
  v_b1     uuid;
  v_b2     uuid;
  v_role   uuid;
  v_tree   uuid;
  v_own    uuid;
  v_all    uuid;
  v_got    uuid[];
  v_count  bigint;
  v_total  bigint;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't28_scope failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  -- Test offices: HO > division > zone (2 branches), plus a second zone.
  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T28-HO', 'T28 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T28-DV', 'T28 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T28-ZN', 'T28 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T28-ZN2', 'T28 Zone 2', 'zone', v_div, v_dist) RETURNING id INTO v_zone2;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T28-BR1', 'T28 Branch 1', 'branch', v_zone, v_dist) RETURNING id INTO v_b1;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T28-BR2', 'T28 Branch 2', 'branch', v_zone, v_dist) RETURNING id INTO v_b2;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t28_role', 'T28 Role') RETURNING id INTO v_role;

  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t28_tree', 'T28 Tree', '$argon2id$t28') RETURNING id INTO v_tree;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t28_own', 'T28 Own', '$argon2id$t28') RETURNING id INTO v_own;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t28_all', 'T28 All', '$argon2id$t28') RETURNING id INTO v_all;

  INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id)
  VALUES (v_tree, v_role, 'office_tree', v_zone),
         (v_own,  v_role, 'own_office',  v_zone),
         (v_all,  v_role, 'all_offices', NULL);

  -- office_tree on the zone: the zone and its two branches.
  SELECT array_agg(s.id ORDER BY s.id) INTO v_got FROM hr.user_scope_offices(v_tree) AS s (id);
  IF v_got IS DISTINCT FROM (SELECT array_agg(x ORDER BY x) FROM unnest(ARRAY[v_zone, v_b1, v_b2]) AS x) THEN
    RAISE EXCEPTION 't28_scope failed: office_tree on the zone returned % office(s), expected the zone and its 2 branches',
      coalesce(cardinality(v_got), 0);
  END IF;

  -- own_office on the zone: only the zone.
  SELECT array_agg(s.id) INTO v_got FROM hr.user_scope_offices(v_own) AS s (id);
  IF v_got IS DISTINCT FROM ARRAY[v_zone] THEN
    RAISE EXCEPTION 't28_scope failed: own_office on the zone returned % office(s), expected only the zone',
      coalesce(cardinality(v_got), 0);
  END IF;

  -- all_offices: every office.
  SELECT count(*) INTO v_count FROM hr.user_scope_offices(v_all);
  SELECT count(*) INTO v_total FROM hr.offices;
  IF v_count <> v_total THEN
    RAISE EXCEPTION 't28_scope failed: all_offices returned % office(s), expected %', v_count, v_total;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't28_scope failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't28_scope failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t28_scope
