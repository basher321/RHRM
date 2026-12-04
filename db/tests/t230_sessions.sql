-- t230_sessions: hr.end_stale_sessions() ends sessions idle beyond session_timeout_minutes
-- ('timeout') and sessions older than session_absolute_hours ('expired'), and leaves open
-- sessions within both limits. Sessions are opened with hr.start_session (now()); the
-- limits are set inside the test (negative values make 'now' already too late).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't230_sessions';

DO $$
DECLARE
  v_sa    uuid;
  v_u     uuid;
  v_idle  uuid;
  v_old   uuid;
  v_fresh uuid;
  v_s     hr.user_sessions%ROWTYPE;
  v_state text;
  v_msg   text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  PERFORM set_config('app.user_id', v_sa::text, true);
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t230_u', 'T230 User', '$argon2id$t230') RETURNING id INTO v_u;

  -- Idle: timeout already passed, absolute limit far away.
  v_idle := hr.start_session(v_u, encode(sha256('t230-idle'::bytea), 'hex'), '127.0.0.1', 't230');
  UPDATE hr.system_parameters SET param_value = '-1' WHERE param_key = 'session_timeout_minutes';
  UPDATE hr.system_parameters SET param_value = '1000' WHERE param_key = 'session_absolute_hours';
  PERFORM hr.end_stale_sessions();
  PERFORM set_config('app.user_id', v_u::text, true);  -- RLS: users see their own sessions
  SELECT * INTO v_s FROM hr.user_sessions WHERE id = v_idle;
  IF v_s.end_reason IS DISTINCT FROM 'timeout' THEN
    RAISE EXCEPTION 't230_sessions failed: idle session end_reason %', v_s.end_reason;
  END IF;

  -- Too old: the absolute limit already passed.
  PERFORM set_config('app.user_id', v_sa::text, true);
  v_old := hr.start_session(v_u, encode(sha256('t230-old'::bytea), 'hex'), '127.0.0.1', 't230');
  UPDATE hr.system_parameters SET param_value = '1000' WHERE param_key = 'session_timeout_minutes';
  UPDATE hr.system_parameters SET param_value = '-1' WHERE param_key = 'session_absolute_hours';
  PERFORM hr.end_stale_sessions();
  PERFORM set_config('app.user_id', v_u::text, true);  -- RLS: users see their own sessions
  SELECT * INTO v_s FROM hr.user_sessions WHERE id = v_old;
  IF v_s.end_reason IS DISTINCT FROM 'expired' THEN
    RAISE EXCEPTION 't230_sessions failed: old session end_reason %', v_s.end_reason;
  END IF;

  -- Within both limits: stays open.
  PERFORM set_config('app.user_id', v_sa::text, true);
  v_fresh := hr.start_session(v_u, encode(sha256('t230-fresh'::bytea), 'hex'), '127.0.0.1', 't230');
  UPDATE hr.system_parameters SET param_value = '30' WHERE param_key = 'session_timeout_minutes';
  UPDATE hr.system_parameters SET param_value = '12' WHERE param_key = 'session_absolute_hours';
  PERFORM hr.end_stale_sessions();
  PERFORM set_config('app.user_id', v_u::text, true);  -- RLS: users see their own sessions
  SELECT * INTO v_s FROM hr.user_sessions WHERE id = v_fresh;
  IF v_s.ended_at IS NOT NULL THEN
    RAISE EXCEPTION 't230_sessions failed: the fresh session was ended (%)', v_s.end_reason;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't230_sessions failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't230_sessions failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t230_sessions
