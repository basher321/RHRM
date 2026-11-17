-- 024_auth_support.sql  (spec 31 - Sign-in, sessions and access checks, Contract A)
-- Run as rakub_owner (via db/tools/migrate.ps1).
-- Database support for the backend's sign-in: start, resolve and end sessions with the
-- parameterised timeouts, change and reset passwords, unlock users and set the first
-- superadmin password. No new tables; builds on 005_security (specs/04).
--
-- Every function here is SECURITY DEFINER owned by rakub_owner (so only the owner_all
-- policies apply inside), SET search_path = hr, pg_temp, EXECUTE to rakub_app only.
-- Functions that change another user's data check the caller themselves, as CLAUDE.md
-- requires: users_roles 'edit' and can_see_office(the user's home office); an is_system
-- user only for a super_admin caller. An unknown user id gets the same 'not allowed'
-- error (42501) as a user outside the caller's scope, so the answer never tells which
-- user ids exist.
--
-- The backend never sends a plain token or password: sessions are found by the SHA-256
-- of the token (64 lowercase hex characters) and passwords arrive as argon2id hashes.
--
-- Timeouts come from hr.system_parameters: session_timeout_minutes (idle) and
-- session_absolute_hours (from started_at); password_expiry_days for password_expired.
--
-- Concurrency: hr.resolve_session runs at the start of every request. It refreshes
-- last_seen_at with FOR UPDATE SKIP LOCKED, so parallel requests of one session never
-- wait for each other: when another open request holds the row, that request is already
-- refreshing it.

BEGIN;

-- Sessions ----------------------------------------------------------------------------

-- Starts a session for an active user. Called by the backend after the password has
-- been verified (before app.user_id is known), so it takes the user explicitly.
CREATE FUNCTION hr.start_session(p_user_id uuid, p_token_hash text, p_client_ip text, p_user_agent text)
RETURNS uuid
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_id uuid;
BEGIN
  IF p_token_hash IS NULL OR p_token_hash !~ '^[0-9a-f]{64}$' THEN
    RAISE EXCEPTION 'start_session: the token hash must be 64 lowercase hex characters'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.app_users u WHERE u.id = p_user_id AND u.status = 'active') THEN
    RAISE EXCEPTION 'start_session: user % does not exist or is not active', p_user_id
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;

  INSERT INTO hr.user_sessions (user_id, token_hash, client_ip, user_agent)
  VALUES (p_user_id, p_token_hash, left(p_client_ip, 100), left(p_user_agent, 500))
  RETURNING id INTO v_id;
  RETURN v_id;
END
$$;

-- Finds an open session. Ends it and returns no row when it is idle too long
-- ('timeout'), older than the absolute limit ('expired') or its user is no longer
-- active ('forced'); otherwise refreshes last_seen_at and returns it.
CREATE FUNCTION hr.resolve_session(p_token_hash text)
RETURNS TABLE (session_id uuid, user_id uuid, status text, must_change_password boolean,
               password_expired boolean, idle_expires_at timestamptz,
               absolute_expires_at timestamptz)
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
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
         v_user.must_change_password,
         (v_user.password_changed_at IS NULL
          OR v_user.password_changed_at
             + make_interval(days => hr.param('password_expiry_days')::int) < now()),
         now() + v_idle,
         v_session.started_at + v_abs;
END
$$;

-- Ends one open session (sign-out). Knowing the token hash is the permission.
CREATE FUNCTION hr.end_session(p_token_hash text, p_reason text) RETURNS void
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
BEGIN
  UPDATE hr.user_sessions s
     SET ended_at = now(), end_reason = p_reason
   WHERE s.token_hash = p_token_hash AND s.ended_at IS NULL;
END
$$;

-- Ends every open session of a user; returns how many were ended (used by
-- hr.admin_reset_password). Only for the user themselves, or a caller with users_roles
-- 'edit' who can see the user's home office (an is_system user: super_admin only).
CREATE FUNCTION hr.end_user_sessions(p_user_id uuid, p_reason text)
RETURNS integer
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_me     uuid := hr.current_user_id();
  v_target hr.app_users%ROWTYPE;
  v_count  integer;
BEGIN
  IF p_user_id IS DISTINCT FROM v_me OR v_me IS NULL THEN
    SELECT * INTO v_target FROM hr.app_users u WHERE u.id = p_user_id;
    IF v_me IS NULL OR NOT FOUND
       OR NOT COALESCE(hr.has_permission('users_roles', 'edit', v_me), false)
       OR NOT COALESCE(hr.can_see_office(v_target.home_office_id), false)
       OR (v_target.is_system
           AND NOT COALESCE(hr.holds_role((SELECT r.id FROM hr.roles r WHERE r.role_code = 'super_admin'), v_me),
                            false)) THEN
      RAISE EXCEPTION 'Not allowed to end the sessions of user %', p_user_id
        USING ERRCODE = 'insufficient_privilege';
    END IF;
  END IF;

  UPDATE hr.user_sessions s
     SET ended_at = now(), end_reason = p_reason
   WHERE s.user_id = p_user_id AND s.ended_at IS NULL;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END
