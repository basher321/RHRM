-- t40_secrets: set_employee_secret stores ciphertext and last4 (the ciphertext is not
-- the clear value); superadmin can reveal and a sensitive_reveals row is written; a
-- branch_manager gets 'not permitted' (42501) and nothing is logged; without
-- app.enc_key set_employee_secret fails (22023) and nothing is stored.
-- The key below is a fixed dummy value used only inside this test transaction.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't40_secrets';
SET LOCAL app.enc_key    = 't40-dummy-key-not-a-real-secret';

DO $$
DECLARE
  c_nid    constant text := '1234567890123';   -- dummy 13-digit NID
  v_sa     uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone   uuid;
  v_branch uuid;
  v_emp    uuid;
  v_bm     uuid;
  v_enc    bytea;
  v_last4  text;
  v_clear  text;
  v_before bigint;
  v_after  bigint;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't40_secrets failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T40-HO', 'T40 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T40-DV', 'T40 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T40-ZN', 'T40 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T40-BR', 'T40 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T40-1', '4001', '1984-09-09', 'nid', 'male', '2009-01-01', v_branch)
  RETURNING id INTO v_emp;

  -- Store the NID.
  PERFORM hr.set_employee_secret(v_emp, 'nid', c_nid);
  SELECT nid_enc, nid_last4 INTO v_enc, v_last4 FROM hr.employees WHERE id = v_emp;
  IF v_enc IS NULL OR v_last4 IS DISTINCT FROM right(c_nid, 4) THEN
    RAISE EXCEPTION 't40_secrets failed: nid_enc or nid_last4 not stored (last4 = %)', v_last4;
  END IF;
  IF v_enc = convert_to(c_nid, 'UTF8') THEN
    RAISE EXCEPTION 't40_secrets failed: nid_enc holds the clear value';
  END IF;

  -- Superadmin reveals; one log row is written.
  SELECT count(*) INTO v_before FROM hr.sensitive_reveals WHERE employee_id = v_emp;
  v_clear := hr.reveal_employee_secret(v_emp, 'nid');
  SELECT count(*) INTO v_after FROM hr.sensitive_reveals WHERE employee_id = v_emp;
  IF v_clear IS DISTINCT FROM c_nid THEN
    RAISE EXCEPTION 't40_secrets failed: superadmin reveal did not return the stored NID';
  END IF;
  IF v_after <> v_before + 1 THEN
    RAISE EXCEPTION 't40_secrets failed: reveal wrote % sensitive_reveals row(s), expected 1', v_after - v_before;
  END IF;

  -- A branch_manager who can see the employee is not permitted (nid_enc hidden).
  INSERT INTO hr.app_users (username, display_name, password_hash, home_office_id)
  VALUES ('t40_bm', 'T40 Branch Manager', '$argon2id$t40', v_branch) RETURNING id INTO v_bm;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id)
  SELECT v_bm, r.id, 'office_tree', v_branch FROM hr.roles r WHERE r.role_code = 'branch_manager';

  PERFORM set_config('app.user_id', v_bm::text, true);
  v_state := NULL;
  BEGIN
    v_clear := hr.reveal_employee_secret(v_emp, 'nid');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  PERFORM set_config('app.user_id', v_sa::text, true);
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't40_secrets failed: a branch_manager revealed an NID';
  ELSIF v_state <> '42501' OR position('not permitted' IN v_msg) = 0 THEN
    RAISE EXCEPTION 't40_secrets failed: branch_manager reveal expected 42501 not permitted, got %: %', v_state, v_msg;
  END IF;
  SELECT count(*) INTO v_before FROM hr.sensitive_reveals WHERE employee_id = v_emp;
  IF v_before <> v_after THEN
    RAISE EXCEPTION 't40_secrets failed: the refused reveal was logged';
  END IF;

  -- Without app.enc_key nothing is stored.
  PERFORM set_config('app.enc_key', '', true);
  v_state := NULL;
  BEGIN
    PERFORM hr.set_employee_secret(v_emp, 'etin', '123456789012');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't40_secrets failed: set_employee_secret worked without app.enc_key';
  ELSIF v_state <> '22023' OR position('app.enc_key' IN v_msg) = 0 THEN
    RAISE EXCEPTION 't40_secrets failed: missing key expected 22023 naming app.enc_key, got %: %', v_state, v_msg;
  END IF;
  IF EXISTS (SELECT 1 FROM hr.employees WHERE id = v_emp AND (etin_enc IS NOT NULL OR etin_last4 IS NOT NULL)) THEN
    RAISE EXCEPTION 't40_secrets failed: an E-TIN was stored without app.enc_key';
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't40_secrets failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't40_secrets failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t40_secrets
