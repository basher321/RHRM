-- t25_user_rules: a non-argon2id hash is rejected (23514); an active user without a
-- hash is rejected (23514); changing a hash writes the old one to password history.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't25_user_rules';

DO $$
DECLARE
  v_sa    uuid;
  v_user  uuid;
  v_count int;
  v_hash  text;
  v_state text;
  v_msg   text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't25_user_rules failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  -- Non-argon2id hash.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.app_users (username, display_name, password_hash)
    VALUES ('t25_bcrypt', 'T25 Bcrypt', '$2b$12$t25notargon');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't25_user_rules failed: a non-argon2id password_hash was accepted';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't25_user_rules failed: non-argon2id hash expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;

  -- Active user without a hash.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.app_users (username, display_name, status, password_hash)
    VALUES ('t25_nohash', 'T25 No Hash', 'active', NULL);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't25_user_rules failed: an active user without a password_hash was accepted';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't25_user_rules failed: active user without hash expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;

  -- Changing the hash keeps the old one.
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t25_user', 'T25 User', '$argon2id$t25-old')
  RETURNING id INTO v_user;
  UPDATE hr.app_users SET password_hash = '$argon2id$t25-new' WHERE id = v_user;

  SELECT count(*), min(password_hash) INTO v_count, v_hash
    FROM hr.user_password_history WHERE user_id = v_user;
  IF v_count <> 1 OR v_hash IS DISTINCT FROM '$argon2id$t25-old' THEN
    RAISE EXCEPTION 't25_user_rules failed: expected 1 history row with the old hash, found % row(s), hash %', v_count, v_hash;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't25_user_rules failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't25_user_rules failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t25_user_rules
