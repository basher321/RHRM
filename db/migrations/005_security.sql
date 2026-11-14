-- 005_security.sql  (specs/04 Security; numbered 005 because 004 is 004_masters_trim)
-- Run as rakub_owner (via db/tools/migrate.ps1).
-- Users, roles, permissions, field rules, data scope, menus, sessions, login lockout,
-- password history and maker-checker approval. Starter rows: db/seed/004_security.sql.
--
-- Row-level security and recursion
--   RLS is ENABLED and FORCED on app_users, user_roles, approval_requests and
--   user_sessions. rakub_owner is NOBYPASSRLS, so each of these tables has an
--   owner_all policy for rakub_owner (migrations, seeds and SECURITY DEFINER functions
--   run as rakub_owner). Every other policy is for rakub_app only.
--   The permission and scope helpers read user_roles and app_users. They are SECURITY
--   DEFINER, so inside them only owner_all applies and the rakub_app policies (which
--   call these helpers) are never evaluated again: no policy recursion. No policy reads
--   its own table directly.

BEGIN;

-- Audit masking -----------------------------------------------------------------------
-- Same as 001_foundation, plus: in old_data and new_data the value of every key ending
-- in _hash or _enc is replaced by '***'. changed_columns is computed before masking.

CREATE OR REPLACE FUNCTION audit.log_change() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_old     jsonb;
  v_new     jsonb;
  v_row_id  uuid;
  v_changed text[];
BEGIN
  IF TG_OP IN ('UPDATE', 'DELETE') THEN
    v_old := to_jsonb(OLD);
  END IF;
  IF TG_OP IN ('INSERT', 'UPDATE') THEN
    v_new := to_jsonb(NEW);
  END IF;

  IF EXISTS (SELECT 1
               FROM pg_catalog.pg_attribute a
              WHERE a.attrelid = TG_RELID
                AND a.attname = 'id'
                AND a.atttypid = 'uuid'::regtype
                AND NOT a.attisdropped) THEN
    v_row_id := (coalesce(v_new, v_old) ->> 'id')::uuid;
  END IF;

  IF TG_OP = 'UPDATE' THEN
    SELECT array_agg(n.key ORDER BY n.key)
      INTO v_changed
      FROM jsonb_each(v_new) AS n
     WHERE (v_old -> n.key) IS DISTINCT FROM n.value;
  END IF;

  IF v_old IS NOT NULL THEN
    SELECT jsonb_object_agg(e.key,
             CASE WHEN e.key LIKE '%\_hash' OR e.key LIKE '%\_enc'
                  THEN to_jsonb('***'::text) ELSE e.value END)
      INTO v_old
      FROM jsonb_each(v_old) AS e;
  END IF;
  IF v_new IS NOT NULL THEN
    SELECT jsonb_object_agg(e.key,
             CASE WHEN e.key LIKE '%\_hash' OR e.key LIKE '%\_enc'
                  THEN to_jsonb('***'::text) ELSE e.value END)
      INTO v_new
      FROM jsonb_each(v_new) AS e;
  END IF;

  INSERT INTO audit.log (user_id, client_ip, request_id, db_role, table_name, row_id,
                         action, old_data, new_data, changed_columns)
  VALUES (hr.current_user_id(),
          nullif(current_setting('app.client_ip', true), ''),
          nullif(current_setting('app.request_id', true), ''),
          session_user,
          TG_TABLE_SCHEMA || '.' || TG_TABLE_NAME,
          v_row_id,
          lower(TG_OP),
          v_old,
          v_new,
          v_changed);

  RETURN NULL;
END
$$;

-- Users -------------------------------------------------------------------------------

CREATE TABLE hr.app_users (
  id                   uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  username             TEXT        NOT NULL UNIQUE
                         CHECK (username = lower(username) AND username ~ '^[a-z0-9._-]{3,40}$'),
  display_name         TEXT        NOT NULL,
  email                TEXT        NULL,
  employee_id          uuid        NULL,          -- foreign key added in step 05
  home_office_id       uuid        NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  password_hash        TEXT        NULL
                         CHECK (password_hash IS NULL OR password_hash LIKE '$argon2id$%'),
  password_changed_at  timestamptz NULL,
  must_change_password BOOLEAN     NOT NULL DEFAULT true,
  failed_login_count   SMALLINT    NOT NULL DEFAULT 0,
  locked_until         timestamptz NULL,
  last_login_at        timestamptz NULL,
  status               TEXT        NOT NULL DEFAULT 'active'
                         CHECK (status IN ('active', 'locked', 'disabled')),
  is_system            BOOLEAN     NOT NULL DEFAULT false,
  created_at          timestamptz NOT NULL DEFAULT now(),
  updated_at           timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT app_users_password_required_ck CHECK (status = 'disabled' OR password_hash IS NOT NULL)
);
CREATE INDEX app_users_home_office_id_idx ON hr.app_users (home_office_id);
SELECT hr.attach_standard_triggers('hr.app_users');

