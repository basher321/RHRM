-- t93_checker_lock: the submitter (who also holds approve) cannot verify (23514); a
-- different user with approve can; editing a nominee of a submitted or a verified
-- declaration fails (23514); rejecting without a reason fails on
-- nominee_declarations_reject_reason_ck (23514), with a reason it is rejected.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't93_checker_lock';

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
  v_nom    uuid;
  v_status text;
  v_con    text;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't93_checker_lock failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T93-HO', 'T93 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T93-DV', 'T93 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T93-ZN', 'T93 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T93-BR', 'T93 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;
  SELECT id INTO v_pf  FROM hr.nominee_schemes WHERE scheme_code = 'pf';
  SELECT id INTO v_pen FROM hr.nominee_schemes WHERE scheme_code = 'pension';

  -- The maker also holds approve, so the submitter rule itself is tested.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t93_maker', 'T93 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, r.resource_code = 'nominees', r.resource_code = 'nominees', r.resource_code = 'nominees'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'nominees');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t93_maker', 'T93 Maker', '$argon2id$t93') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T93-1', '9301', '1982-01-01', 'ssc', 'female', '2008-01-01', v_branch) RETURNING id INTO v_emp;

  -- PF declaration: drafted and submitted by the maker.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.nominee_declarations (employee_id, scheme_id, declaration_date, effective_from)
  VALUES (v_emp, v_pf, '2026-01-01', '2026-01-01') RETURNING id INTO v_decl;
  INSERT INTO hr.nominees (declaration_id, name_en, relation, date_of_birth, share_bps, id_kind)
  VALUES (v_decl, 'T93 Husband', 'husband', '1980-01-01', 10000, 'nid') RETURNING id INTO v_nom;
  UPDATE hr.nominee_declarations SET status = 'submitted' WHERE id = v_decl;

  -- Editing a nominee of the submitted declaration fails.
  v_state := NULL;
  BEGIN
    UPDATE hr.nominees SET mobile = '01700000093' WHERE id = v_nom;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't93_checker_lock failed: a nominee of a submitted declaration was edited';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't93_checker_lock failed: editing a nominee while submitted expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;

  -- The submitter tries to verify.
  v_state := NULL;
  BEGIN
    UPDATE hr.nominee_declarations SET status = 'verified' WHERE id = v_decl;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't93_checker_lock failed: the submitter verified their own declaration';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't93_checker_lock failed: submitter verifying expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;

  -- Another user with approve verifies.
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.nominee_declarations SET status = 'verified' WHERE id = v_decl;
  SELECT status INTO v_status FROM hr.nominee_declarations WHERE id = v_decl;
  IF v_status IS DISTINCT FROM 'verified' THEN
    RAISE EXCEPTION 't93_checker_lock failed: after the checker verified, the declaration is %', v_status;
  END IF;

  -- Editing a nominee of the verified declaration fails.
  PERFORM set_config('app.user_id', v_maker::text, true);
  v_state := NULL;
  BEGIN
    UPDATE hr.nominees SET share_bps = 5000 WHERE id = v_nom;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't93_checker_lock failed: a nominee of a verified declaration was edited';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't93_checker_lock failed: editing a nominee while verified expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;

  -- Pension declaration: rejecting needs a reason.
  INSERT INTO hr.nominee_declarations (employee_id, scheme_id, declaration_date, effective_from)
  VALUES (v_emp, v_pen, '2026-01-01', '2026-01-01') RETURNING id INTO v_decl2;
  INSERT INTO hr.nominees (declaration_id, name_en, relation, date_of_birth, share_bps, id_kind)
  VALUES (v_decl2, 'T93 Husband', 'husband', '1980-01-01', 10000, 'nid');
  UPDATE hr.nominee_declarations SET status = 'submitted' WHERE id = v_decl2;

  PERFORM set_config('app.user_id', v_sa::text, true);
  v_state := NULL;
  v_con   := NULL;
  BEGIN
    UPDATE hr.nominee_declarations SET status = 'rejected' WHERE id = v_decl2;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_con = CONSTRAINT_NAME;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't93_checker_lock failed: a declaration was rejected without a reason';
  ELSIF v_state <> '23514' OR v_con IS DISTINCT FROM 'nominee_declarations_reject_reason_ck' THEN
    RAISE EXCEPTION 't93_checker_lock failed: rejecting without a reason expected 23514 on nominee_declarations_reject_reason_ck, got % on %: %',
      v_state, v_con, v_msg;
  END IF;

  UPDATE hr.nominee_declarations SET status = 'rejected', reject_reason = 'T93 signature missing' WHERE id = v_decl2;
  SELECT status INTO v_status FROM hr.nominee_declarations WHERE id = v_decl2;
  IF v_status IS DISTINCT FROM 'rejected' THEN
    RAISE EXCEPTION 't93_checker_lock failed: with a reason the declaration is %, expected rejected', v_status;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't93_checker_lock failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't93_checker_lock failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t93_checker_lock
