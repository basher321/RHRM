-- t26_lockout: 5 failed hr.record_login calls lock the user with locked_until about
-- 30 minutes ahead; a 6th failure keeps it locked (locked_until unchanged) and records
-- the attempt; an unknown username returns 'unknown'.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't26_lockout';

DO $$
DECLARE
  v_sa       uuid;
  v_user     uuid;
  v_result   text;
  v_until    timestamptz;
  v_until6   timestamptz;
  v_fails    int;
  v_count    int;
  i          int;
  v_state    text;
  v_msg      text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't26_lockout failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t26_user', 'T26 User', '$argon2id$t26')
  RETURNING id INTO v_user;

  FOR i IN 1..5 LOOP
    v_result := hr.record_login('t26_user', false, '127.0.0.1', 'bad_password');
    IF i < 5 AND v_result <> 'active' THEN
      RAISE EXCEPTION 't26_lockout failed: after % failure(s) status is %, expected active', i, v_result;
    END IF;
  END LOOP;
  IF v_result <> 'locked' THEN
    RAISE EXCEPTION 't26_lockout failed: after 5 failures status is %, expected locked', v_result;
  END IF;

  SELECT locked_until INTO v_until FROM hr.app_users WHERE id = v_user;
  IF v_until IS NULL
     OR v_until < now() + interval '29 minutes'
     OR v_until > now() + interval '31 minutes' THEN
    RAISE EXCEPTION 't26_lockout failed: locked_until is %, expected about 30 minutes after %', v_until, now();
  END IF;

  -- 6th failure while locked.
  v_result := hr.record_login('t26_user', false, '127.0.0.1', 'bad_password');
  IF v_result <> 'locked' THEN
    RAISE EXCEPTION 't26_lockout failed: 6th failure returned %, expected locked', v_result;
  END IF;
  SELECT locked_until, failed_login_count INTO v_until6, v_fails FROM hr.app_users WHERE id = v_user;
  IF v_until6 IS DISTINCT FROM v_until THEN
    RAISE EXCEPTION 't26_lockout failed: 6th failure changed locked_until from % to %', v_until, v_until6;
  END IF;
  IF v_fails <> 6 THEN
    RAISE EXCEPTION 't26_lockout failed: failed_login_count is %, expected 6', v_fails;
  END IF;
  SELECT count(*) INTO v_count
    FROM hr.login_attempts WHERE username_tried = 't26_user' AND user_id = v_user AND NOT success;
  IF v_count <> 6 THEN
    RAISE EXCEPTION 't26_lockout failed: % failed attempts recorded, expected 6', v_count;
  END IF;

  -- Unknown username.
  v_result := hr.record_login('t26_no_such_user', false, '127.0.0.1', 'bad_password');
  IF v_result IS DISTINCT FROM 'unknown' THEN
    RAISE EXCEPTION 't26_lockout failed: unknown username returned %, expected unknown', v_result;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.login_attempts
                  WHERE username_tried = 't26_no_such_user' AND user_id IS NULL) THEN
    RAISE EXCEPTION 't26_lockout failed: the unknown-username attempt was not recorded with user_id NULL';
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't26_lockout failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't26_lockout failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t26_lockout