CREATE TABLE hr.user_password_history (
  id            uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id       uuid        NOT NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  password_hash TEXT        NOT NULL,
  created_at    timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX user_password_history_user_id_idx ON hr.user_password_history (user_id);
SELECT hr.attach_standard_triggers('hr.user_password_history');

-- Roles, resources, permissions -------------------------------------------------------

CREATE TABLE hr.roles (
  id          uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  role_code   TEXT        NOT NULL UNIQUE,
  name_en     TEXT        NOT NULL,
  name_bn     TEXT        NULL,
  description TEXT        NULL,
  is_system   BOOLEAN     NOT NULL DEFAULT false,
  is_active   BOOLEAN     NOT NULL DEFAULT true,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now()
);
SELECT hr.attach_standard_triggers('hr.roles');

CREATE TABLE hr.resources (
  id            uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  resource_code TEXT        NOT NULL UNIQUE,
  name_en       TEXT        NOT NULL,
  module_code   TEXT        NULL,
  is_active     BOOLEAN     NOT NULL DEFAULT true,
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now()
);
SELECT hr.attach_standard_triggers('hr.resources');

CREATE TABLE hr.role_permissions (
  id          uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  role_id     uuid        NOT NULL REFERENCES hr.roles (id) ON DELETE RESTRICT,
  resource_id uuid        NOT NULL REFERENCES hr.resources (id) ON DELETE RESTRICT,
  can_view    BOOLEAN     NOT NULL DEFAULT false,
  can_create  BOOLEAN     NOT NULL DEFAULT false,
  can_edit    BOOLEAN     NOT NULL DEFAULT false,
  can_approve BOOLEAN     NOT NULL DEFAULT false,
  can_export  BOOLEAN     NOT NULL DEFAULT false,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now(),
  -- Also serves as the index for the role_id foreign key.
  CONSTRAINT role_permissions_role_resource_uq UNIQUE (role_id, resource_id),
  CONSTRAINT role_permissions_view_required_ck
    CHECK (can_view OR NOT (can_create OR can_edit OR can_approve OR can_export))
);
CREATE INDEX role_permissions_resource_id_idx ON hr.role_permissions (resource_id);
SELECT hr.attach_standard_triggers('hr.role_permissions');

CREATE TABLE hr.field_rules (
  id          uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  role_id     uuid        NOT NULL REFERENCES hr.roles (id) ON DELETE RESTRICT,
  resource_id uuid        NOT NULL REFERENCES hr.resources (id) ON DELETE RESTRICT,
  field_name  TEXT        NOT NULL,
  access      TEXT        NOT NULL CHECK (access IN ('hidden', 'read', 'edit')),
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now(),
  -- Also serves as the index for the role_id foreign key.
  CONSTRAINT field_rules_role_resource_field_uq UNIQUE (role_id, resource_id, field_name)
);
CREATE INDEX field_rules_resource_id_idx ON hr.field_rules (resource_id);
SELECT hr.attach_standard_triggers('hr.field_rules');

-- Role assignments --------------------------------------------------------------------

CREATE TABLE hr.user_roles (
  id              uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id         uuid        NOT NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  role_id         uuid        NOT NULL REFERENCES hr.roles (id) ON DELETE RESTRICT,
  scope_kind      TEXT        NOT NULL
                    CHECK (scope_kind IN ('all_offices', 'office_tree', 'own_office', 'own_record')),
  scope_office_id uuid        NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  valid_from      DATE        NOT NULL DEFAULT current_date,
  valid_to        DATE        NULL,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT user_roles_scope_office_ck
    CHECK ((scope_kind = 'all_offices') = (scope_office_id IS NULL) OR scope_kind = 'own_record'),
  CONSTRAINT user_roles_valid_range_ck CHECK (valid_to IS NULL OR valid_to >= valid_from),
  -- Also serves as the index for the user_id foreign key.
  CONSTRAINT user_roles_assignment_uq UNIQUE (user_id, role_id, scope_kind, scope_office_id)
);
CREATE INDEX user_roles_role_id_idx         ON hr.user_roles (role_id);
CREATE INDEX user_roles_scope_office_id_idx ON hr.user_roles (scope_office_id);
SELECT hr.attach_standard_triggers('hr.user_roles');

-- Menus -------------------------------------------------------------------------------

CREATE TABLE hr.menu_items (
  id          uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  menu_code   TEXT        NOT NULL UNIQUE,
  parent_id   uuid        NULL REFERENCES hr.menu_items (id) ON DELETE RESTRICT,
  label_en    TEXT        NOT NULL,
  label_bn    TEXT        NULL,
  route       TEXT        NULL,
  resource_id uuid        NULL REFERENCES hr.resources (id) ON DELETE RESTRICT,
  sort_order  SMALLINT    NOT NULL DEFAULT 100,
  is_active   BOOLEAN     NOT NULL DEFAULT true,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX menu_items_parent_id_idx   ON hr.menu_items (parent_id);
CREATE INDEX menu_items_resource_id_idx ON hr.menu_items (resource_id);
SELECT hr.attach_standard_triggers('hr.menu_items');

-- Sessions and login attempts ---------------------------------------------------------

CREATE TABLE hr.user_sessions (
  id           uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id      uuid        NOT NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  token_hash   TEXT        NOT NULL UNIQUE,
  started_at   timestamptz NOT NULL DEFAULT now(),
  last_seen_at timestamptz NOT NULL DEFAULT now(),
  ended_at     timestamptz NULL,
  end_reason   TEXT        NULL CHECK (end_reason IN ('logout', 'timeout', 'forced', 'expired')),
  client_ip    TEXT        NULL,
  user_agent   TEXT        NULL,
  created_at   timestamptz NOT NULL DEFAULT now(),
  updated_at   timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT user_sessions_end_pair_ck CHECK ((ended_at IS NULL) = (end_reason IS NULL))
);
CREATE INDEX user_sessions_user_id_idx ON hr.user_sessions (user_id);
SELECT hr.attach_standard_triggers('hr.user_sessions');

-- High-volume log: no audit trigger (specs/04). Written only by hr.record_login.
CREATE TABLE hr.login_attempts (
  id             BIGINT      GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  username_tried TEXT        NOT NULL,
  user_id        uuid        NULL,
  attempted_at   timestamptz NOT NULL DEFAULT now(),
  success        BOOLEAN     NOT NULL,
  reason         TEXT        NULL,
  client_ip      TEXT        NULL,
  created_at     timestamptz NOT NULL DEFAULT now()
);

-- Approvals (maker-checker) -----------------------------------------------------------

CREATE TABLE hr.approval_rules (
  id                uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  resource_id       uuid        NOT NULL REFERENCES hr.resources (id) ON DELETE RESTRICT,
  action            TEXT        NOT NULL CHECK (action IN ('create', 'edit', 'deactivate')),
  requires_approval BOOLEAN     NOT NULL DEFAULT true,
  max_amount_poisha BIGINT      NULL CHECK (max_amount_poisha >= 0),   -- NULL = no limit
  currency_code     CHAR(3)     NOT NULL DEFAULT 'BDT',
  approver_role_id  uuid        NOT NULL REFERENCES hr.roles (id) ON DELETE RESTRICT,
  created_at        timestamptz NOT NULL DEFAULT now(),
  updated_at        timestamptz NOT NULL DEFAULT now(),
  -- Also serves as the index for the resource_id foreign key.
  CONSTRAINT approval_rules_resource_action_role_uq UNIQUE (resource_id, action, approver_role_id)
);
CREATE INDEX approval_rules_approver_role_id_idx ON hr.approval_rules (approver_role_id);
SELECT hr.attach_standard_triggers('hr.approval_rules');

CREATE TABLE hr.approval_requests (
  id              uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  resource_id     uuid        NOT NULL REFERENCES hr.resources (id) ON DELETE RESTRICT,
  action          TEXT        NOT NULL CHECK (action IN ('create', 'edit', 'deactivate')),
  record_id       uuid        NULL,
  payload         jsonb       NOT NULL,
  amount_poisha   BIGINT      NULL CHECK (amount_poisha >= 0),
  currency_code   CHAR(3)     NOT NULL DEFAULT 'BDT',
  office_id       uuid        NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  maker_user_id   uuid        NOT NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  status          TEXT        NOT NULL DEFAULT 'pending'
                    CHECK (status IN ('pending', 'approved', 'rejected', 'cancelled')),
  checker_user_id uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  decided_at      timestamptz NULL,
  decision_note   TEXT        NULL,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT approval_requests_maker_checker_ck
    CHECK (checker_user_id IS NULL OR checker_user_id <> maker_user_id),
  CONSTRAINT approval_requests_decided_ck CHECK ((status = 'pending') = (decided_at IS NULL))
);
CREATE INDEX approval_requests_resource_id_idx     ON hr.approval_requests (resource_id);
CREATE INDEX approval_requests_office_id_idx       ON hr.approval_requests (office_id);
CREATE INDEX approval_requests_maker_user_id_idx   ON hr.approval_requests (maker_user_id);
CREATE INDEX approval_requests_checker_user_id_idx ON hr.approval_requests (checker_user_id);
SELECT hr.attach_standard_triggers('hr.approval_requests');

-- Permission and scope helpers --------------------------------------------------------
-- All SECURITY DEFINER (see header). A "current" assignment: the role is active and
-- valid_from <= current_date and (valid_to IS NULL or valid_to >= current_date).

CREATE FUNCTION hr.has_all_offices(p_user_id uuid DEFAULT hr.current_user_id()) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  SELECT EXISTS (
    SELECT 1
      FROM hr.user_roles ur
      JOIN hr.roles r ON r.id = ur.role_id AND r.is_active
     WHERE ur.user_id = p_user_id
       AND ur.scope_kind = 'all_offices'
       AND ur.valid_from <= current_date
       AND (ur.valid_to IS NULL OR ur.valid_to >= current_date))
$$;

CREATE FUNCTION hr.user_scope_offices(p_user_id uuid DEFAULT hr.current_user_id()) RETURNS SETOF uuid
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  WITH cur AS (
    SELECT ur.scope_kind, ur.scope_office_id
      FROM hr.user_roles ur
      JOIN hr.roles r ON r.id = ur.role_id AND r.is_active
     WHERE ur.user_id = p_user_id
       AND ur.valid_from <= current_date
       AND (ur.valid_to IS NULL OR ur.valid_to >= current_date)
  )
  SELECT o.id FROM hr.offices o
   WHERE EXISTS (SELECT 1 FROM cur WHERE cur.scope_kind = 'all_offices')
  UNION
  SELECT d.id
    FROM cur CROSS JOIN LATERAL hr.office_descendants(cur.scope_office_id) AS d (id)
   WHERE cur.scope_kind = 'office_tree'
  UNION
  SELECT cur.scope_office_id FROM cur WHERE cur.scope_kind = 'own_office'
$$;

CREATE FUNCTION hr.can_see_office(p_office_id uuid) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  SELECT CASE
           WHEN p_office_id IS NULL THEN hr.has_all_offices()
           WHEN hr.has_all_offices() THEN true
           ELSE EXISTS (SELECT 1 FROM hr.user_scope_offices() AS s (id) WHERE s.id = p_office_id)
         END
$$;

CREATE FUNCTION hr.has_permission(p_resource_code text, p_action text,
                                  p_user_id uuid DEFAULT hr.current_user_id()) RETURNS boolean
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_result boolean;
BEGIN
  IF p_action IS NULL OR p_action NOT IN ('view', 'create', 'edit', 'approve', 'export') THEN
    RAISE EXCEPTION 'has_permission: unknown action "%" (allowed: view, create, edit, approve, export)', p_action
      USING ERRCODE = 'invalid_parameter_value';
  END IF;

  SELECT bool_or(CASE p_action
                   WHEN 'view'    THEN rp.can_view
                   WHEN 'create'  THEN rp.can_create
                   WHEN 'edit'    THEN rp.can_edit
                   WHEN 'approve' THEN rp.can_approve
                   WHEN 'export'  THEN rp.can_export
                 END)
    INTO v_result
    FROM hr.user_roles ur
    JOIN hr.roles r             ON r.id = ur.role_id AND r.is_active
    JOIN hr.role_permissions rp ON rp.role_id = ur.role_id
    JOIN hr.resources res       ON res.id = rp.resource_id
   WHERE ur.user_id = p_user_id
     AND res.resource_code = p_resource_code
     AND ur.valid_from <= current_date
     AND (ur.valid_to IS NULL OR ur.valid_to >= current_date);

  RETURN coalesce(v_result, false);
END
$$;

-- Used by the user_roles policies so that no policy reads user_roles or app_users itself.
CREATE FUNCTION hr.holds_role(p_role_id uuid, p_user_id uuid DEFAULT hr.current_user_id()) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  SELECT EXISTS (
    SELECT 1
      FROM hr.user_roles ur
      JOIN hr.roles r ON r.id = ur.role_id AND r.is_active
     WHERE ur.user_id = p_user_id
       AND ur.role_id = p_role_id
       AND ur.valid_from <= current_date
       AND (ur.valid_to IS NULL OR ur.valid_to >= current_date))
$$;

CREATE FUNCTION hr.user_home_office(p_user_id uuid) RETURNS uuid
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  SELECT u.home_office_id FROM hr.app_users u WHERE u.id = p_user_id
$$;

-- Most open access over the user's current roles. Per role: its field rule if one
-- exists, else 'edit' if the role can edit, 'read' if it can view, else 'hidden'.
-- A user who cannot view the resource at all gets 'hidden'.
CREATE FUNCTION hr.field_access(p_resource_code text, p_field text,
                                p_user_id uuid DEFAULT hr.current_user_id()) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_resource_id uuid;
  v_level       int;
BEGIN
  IF NOT hr.has_permission(p_resource_code, 'view', p_user_id) THEN
    RETURN 'hidden';
  END IF;

  SELECT id INTO v_resource_id FROM hr.resources WHERE resource_code = p_resource_code;

  SELECT max(CASE
               WHEN fr.access = 'edit'   THEN 3
               WHEN fr.access = 'read'   THEN 2
               WHEN fr.access = 'hidden' THEN 1
               WHEN rp.can_edit          THEN 3
               WHEN rp.can_view          THEN 2
               ELSE 1
             END)
    INTO v_level
    FROM hr.user_roles ur
    JOIN hr.roles r ON r.id = ur.role_id AND r.is_active
    LEFT JOIN hr.role_permissions rp
           ON rp.role_id = ur.role_id AND rp.resource_id = v_resource_id
    LEFT JOIN hr.field_rules fr
           ON fr.role_id = ur.role_id AND fr.resource_id = v_resource_id AND fr.field_name = p_field
   WHERE ur.user_id = p_user_id
     AND ur.valid_from <= current_date
     AND (ur.valid_to IS NULL OR ur.valid_to >= current_date);

  RETURN CASE v_level WHEN 3 THEN 'edit' WHEN 2 THEN 'read' ELSE 'hidden' END;
END
$$;

CREATE FUNCTION hr.user_menu(p_user_id uuid DEFAULT hr.current_user_id())
RETURNS TABLE (menu_code text, parent_code text, label_en text, label_bn text,
               route text, sort_order smallint)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  WITH RECURSIVE shown (id, parent_id) AS (
    SELECT m.id, m.parent_id
      FROM hr.menu_items m
      LEFT JOIN hr.resources res ON res.id = m.resource_id
     WHERE m.is_active
       AND (m.resource_id IS NULL OR hr.has_permission(res.resource_code, 'view', p_user_id))
    UNION
    SELECT p.id, p.parent_id
      FROM hr.menu_items p
      JOIN shown s ON p.id = s.parent_id
  )
  SELECT m.menu_code, pm.menu_code, m.label_en, m.label_bn, m.route, m.sort_order
    FROM hr.menu_items m
    JOIN (SELECT DISTINCT shown.id FROM shown) s ON s.id = m.id
    LEFT JOIN hr.menu_items pm ON pm.id = m.parent_id
   ORDER BY m.sort_order, m.menu_code
$$;

-- Sign-in support ---------------------------------------------------------------------

CREATE FUNCTION hr.get_login_user(p_username text)
RETURNS TABLE (user_id uuid, password_hash text, status text, locked_until timestamptz,
               must_change_password boolean, password_expired boolean)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  SELECT u.id, u.password_hash, u.status, u.locked_until, u.must_change_password,
         (u.password_changed_at IS NULL
          OR u.password_changed_at
             + make_interval(days => hr.param('password_expiry_days')::int) < now())
    FROM hr.app_users u
   WHERE u.username = lower(p_username)
$$;

-- Failure: count + 1; when the count reaches max_failed_logins and the user is not
-- already under an unexpired lock, status 'locked' and locked_until = now() +
-- lockout_minutes (an unexpired lock is not extended). Success: count reset, an expired
-- lock cleared (status 'active'), last_login_at set. A disabled user: attempt recorded,
-- nothing else changes. Unknown username: recorded with user_id NULL, returns 'unknown'.
CREATE FUNCTION hr.record_login(p_username text, p_success boolean, p_client_ip text, p_reason text)
RETURNS text
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_user    hr.app_users%ROWTYPE;
  v_max     int;
  v_minutes int;
  v_status  text;
BEGIN
  SELECT * INTO v_user FROM hr.app_users WHERE username = lower(p_username) FOR UPDATE;

  INSERT INTO hr.login_attempts (username_tried, user_id, success, reason, client_ip)
  VALUES (p_username, v_user.id, p_success, p_reason, p_client_ip);

  IF v_user.id IS NULL THEN
    RETURN 'unknown';
  END IF;
  IF v_user.status = 'disabled' THEN
    RETURN 'disabled';
  END IF;

  IF p_success THEN
    UPDATE hr.app_users u
       SET failed_login_count = 0,
           status       = CASE WHEN u.status = 'locked' AND u.locked_until <= now()
                               THEN 'active' ELSE u.status END,
           locked_until = CASE WHEN u.status = 'locked' AND u.locked_until <= now()
                               THEN NULL ELSE u.locked_until END,
           last_login_at = now()
     WHERE u.id = v_user.id
    RETURNING u.status INTO v_status;
  ELSE
    v_max     := hr.param('max_failed_logins')::int;
    v_minutes := hr.param('lockout_minutes')::int;
    UPDATE hr.app_users u
       SET failed_login_count = u.failed_login_count + 1,
           status       = CASE WHEN u.failed_login_count + 1 >= v_max
                                AND NOT (u.status = 'locked' AND u.locked_until > now())
                               THEN 'locked' ELSE u.status END,
           locked_until = CASE WHEN u.failed_login_count + 1 >= v_max
                                AND NOT (u.status = 'locked' AND u.locked_until > now())
                               THEN now() + make_interval(mins => v_minutes)
                               ELSE u.locked_until END
     WHERE u.id = v_user.id
    RETURNING u.status INTO v_status;
  END IF;

  RETURN v_status;
END
$$;

-- argon2 hashes are salted, so reuse is checked by the backend against these hashes.
CREATE FUNCTION hr.recent_password_hashes(p_user_id uuid) RETURNS SETOF text
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  SELECT h.password_hash
    FROM hr.user_password_history h
   WHERE h.user_id = p_user_id
   ORDER BY h.created_at DESC
   LIMIT hr.param('password_history_count')::int
$$;

-- Triggers ----------------------------------------------------------------------------

-- Copies the old hash to hr.user_password_history whenever password_hash changes.
CREATE FUNCTION hr.keep_password_history() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
BEGIN
  INSERT INTO hr.user_password_history (user_id, password_hash)
  VALUES (OLD.id, OLD.password_hash);
  RETURN NULL;
END
$$;

CREATE TRIGGER trg_password_history
  AFTER UPDATE OF password_hash ON hr.app_users
  FOR EACH ROW
  WHEN (OLD.password_hash IS NOT NULL AND OLD.password_hash IS DISTINCT FROM NEW.password_hash)
  EXECUTE FUNCTION hr.keep_password_history();

-- A system role can never be deactivated or have its role_code changed.
CREATE FUNCTION hr.guard_system_role() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
BEGIN
  IF OLD.is_system AND (NOT NEW.is_active OR NEW.role_code IS DISTINCT FROM OLD.role_code) THEN
    RAISE EXCEPTION 'Role % is a system role: it cannot be deactivated or have its role_code changed',
      OLD.role_code
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_guard_system_role
  BEFORE UPDATE ON hr.roles
  FOR EACH ROW EXECUTE FUNCTION hr.guard_system_role();

-- The last current super_admin assignment of an active or system user can never be
-- ended (valid_to set or moved earlier). SECURITY DEFINER so the count sees every row.
CREATE FUNCTION hr.guard_last_super_admin() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_super_id uuid;
BEGIN
  SELECT id INTO v_super_id FROM hr.roles WHERE role_code = 'super_admin';

  IF OLD.role_id = v_super_id
     AND OLD.valid_from <= current_date
     AND (OLD.valid_to IS NULL OR OLD.valid_to >= current_date)
     AND NEW.valid_to IS NOT NULL
     AND (OLD.valid_to IS NULL OR NEW.valid_to < OLD.valid_to)
     AND EXISTS (SELECT 1 FROM hr.app_users u
                  WHERE u.id = OLD.user_id AND (u.status = 'active' OR u.is_system))
     AND NOT EXISTS (
       SELECT 1
         FROM hr.user_roles ur
         JOIN hr.app_users u ON u.id = ur.user_id AND (u.status = 'active' OR u.is_system)
        WHERE ur.role_id = v_super_id
          AND ur.id <> OLD.id
          AND ur.valid_from <= current_date
          AND (ur.valid_to IS NULL OR ur.valid_to >= current_date)) THEN
    RAISE EXCEPTION 'Cannot end the last current super_admin assignment'
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_guard_last_super_admin
  BEFORE UPDATE ON hr.user_roles
  FOR EACH ROW EXECUTE FUNCTION hr.guard_last_super_admin();

-- Approval decisions. A decided request never changes. Cancel: maker only. Approve or
-- reject: checker = current user, with approve permission on the resource, the office in
-- the checker's scope and, when amount_poisha is set, an approval rule for one of the
-- checker's current roles allowing the amount. decided_at is set here. When the checker
-- is the maker, the row is passed on so approval_requests_maker_checker_ck rejects it.
CREATE FUNCTION hr.guard_approval_decision() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_me   uuid := hr.current_user_id();
  v_code text;
BEGIN
  IF TG_OP = 'UPDATE' AND OLD.status <> 'pending' THEN
    RAISE EXCEPTION 'Approval request % is already %; a decided request cannot change', OLD.id, OLD.status
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.status = 'pending' THEN
    RETURN NEW;
  END IF;

  NEW.decided_at := now();

  IF NEW.status = 'cancelled' THEN
    IF v_me IS DISTINCT FROM NEW.maker_user_id THEN
      RAISE EXCEPTION 'Only the maker may cancel approval request %', NEW.id
        USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
  END IF;

  -- approved or rejected
  IF NEW.checker_user_id = NEW.maker_user_id THEN
    RETURN NEW;   -- rejected by approval_requests_maker_checker_ck
  END IF;
  IF NEW.checker_user_id IS NULL OR NEW.checker_user_id IS DISTINCT FROM v_me THEN
    RAISE EXCEPTION 'A decision needs checker_user_id = the current user'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT resource_code INTO v_code FROM hr.resources WHERE id = NEW.resource_id;
  IF NOT hr.has_permission(v_code, 'approve', v_me) THEN
    RAISE EXCEPTION 'The checker has no approve permission on %', v_code
      USING ERRCODE = 'check_violation';
  END IF;
  IF NOT hr.can_see_office(NEW.office_id) THEN
    RAISE EXCEPTION 'The request''s office is outside the checker''s scope'
      USING ERRCODE = 'check_violation';
  END IF;
  IF NEW.amount_poisha IS NOT NULL AND NOT EXISTS (
       SELECT 1
         FROM hr.approval_rules ar
         JOIN hr.user_roles ur ON ur.role_id = ar.approver_role_id
         JOIN hr.roles r       ON r.id = ur.role_id AND r.is_active
        WHERE ar.resource_id = NEW.resource_id
          AND ar.action = NEW.action
          AND ur.user_id = v_me
          AND ur.valid_from <= current_date
          AND (ur.valid_to IS NULL OR ur.valid_to >= current_date)
          AND (ar.max_amount_poisha IS NULL OR ar.max_amount_poisha >= NEW.amount_poisha)) THEN
    RAISE EXCEPTION 'No approval rule for the checker''s roles allows amount % poisha', NEW.amount_poisha
      USING ERRCODE = 'check_violation';
  END IF;

  RETURN NEW;
END
$$;

CREATE TRIGGER trg_guard_approval_decision
  BEFORE INSERT OR UPDATE ON hr.approval_requests
  FOR EACH ROW EXECUTE FUNCTION hr.guard_approval_decision();

-- Row-level security ------------------------------------------------------------------

ALTER TABLE hr.app_users         ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.app_users         FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.user_roles        ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.user_roles        FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.approval_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.approval_requests FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.user_sessions     ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.user_sessions     FORCE ROW LEVEL SECURITY;

CREATE POLICY owner_all ON hr.app_users         TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.user_roles        TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.approval_requests TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.user_sessions     TO rakub_owner USING (true) WITH CHECK (true);

-- app_users
CREATE POLICY app_users_select ON hr.app_users FOR SELECT TO rakub_app
  USING (id = hr.current_user_id()
         OR (hr.has_permission('users_roles', 'view') AND hr.can_see_office(home_office_id)));
CREATE POLICY app_users_insert ON hr.app_users FOR INSERT TO rakub_app
  WITH CHECK (hr.has_permission('users_roles', 'create') AND hr.can_see_office(home_office_id));
CREATE POLICY app_users_update ON hr.app_users FOR UPDATE TO rakub_app
  USING      (hr.has_permission('users_roles', 'edit') AND hr.can_see_office(home_office_id))
  WITH CHECK (hr.has_permission('users_roles', 'edit') AND hr.can_see_office(home_office_id));

-- user_roles. Granting needs users_roles edit and, unless the granter holds super_admin,
-- the granted role held by the granter and a scope no wider than the granter's own.
CREATE POLICY user_roles_select ON hr.user_roles FOR SELECT TO rakub_app
  USING (user_id = hr.current_user_id()
         OR (hr.has_permission('users_roles', 'view')
             AND hr.can_see_office(hr.user_home_office(user_id))));
CREATE POLICY user_roles_insert ON hr.user_roles FOR INSERT TO rakub_app
  WITH CHECK (
    hr.has_permission('users_roles', 'edit')
    AND (hr.holds_role((SELECT r.id FROM hr.roles r WHERE r.role_code = 'super_admin'))
         OR (hr.holds_role(user_roles.role_id)
             AND CASE user_roles.scope_kind
                   WHEN 'all_offices' THEN hr.has_all_offices()
                   WHEN 'office_tree' THEN hr.has_all_offices()
                     OR NOT EXISTS (SELECT 1
                                      FROM hr.office_descendants(user_roles.scope_office_id) AS d (id)
                                     WHERE NOT EXISTS (SELECT 1 FROM hr.user_scope_offices() AS s (id)
                                                        WHERE s.id = d.id))
                   ELSE user_roles.scope_office_id IS NULL
                     OR hr.can_see_office(user_roles.scope_office_id)
                 END)));
CREATE POLICY user_roles_update ON hr.user_roles FOR UPDATE TO rakub_app
  USING (
    hr.has_permission('users_roles', 'edit')
    AND (hr.holds_role((SELECT r.id FROM hr.roles r WHERE r.role_code = 'super_admin'))
         OR (hr.holds_role(user_roles.role_id)
             AND CASE user_roles.scope_kind
                   WHEN 'all_offices' THEN hr.has_all_offices()
                   WHEN 'office_tree' THEN hr.has_all_offices()
                     OR NOT EXISTS (SELECT 1
                                      FROM hr.office_descendants(user_roles.scope_office_id) AS d (id)
                                     WHERE NOT EXISTS (SELECT 1 FROM hr.user_scope_offices() AS s (id)
                                                        WHERE s.id = d.id))
                   ELSE user_roles.scope_office_id IS NULL
                     OR hr.can_see_office(user_roles.scope_office_id)
                 END)))
  WITH CHECK (
    hr.has_permission('users_roles', 'edit')
    AND (hr.holds_role((SELECT r.id FROM hr.roles r WHERE r.role_code = 'super_admin'))
         OR (hr.holds_role(user_roles.role_id)
             AND CASE user_roles.scope_kind
                   WHEN 'all_offices' THEN hr.has_all_offices()
                   WHEN 'office_tree' THEN hr.has_all_offices()
                     OR NOT EXISTS (SELECT 1
                                      FROM hr.office_descendants(user_roles.scope_office_id) AS d (id)
                                     WHERE NOT EXISTS (SELECT 1 FROM hr.user_scope_offices() AS s (id)
                                                        WHERE s.id = d.id))
                   ELSE user_roles.scope_office_id IS NULL
                     OR hr.can_see_office(user_roles.scope_office_id)
                 END)));

-- approval_requests
CREATE POLICY approval_requests_select ON hr.approval_requests FOR SELECT TO rakub_app
  USING (maker_user_id = hr.current_user_id()
         OR (hr.has_permission((SELECT res.resource_code FROM hr.resources res
                                 WHERE res.id = approval_requests.resource_id), 'approve')
             AND hr.can_see_office(office_id)));
CREATE POLICY approval_requests_insert ON hr.approval_requests FOR INSERT TO rakub_app
  WITH CHECK (maker_user_id = hr.current_user_id());
CREATE POLICY approval_requests_update ON hr.approval_requests FOR UPDATE TO rakub_app
  USING (maker_user_id = hr.current_user_id()
         OR (hr.has_permission((SELECT res.resource_code FROM hr.resources res
                                 WHERE res.id = approval_requests.resource_id), 'approve')
             AND hr.can_see_office(office_id)))
  WITH CHECK (maker_user_id = hr.current_user_id()
         OR (hr.has_permission((SELECT res.resource_code FROM hr.resources res
                                 WHERE res.id = approval_requests.resource_id), 'approve')
             AND hr.can_see_office(office_id)));

-- user_sessions
CREATE POLICY user_sessions_select ON hr.user_sessions FOR SELECT TO rakub_app
  USING (user_id = hr.current_user_id());
CREATE POLICY user_sessions_insert ON hr.user_sessions FOR INSERT TO rakub_app
  WITH CHECK (user_id = hr.current_user_id());
CREATE POLICY user_sessions_update ON hr.user_sessions FOR UPDATE TO rakub_app
  USING (user_id = hr.current_user_id())
  WITH CHECK (user_id = hr.current_user_id());

-- Grants ------------------------------------------------------------------------------

REVOKE INSERT, UPDATE ON hr.login_attempts FROM rakub_app;
REVOKE UPDATE ON hr.user_password_history FROM rakub_app;

GRANT EXECUTE ON FUNCTION hr.user_scope_offices(uuid)            TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.has_all_offices(uuid)               TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.can_see_office(uuid)                TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.has_permission(text, text, uuid)    TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.field_access(text, text, uuid)      TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.user_menu(uuid)                     TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.holds_role(uuid, uuid)              TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.user_home_office(uuid)              TO rakub_app;
-- These two return password hashes: rakub_app only (not rakub_report).
GRANT EXECUTE ON FUNCTION hr.get_login_user(text)                TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.recent_password_hashes(uuid)        TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.record_login(text, boolean, text, text) TO rakub_app;

COMMIT;
