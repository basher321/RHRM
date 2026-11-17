-- t212_passwords: change_own_password sets the hash and clears must_change_password;
-- the old hash appears in password history. Without a signed-in user it is refused.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't212_passwords';

DO $$
DECLARE
  v_sa      uuid;
  v_u       uuid;
  v_hash    text;
  v_must    boolean;
  v_changed timestamptz;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't212_passwords failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  INSERT INTO hr.app_users (username, display_name, password_hash, must_change_password)
  VALUES ('t212_user', 'T212 User', '$argon2id$t212-old', true) RETURNING id INTO v_u;

  -- No signed-in user: refused.
  PERFORM set_config('app.user_id', '', true);
  v_state := NULL;
  BEGIN
    PERFORM hr.change_own_password('$argon2id$t212-none');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 't212_passwords failed: change without a user expected 42501, got %: %', v_state, v_msg;
  END IF;

  -- As the user.
  PERFORM set_config('app.user_id', v_u::text, true);
  PERFORM hr.change_own_password('$argon2id$t212-new');

  SELECT password_hash, must_change_password, password_changed_at
    INTO v_hash, v_must, v_changed
    FROM hr.app_users WHERE id = v_u;
  IF v_hash IS DISTINCT FROM '$argon2id$t212-new' THEN
    RAISE EXCEPTION 't212_passwords failed: the new hash was not stored';
  END IF;
  IF v_must THEN
    RAISE EXCEPTION 't212_passwords failed: must_change_password is still true';
  END IF;
  IF v_changed IS DISTINCT FROM now() THEN
    RAISE EXCEPTION 't212_passwords failed: password_changed_at is not now()';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM hr.recent_password_hashes(v_u) AS h (password_hash)
                  WHERE h.password_hash = '$argon2id$t212-old') THEN
    RAISE EXCEPTION 't212_passwords failed: the old hash is not in password history';
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't212_passwords failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't212_passwords failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t212_passwords
