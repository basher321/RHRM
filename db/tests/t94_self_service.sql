-- t94_self_service: an employee_self_service user linked to employee A drafts a PF
-- declaration with one nominee at 10000 and submits it; sees none of employee B's
-- declarations; and cannot verify their own declaration (42501).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't94_self_service';

DO $$
DECLARE
  v_sa     uuid;
  v_ess    uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone   uuid;
  v_branch uuid;
  v_a      uuid;
  v_b      uuid;
  v_pf     uuid;
  v_decl   uuid;
  v_status text;
  v_count  int;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't94_self_service failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T94-HO', 'T94 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T94-DV', 'T94 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T94-ZN', 'T94 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T94-BR', 'T94 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;
  SELECT id INTO v_pf FROM hr.nominee_schemes WHERE scheme_code = 'pf';

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T94-A', '9401', '1988-01-01', 'ssc', 'female', '2012-01-01', v_branch) RETURNING id INTO v_a;
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T94-B', '9401', '1989-01-01', 'ssc', 'male', '2013-01-01', v_branch) RETURNING id INTO v_b;

  -- B has a draft declaration, made by the superadmin.
  INSERT INTO hr.nominee_declarations (employee_id, scheme_id, declaration_date, effective_from)
  VALUES (v_b, v_pf, '2026-01-01', '2026-01-01');

  -- Self-service user linked to A.
  INSERT INTO hr.app_users (username, display_name, password_hash, home_office_id, employee_id)
  VALUES ('t94_ess', 'T94 Self Service', '$argon2id$t94', v_branch, v_a) RETURNING id INTO v_ess;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind)
  SELECT v_ess, r.id, 'own_record' FROM hr.roles r WHERE r.role_code = 'employee_self_service';

  -- A drafts and submits their own PF declaration.
  PERFORM set_config('app.user_id', v_ess::text, true);
  INSERT INTO hr.nominee_declarations (employee_id, scheme_id, declaration_date, effective_from)
  VALUES (v_a, v_pf, '2026-01-01', '2026-01-01') RETURNING id INTO v_decl;
  INSERT INTO hr.nominees (declaration_id, name_en, relation, date_of_birth, share_bps, id_kind)
  VALUES (v_decl, 'T94 Husband', 'husband', '1985-01-01', 10000, 'nid');
  UPDATE hr.nominee_declarations SET status = 'submitted' WHERE id = v_decl;
  SELECT status INTO v_status FROM hr.nominee_declarations WHERE id = v_decl;
  IF v_status IS DISTINCT FROM 'submitted' THEN
    RAISE EXCEPTION 't94_self_service failed: the own declaration is %, expected submitted', v_status;
  END IF;

  -- B's declarations are not visible.
  SELECT count(*) INTO v_count FROM hr.nominee_declarations WHERE employee_id = v_b;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't94_self_service failed: the self-service user sees % declaration(s) of another employee', v_count;
  END IF;

  -- Verifying their own declaration fails.
  v_state := NULL;
  BEGIN
    UPDATE hr.nominee_declarations SET status = 'verified' WHERE id = v_decl;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't94_self_service failed: the self-service user verified their own declaration';
  ELSIF v_state <> '42501' THEN
    RAISE EXCEPTION 't94_self_service failed: verifying expected insufficient_privilege (42501), got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't94_self_service failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't94_self_service failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t94_self_service
