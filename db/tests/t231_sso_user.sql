-- t231_sso_user: a user with auth_source 'sso' and sso_subject 'rakub\t231' is found by
-- hr.get_sso_user('RAKUB\T231') (case-insensitive) with status 'active'; a local user is
-- not; hr.get_login_auth_source gives 'sso' and the subject; auth_source 'sso' without
-- sso_subject fails with 23514.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't231_sso_user';

DO $$
DECLARE
  v_sa    uuid;
  v_u     uuid;
  v_r     record;
  v_state text;
  v_msg   text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  PERFORM set_config('app.user_id', v_sa::text, true);
  INSERT INTO hr.app_users (username, display_name, password_hash, auth_source, sso_subject)
  VALUES ('t231_sso', 'T231 SSO', '$argon2id$t231', 'sso', E'rakub\\t231') RETURNING id INTO v_u;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t231_local', 'T231 Local', '$argon2id$t231');

  SELECT * INTO v_r FROM hr.get_sso_user(E'RAKUB\\T231');
  IF v_r.user_id IS DISTINCT FROM v_u OR v_r.status <> 'active' THEN
    RAISE EXCEPTION 't231_sso_user failed: get_sso_user returned %', v_r;
  END IF;
  IF EXISTS (SELECT 1 FROM hr.get_sso_user('t231_local')) THEN
    RAISE EXCEPTION 't231_sso_user failed: a local user was found by subject';
  END IF;
  SELECT * INTO v_r FROM hr.get_login_auth_source('T231_SSO');
  IF v_r.auth_source <> 'sso' OR v_r.sso_subject <> E'rakub\\t231' THEN
    RAISE EXCEPTION 't231_sso_user failed: get_login_auth_source returned %', v_r;
  END IF;

  v_state := NULL;
  BEGIN
    INSERT INTO hr.app_users (username, display_name, password_hash, auth_source)
    VALUES ('t231_bad', 'T231 Bad', '$argon2id$t231', 'sso');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
  END;
  IF v_state IS DISTINCT FROM '23514' THEN
    RAISE EXCEPTION 't231_sso_user failed: sso without subject expected 23514, got %', v_state;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't231_sso_user failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't231_sso_user failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t231_sso_user
