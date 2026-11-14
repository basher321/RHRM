-- t91_minor: on a declaration dated 2026-01-01, a 10-year-old nominee without a guardian
-- fails (23514) and with guardian_name and guardian_relation is accepted; id_kind
-- 'none' for an adult fails (23514).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't91_minor';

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
  v_decl   uuid;
  v_count  int;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't91_minor failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T91-HO', 'T91 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T91-DV', 'T91 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T91-ZN', 'T91 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T91-BR', 'T91 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;
  SELECT id INTO v_pf FROM hr.nominee_schemes WHERE scheme_code = 'pf';

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t91_maker', 'T91 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, r.resource_code = 'nominees', r.resource_code = 'nominees', r.resource_code = 'nominees'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'nominees');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t91_maker', 'T91 Maker', '$argon2id$t91') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T91-1', '9101', '1980-01-01', 'ssc', 'male', '2005-01-01', v_branch) RETURNING id INTO v_emp;

  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.nominee_declarations (employee_id, scheme_id, declaration_date, effective_from)
  VALUES (v_emp, v_pf, '2026-01-01', '2026-01-01') RETURNING id INTO v_decl;

  -- 10-year-old without a guardian.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.nominees (declaration_id, name_en, relation, date_of_birth, share_bps, id_kind)
    VALUES (v_decl, 'T91 Daughter', 'daughter', '2016-01-01', 10000, 'birth_certificate');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't91_minor failed: a 10-year-old nominee without a guardian was accepted';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't91_minor failed: minor without guardian expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;

  -- The same nominee with a guardian (and id_kind none, allowed for a minor).
  INSERT INTO hr.nominees (declaration_id, name_en, relation, date_of_birth, share_bps, id_kind,
                           guardian_name, guardian_relation)
  VALUES (v_decl, 'T91 Daughter', 'daughter', '2016-01-01', 10000, 'none', 'T91 Guardian', 'mother');
  SELECT count(*) INTO v_count FROM hr.nominees WHERE declaration_id = v_decl;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't91_minor failed: the minor with a guardian was not stored (% row(s))', v_count;
  END IF;

  -- An adult with id_kind none.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.nominees (declaration_id, name_en, relation, date_of_birth, share_bps, id_kind)
    VALUES (v_decl, 'T91 Brother', 'brother', '1990-01-01', 1000, 'none');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't91_minor failed: id_kind none was accepted for an adult';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't91_minor failed: adult with id_kind none expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't91_minor failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't91_minor failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t91_minor
