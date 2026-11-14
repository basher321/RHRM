-- t90_shares: submitting a declaration with shares 6000 + 3000 fails (23514); with
-- 6000 + 4000 it submits; a nominee share of 0 or 10001 fails (23514).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't90_shares';

DO $$
DECLARE
  v_sa     uuid;
  v_maker  uuid;
  v_role   uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone   uuid;
  v_branch uuid;
  v_emp    uuid;
  v_pf     uuid;
  v_pen    uuid;
  v_decl   uuid;
  v_decl2  uuid;
  v_son    uuid;
  v_status text;
  v_try    int;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't90_shares failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T90-HO', 'T90 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T90-DV', 'T90 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T90-ZN', 'T90 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T90-BR', 'T90 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;
  SELECT id INTO v_pf  FROM hr.nominee_schemes WHERE scheme_code = 'pf';
  SELECT id INTO v_pen FROM hr.nominee_schemes WHERE scheme_code = 'pension';

  -- Maker: view, create, edit and approve on nominees, all offices.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t90_maker', 'T90 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, r.resource_code = 'nominees', r.resource_code = 'nominees', r.resource_code = 'nominees'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'nominees');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t90_maker', 'T90 Maker', '$argon2id$t90') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T90-1', '9001', '1985-01-01', 'ssc', 'male', '2010-01-01', v_branch) RETURNING id INTO v_emp;

  -- 6000 + 3000: submit fails.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.nominee_declarations (employee_id, scheme_id, declaration_date, effective_from)
  VALUES (v_emp, v_pf, '2026-01-01', '2026-01-01') RETURNING id INTO v_decl;
  INSERT INTO hr.nominees (declaration_id, name_en, relation, date_of_birth, share_bps, id_kind, sort_order)
  VALUES (v_decl, 'T90 Wife', 'wife', '1988-01-01', 6000, 'nid', 1);
  INSERT INTO hr.nominees (declaration_id, name_en, relation, date_of_birth, share_bps, id_kind, sort_order)
  VALUES (v_decl, 'T90 Son', 'son', '2005-01-01', 3000, 'nid', 2) RETURNING id INTO v_son;

  v_state := NULL;
  BEGIN
    UPDATE hr.nominee_declarations SET status = 'submitted' WHERE id = v_decl;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't90_shares failed: a declaration with shares 6000 + 3000 was submitted';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't90_shares failed: submitting 6000 + 3000 expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;

  -- 6000 + 4000: submits.
  UPDATE hr.nominees SET share_bps = 4000 WHERE id = v_son;
  UPDATE hr.nominee_declarations SET status = 'submitted' WHERE id = v_decl;
  SELECT status INTO v_status FROM hr.nominee_declarations WHERE id = v_decl;
  IF v_status IS DISTINCT FROM 'submitted' THEN
    RAISE EXCEPTION 't90_shares failed: with 6000 + 4000 the declaration is %, expected submitted', v_status;
  END IF;

  -- Share 0 and 10001 fail.
  INSERT INTO hr.nominee_declarations (employee_id, scheme_id, declaration_date, effective_from)
  VALUES (v_emp, v_pen, '2026-01-01', '2026-01-01') RETURNING id INTO v_decl2;
  FOREACH v_try IN ARRAY ARRAY[0, 10001] LOOP
    v_state := NULL;
    BEGIN
      INSERT INTO hr.nominees (declaration_id, name_en, relation, date_of_birth, share_bps, id_kind)
      VALUES (v_decl2, 'T90 Mother', 'mother', '1960-01-01', v_try, 'nid');
    EXCEPTION WHEN OTHERS THEN
      GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
    END;
    IF v_state IS NULL THEN
      RAISE EXCEPTION 't90_shares failed: a nominee share of % was accepted', v_try;
    ELSIF v_state <> '23514' THEN
      RAISE EXCEPTION 't90_shares failed: share % expected check_violation (23514), got %: %', v_try, v_state, v_msg;
    END IF;
  END LOOP;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't90_shares failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't90_shares failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t90_shares
