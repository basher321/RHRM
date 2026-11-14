-- t31_sessions: a session with ended_at but no end_reason is rejected (23514); a user
-- cannot read another user's sessions.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't31_sessions';

DO $$
DECLARE
  v_sa    uuid;
  v_a     uuid;
  v_b     uuid;
  v_count int;
  v_state text;
  v_msg   text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't31_sessions failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t31_user_a', 'T31 User A', '$argon2id$t31') RETURNING id INTO v_a;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t31_user_b', 'T31 User B', '$argon2id$t31') RETURNING id INTO v_b;

  -- As user A.
  PERFORM set_config('app.user_id', v_a::text, true);

  v_state := NULL;
  BEGIN
    INSERT INTO hr.user_sessions (user_id, token_hash, ended_at, end_reason)
    VALUES (v_a, 't31-token-ended', now(), NULL);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't31_sessions failed: a session with ended_at but no end_reason was accepted';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't31_sessions failed: ended_at without end_reason expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;

  INSERT INTO hr.user_sessions (user_id, token_hash) VALUES (v_a, 't31-token-a');
  SELECT count(*) INTO v_count FROM hr.user_sessions WHERE user_id = v_a;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't31_sessions failed: user A sees % of its own sessions, expected 1', v_count;
  END IF;

  -- As user B: A's session is invisible.
  PERFORM set_config('app.user_id', v_b::text, true);
  SELECT count(*) INTO v_count FROM hr.user_sessions WHERE user_id = v_a;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't31_sessions failed: user B can read % of user A''s sessions', v_count;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't31_sessions failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't31_sessions failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t31_sessions
