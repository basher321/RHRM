-- 036_sso_password_rules.sql  (specs/42_ops_jobs_backup_sso_deploy.md, part E follow-up)
-- Run as rakub_owner (via db/tools/migrate.ps1).
--
-- A user with auth_source 'sso' signs in only through the directory (IIS Windows sign-in
-- or LDAP) and has no local password, so the local password rules (must change, expiry
-- after password_expiry_days) do not apply to them. Without this, hr.resolve_session
-- reported such users as 'password expired' on every request. 'local' and 'both' users
-- are unchanged. Same signatures and grants as before (CREATE OR REPLACE keeps them).

BEGIN;

CREATE OR REPLACE FUNCTION hr.get_login_user(p_username text)
RETURNS TABLE (user_id uuid, password_hash text, status text, locked_until timestamptz,
               must_change_password boolean, password_expired boolean)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  SELECT u.id, u.password_hash, u.status, u.locked_until,
         u.must_change_password AND u.auth_source <> 'sso',
         u.auth_source <> 'sso'
         AND (u.password_changed_at IS NULL
              OR u.password_changed_at
                 + make_interval(days => hr.param('password_expiry_days')::int) < now())
    FROM hr.app_users u
   WHERE u.username = lower(p_username)
$$;

CREATE OR REPLACE FUNCTION hr.resolve_session(p_token_hash text)
RETURNS TABLE (session_id uuid, user_id uuid, status text, must_change_password boolean,
               password_expired boolean, idle_expires_at timestamptz, absolute_expires_at timestamptz)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_session hr.user_sessions%ROWTYPE;
  v_user    hr.app_users%ROWTYPE;
  v_idle    interval;
  v_abs     interval;
  v_reason  text;
BEGIN
  IF p_token_hash IS NULL OR p_token_hash !~ '^[0-9a-f]{64}$' THEN
    RETURN;
  END IF;

  SELECT * INTO v_session
    FROM hr.user_sessions s
   WHERE s.token_hash = p_token_hash AND s.ended_at IS NULL;
  IF NOT FOUND THEN
    RETURN;
  END IF;
  SELECT * INTO v_user FROM hr.app_users u WHERE u.id = v_session.user_id;

  v_idle := make_interval(mins => hr.param('session_timeout_minutes')::int);
  v_abs  := make_interval(hours => hr.param('session_absolute_hours')::int);

  v_reason := CASE
                WHEN now() > v_session.last_seen_at + v_idle THEN 'timeout'
                WHEN now() > v_session.started_at + v_abs    THEN 'expired'
                WHEN v_user.status IS DISTINCT FROM 'active' THEN 'forced'
              END;

  IF v_reason IS NOT NULL THEN
    UPDATE hr.user_sessions s
       SET ended_at = now(), end_reason = v_reason
     WHERE s.id = v_session.id AND s.ended_at IS NULL;
    RETURN;
  END IF;

  -- Never waits: a concurrent request of the same session already holds and refreshes it.
  UPDATE hr.user_sessions s
     SET last_seen_at = now()
   WHERE s.id = (SELECT l.id FROM hr.user_sessions l
                  WHERE l.id = v_session.id
                    FOR UPDATE SKIP LOCKED);

  RETURN QUERY
  SELECT v_session.id,
         v_user.id,
         v_user.status,
         v_user.must_change_password AND v_user.auth_source <> 'sso',
         v_user.auth_source <> 'sso'
         AND (v_user.password_changed_at IS NULL
              OR v_user.password_changed_at
                 + make_interval(days => hr.param('password_expiry_days')::int) < now()),
         now() + v_idle,
         v_session.started_at + v_abs;
END
$$;

SELECT hr.assert_rls_conventions();

COMMIT;