$$;

-- Passwords ---------------------------------------------------------------------------

-- The signed-in user's own change. The old hash goes to hr.user_password_history via
-- trg_password_history (005).
CREATE FUNCTION hr.change_own_password(p_new_hash text) RETURNS void
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_me uuid := hr.current_user_id();
BEGIN
  IF v_me IS NULL THEN
    RAISE EXCEPTION 'change_own_password: no signed-in user (app.user_id is not set)'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  UPDATE hr.app_users u
     SET password_hash        = p_new_hash,
         password_changed_at  = now(),
         must_change_password = false
   WHERE u.id = v_me AND u.status = 'active';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'change_own_password: user % does not exist or is not active', v_me
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
END
$$;

-- An administrator sets a temporary password: the user must change it at the next
-- sign-in, any lock is cleared and all the user's sessions end.
CREATE FUNCTION hr.admin_reset_password(p_user_id uuid, p_temp_hash text) RETURNS void
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_me     uuid := hr.current_user_id();
  v_target hr.app_users%ROWTYPE;
BEGIN
  SELECT * INTO v_target FROM hr.app_users u WHERE u.id = p_user_id;
  IF v_me IS NULL OR NOT FOUND
     OR NOT COALESCE(hr.has_permission('users_roles', 'edit', v_me), false)
     OR NOT COALESCE(hr.can_see_office(v_target.home_office_id), false)
     OR (v_target.is_system
         AND NOT COALESCE(hr.holds_role((SELECT r.id FROM hr.roles r WHERE r.role_code = 'super_admin'), v_me),
                          false)) THEN
    RAISE EXCEPTION 'Not allowed to reset the password of this user'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  UPDATE hr.app_users u
     SET password_hash        = p_temp_hash,
         password_changed_at  = now(),
         must_change_password = true,
         failed_login_count   = 0,
         status               = 'active',
         locked_until         = NULL
   WHERE u.id = p_user_id;

  PERFORM hr.end_user_sessions(p_user_id, 'forced');
END
$$;

-- An administrator clears a lock. A disabled user stays disabled: unlocking never
-- re-enables an account.
CREATE FUNCTION hr.admin_unlock_user(p_user_id uuid) RETURNS void
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_me     uuid := hr.current_user_id();
  v_target hr.app_users%ROWTYPE;
BEGIN
  SELECT * INTO v_target FROM hr.app_users u WHERE u.id = p_user_id;
  IF v_me IS NULL OR NOT FOUND
     OR NOT COALESCE(hr.has_permission('users_roles', 'edit', v_me), false)
     OR NOT COALESCE(hr.can_see_office(v_target.home_office_id), false)
     OR (v_target.is_system
         AND NOT COALESCE(hr.holds_role((SELECT r.id FROM hr.roles r WHERE r.role_code = 'super_admin'), v_me),
                          false)) THEN
    RAISE EXCEPTION 'Not allowed to unlock this user'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  UPDATE hr.app_users u
     SET status             = CASE WHEN u.status = 'locked' THEN 'active' ELSE u.status END,
         failed_login_count = 0,
         locked_until       = NULL
   WHERE u.id = p_user_id;
END
$$;

-- First-time setup (app.cli set-superadmin-password): sets the seeded superadmin's first
-- password. Works only while that user has no password; afterwards it always raises.
CREATE FUNCTION hr.bootstrap_superadmin(p_new_hash text) RETURNS void
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM hr.app_users u WHERE u.username = 'superadmin' AND u.is_system) THEN
    RAISE EXCEPTION 'The superadmin user does not exist (run db/tools/migrate.ps1 -Seed)'
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;

  UPDATE hr.app_users u
     SET password_hash        = p_new_hash,
         password_changed_at  = now(),
         must_change_password = true,
         failed_login_count   = 0,
         locked_until         = NULL,
         status               = 'active'
   WHERE u.username = 'superadmin' AND u.is_system AND u.password_hash IS NULL;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'superadmin is already initialised'
      USING ERRCODE = 'object_not_in_prerequisite_state';
  END IF;
END
$$;

-- Grants ------------------------------------------------------------------------------
-- rakub_app only: these change sessions and passwords (rakub_report gets none).

GRANT EXECUTE ON FUNCTION hr.start_session(uuid, text, text, text)      TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.resolve_session(text)                      TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.end_session(text, text)                    TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.end_user_sessions(uuid, text)              TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.change_own_password(text)                  TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.admin_reset_password(uuid, text)           TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.admin_unlock_user(uuid)                    TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.bootstrap_superadmin(text)                 TO rakub_app;

SELECT hr.assert_rls_conventions();

COMMIT;
