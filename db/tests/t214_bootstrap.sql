-- t214_bootstrap: bootstrap_superadmin works once and then raises 'already initialised'.
-- If the superadmin password was already set (app.cli has been run), the test first
-- returns superadmin to the seeded state (disabled, no password) inside its own
-- transaction, which is rolled back.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't214_bootstrap';

DO $$
DECLARE
  v_sa    uuid;
  v_user  record;
  v_state text;
  v_msg   text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't214_bootstrap failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  UPDATE hr.app_users
     SET status = 'disabled', password_hash = NULL, must_change_password = true
   WHERE id = v_sa AND password_hash IS NOT NULL;

  PERFORM hr.bootstrap_superadmin('$argon2id$t214-first');

  SELECT password_hash, status, must_change_password INTO v_user FROM hr.app_users WHERE id = v_sa;
  IF v_user.password_hash <> '$argon2id$t214-first' OR v_user.status <> 'active'
     OR NOT v_user.must_change_password THEN
    RAISE EXCEPTION 't214_bootstrap failed: after bootstrap superadmin is %', row_to_json(v_user);
  END IF;

  v_state := NULL;
  BEGIN
    PERFORM hr.bootstrap_superadmin('$argon2id$t214-second');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't214_bootstrap failed: a second bootstrap was accepted';
  ELSIF v_msg NOT LIKE '%already initialised%' THEN
    RAISE EXCEPTION 't214_bootstrap failed: second bootstrap expected ''already initialised'', got %: %', v_state, v_msg;
  END IF;

  SELECT password_hash INTO v_user FROM hr.app_users WHERE id = v_sa;
  IF v_user.password_hash <> '$argon2id$t214-first' THEN
    RAISE EXCEPTION 't214_bootstrap failed: the second bootstrap changed the password';
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't214_bootstrap failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't214_bootstrap failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t214_bootstrap
