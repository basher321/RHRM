-- t232_company_profile: the profile is one row; rakub_app cannot insert or delete it; an
-- edit needs system_parameters edit; the public function works without a user and never
-- returns storage keys.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't232_company_profile';

DO $$
DECLARE
  v_sa    uuid;
  v_u     uuid;
  v_n     integer;
  v_cols  text[];
  v_state text;
  v_msg   text;
BEGIN
  SELECT count(*) INTO v_n FROM hr.public_company_profile();
  IF v_n <> 1 THEN
    RAISE EXCEPTION 't232_company_profile failed: public profile rows %', v_n;
  END IF;
  SELECT array_agg(a.attname::text) INTO v_cols
    FROM pg_proc p, unnest(p.proargnames) AS a(attname)
   WHERE p.oid = 'hr.public_company_profile()'::regprocedure;
  IF EXISTS (SELECT 1 FROM unnest(v_cols) c WHERE c LIKE '%storage%') THEN
    RAISE EXCEPTION 't232_company_profile failed: the public function returns a storage key';
  END IF;

  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  PERFORM set_config('app.user_id', v_sa::text, true);

  BEGIN
    INSERT INTO hr.company_profile (id, name_en, short_name) VALUES (1, 'x', 'x');
    RAISE EXCEPTION 't232_company_profile failed: insert allowed';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    DELETE FROM hr.company_profile WHERE id = 1;
    RAISE EXCEPTION 't232_company_profile failed: delete allowed';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;

  UPDATE hr.company_profile SET dept_line = 'T232 line' WHERE id = 1;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  IF v_n <> 1 THEN
    RAISE EXCEPTION 't232_company_profile failed: superadmin could not edit';
  END IF;

  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t232_u', 'T232 User', '$argon2id$t232') RETURNING id INTO v_u;
  PERFORM set_config('app.user_id', v_u::text, true);
  UPDATE hr.company_profile SET dept_line = 'T232 other' WHERE id = 1;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  IF v_n <> 0 THEN
    RAISE EXCEPTION 't232_company_profile failed: a user without system_parameters edit changed it';
  END IF;
  SELECT count(*) INTO v_n FROM hr.company_profile WHERE dept_line = 'T232 line';
  IF v_n <> 1 THEN
    RAISE EXCEPTION 't232_company_profile failed: any signed-in user must read the profile';
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't232_company_profile failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't232_company_profile failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t232_company_profile
