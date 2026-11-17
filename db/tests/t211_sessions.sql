-- t211_sessions: start_session for a disabled user fails; resolve_session returns the
-- row and moves last_seen_at; with last_seen_at moved back 16 minutes it returns nothing
-- and the session ends 'timeout'; with started_at 13 hours back it ends 'expired'.
-- Uses the seeded limits (session_timeout_minutes 15, session_absolute_hours 12).
-- now() is fixed inside the transaction, so the limits are crossed by moving the stored
-- times back.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't211_sessions';

DO $$
DECLARE
  v_sa      uuid;
  v_off     uuid;
  v_u       uuid;
  v_sid_a   uuid;
  v_sid_b   uuid;
  v_hash_a  text := repeat('a', 64);
  v_hash_b  text := repeat('b', 64);
  v_row     record;
  v_count   int;
  v_seen    timestamptz;
  v_reason  text;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't211_sessions failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  IF hr.param('session_timeout_minutes')::int <> 15 OR hr.param('session_absolute_hours')::int <> 12 THEN
    RAISE EXCEPTION 't211_sessions failed: expected the seeded limits 15 minutes and 12 hours, found % and %',
      hr.param('session_timeout_minutes'), hr.param('session_absolute_hours');
  END IF;

  INSERT INTO hr.app_users (username, display_name, status)
  VALUES ('t211_off', 'T211 Disabled', 'disabled') RETURNING id INTO v_off;
  INSERT INTO hr.app_users (username, display_name, password_hash, password_changed_at, must_change_password)
  VALUES ('t211_user', 'T211 User', '$argon2id$t211', now(), false) RETURNING id INTO v_u;

  -- A disabled user cannot get a session.
  v_state := NULL;
  BEGIN
    PERFORM hr.start_session(v_off, v_hash_a, '127.0.0.1', 't211');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't211_sessions failed: start_session accepted a disabled user';
  END IF;

  -- A token hash that is not 64 lowercase hex characters is refused.
  v_state := NULL;
  BEGIN
    PERFORM hr.start_session(v_u, 'NOT-A-HASH', '127.0.0.1', 't211');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS DISTINCT FROM '22023' THEN
    RAISE EXCEPTION 't211_sessions failed: a bad token hash expected 22023, got %: %', v_state, v_msg;
  END IF;

  v_sid_a := hr.start_session(v_u, v_hash_a, '127.0.0.1', 't211');

  -- resolve_session returns the row and moves last_seen_at to now().
  PERFORM set_config('app.user_id', v_u::text, true);
  UPDATE hr.user_sessions SET last_seen_at = now() - interval '1 minute' WHERE id = v_sid_a;

  SELECT * INTO v_row FROM hr.resolve_session(v_hash_a);
  IF v_row.session_id IS DISTINCT FROM v_sid_a OR v_row.user_id IS DISTINCT FROM v_u THEN
    RAISE EXCEPTION 't211_sessions failed: resolve_session did not return the open session';
  END IF;
  IF v_row.status <> 'active' OR v_row.must_change_password OR v_row.password_expired THEN
    RAISE EXCEPTION 't211_sessions failed: unexpected flags %', row_to_json(v_row);
  END IF;
  IF v_row.idle_expires_at <> now() + interval '15 minutes' THEN
    RAISE EXCEPTION 't211_sessions failed: idle_expires_at % is not now() + 15 minutes', v_row.idle_expires_at;
  END IF;
  IF v_row.absolute_expires_at <> now() + interval '12 hours' THEN
    RAISE EXCEPTION 't211_sessions failed: absolute_expires_at % is not started_at + 12 hours',
      v_row.absolute_expires_at;
  END IF;
  SELECT last_seen_at INTO v_seen FROM hr.user_sessions WHERE id = v_sid_a;
  IF v_seen <> now() THEN
    RAISE EXCEPTION 't211_sessions failed: last_seen_at was not moved to now()';
  END IF;

  -- Idle for 16 minutes (limit 15): no row, session ended 'timeout'.
  UPDATE hr.user_sessions SET last_seen_at = now() - interval '16 minutes' WHERE id = v_sid_a;
  SELECT count(*) INTO v_count FROM hr.resolve_session(v_hash_a);
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't211_sessions failed: an idle session was still returned';
  END IF;
  SELECT end_reason INTO v_reason FROM hr.user_sessions WHERE id = v_sid_a;
  IF v_reason IS DISTINCT FROM 'timeout' THEN
    RAISE EXCEPTION 't211_sessions failed: idle session end_reason is %, expected timeout', v_reason;
  END IF;
  SELECT count(*) INTO v_count FROM hr.resolve_session(v_hash_a);
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't211_sessions failed: an ended session was returned again';
  END IF;

  -- Started 13 hours ago (limit 12 hours), recently used: ended 'expired'.
  v_sid_b := hr.start_session(v_u, v_hash_b, '127.0.0.1', 't211');
  UPDATE hr.user_sessions SET started_at = now() - interval '13 hours' WHERE id = v_sid_b;
  SELECT count(*) INTO v_count FROM hr.resolve_session(v_hash_b);
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't211_sessions failed: a session past the absolute limit was still returned';
  END IF;
  SELECT end_reason INTO v_reason FROM hr.user_sessions WHERE id = v_sid_b;
  IF v_reason IS DISTINCT FROM 'expired' THEN
    RAISE EXCEPTION 't211_sessions failed: old session end_reason is %, expected expired', v_reason;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't211_sessions failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't211_sessions failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t211_sessions
