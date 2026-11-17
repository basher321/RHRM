-- 025_admin_support.sql
-- specs/32 Contract B-DB: personal menu shortcuts, field help, required-field flag on
-- field rules, office-level system parameters, a guarded thana insert for the thana
-- import, and three read views for the administration screens.
-- Run as rakub_owner by db/tools/migrate.ps1.

BEGIN;

-- Personal shortcuts ------------------------------------------------------------------
-- A user's own quick links. Allowed only for menu items the user can see today
-- (hr.user_menu). rakub_app has no DELETE here, as everywhere (see CLAUDE.md).

CREATE TABLE hr.user_shortcuts (
  id             uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id        uuid        NOT NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  menu_item_id   uuid        NOT NULL REFERENCES hr.menu_items (id) ON DELETE RESTRICT,
  label_override TEXT        NULL,
  sort_order     SMALLINT    NOT NULL DEFAULT 100,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  -- Also serves as the index for the user_id foreign key.
  CONSTRAINT user_shortcuts_user_menu_uq UNIQUE (user_id, menu_item_id)
);
CREATE INDEX user_shortcuts_menu_item_id_idx ON hr.user_shortcuts (menu_item_id);
SELECT hr.attach_standard_triggers('hr.user_shortcuts');

ALTER TABLE hr.user_shortcuts ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.user_shortcuts FORCE ROW LEVEL SECURITY;

CREATE POLICY owner_all ON hr.user_shortcuts TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY user_shortcuts_select ON hr.user_shortcuts FOR SELECT TO rakub_app, rakub_report
  USING (user_id = hr.current_user_id());
CREATE POLICY user_shortcuts_insert ON hr.user_shortcuts FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (user_id = hr.current_user_id()
              AND EXISTS (SELECT 1
                            FROM hr.user_menu() AS um
                            JOIN hr.menu_items m ON m.menu_code = um.menu_code
                           WHERE m.id = user_shortcuts.menu_item_id));
CREATE POLICY user_shortcuts_update ON hr.user_shortcuts FOR UPDATE TO rakub_app, rakub_report
  USING (user_id = hr.current_user_id())
  WITH CHECK (user_id = hr.current_user_id()
              AND EXISTS (SELECT 1
                            FROM hr.user_menu() AS um
                            JOIN hr.menu_items m ON m.menu_code = um.menu_code
                           WHERE m.id = user_shortcuts.menu_item_id));

-- Field help --------------------------------------------------------------------------
-- Help text per screen field. Every signed-in user may read it; writing needs masters 'edit'.

CREATE TABLE hr.field_help (
  id          uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  screen_code TEXT        NOT NULL,
  field_name  TEXT        NOT NULL,
  help_en     TEXT        NOT NULL,
  help_bn     TEXT        NULL,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT field_help_screen_field_uq UNIQUE (screen_code, field_name)
);
SELECT hr.attach_standard_triggers('hr.field_help');

ALTER TABLE hr.field_help ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.field_help FORCE ROW LEVEL SECURITY;

CREATE POLICY owner_all ON hr.field_help TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY field_help_select ON hr.field_help FOR SELECT TO rakub_app, rakub_report
  USING (hr.current_user_id() IS NOT NULL);
CREATE POLICY field_help_insert ON hr.field_help FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (hr.has_permission('masters', 'edit'));
CREATE POLICY field_help_update ON hr.field_help FOR UPDATE TO rakub_app, rakub_report
  USING (hr.has_permission('masters', 'edit'))
  WITH CHECK (hr.has_permission('masters', 'edit'));

-- Required fields ---------------------------------------------------------------------

ALTER TABLE hr.field_rules
  ADD COLUMN is_required BOOLEAN NOT NULL DEFAULT false,
  ADD CONSTRAINT field_rules_required_edit_ck CHECK (NOT is_required OR access = 'edit');

-- Office-level parameters -------------------------------------------------------------
-- office_id NULL = the global value. The unique key now includes the office; NULLS NOT
-- DISTINCT keeps one global row per (key, effective_from).

ALTER TABLE hr.system_parameters
  ADD COLUMN office_id uuid NULL REFERENCES hr.offices (id) ON DELETE RESTRICT;
CREATE INDEX system_parameters_office_id_idx ON hr.system_parameters (office_id);

ALTER TABLE hr.system_parameters DROP CONSTRAINT system_parameters_key_from_uq;
ALTER TABLE hr.system_parameters
  ADD CONSTRAINT system_parameters_key_office_from_uq
  UNIQUE NULLS NOT DISTINCT (param_key, office_id, effective_from);

-- hr.param keeps its signature and meaning: the global value only. Without the
-- office_id IS NULL condition it would start returning office overrides.
CREATE OR REPLACE FUNCTION hr.param(p_key text, p_as_of date DEFAULT current_date) RETURNS text
LANGUAGE plpgsql STABLE
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_value text;
BEGIN
  SELECT sp.param_value
    INTO v_value
    FROM hr.system_parameters sp
   WHERE sp.param_key = p_key
     AND sp.office_id IS NULL
     AND sp.effective_from <= p_as_of
   ORDER BY sp.effective_from DESC
   LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'System parameter "%" has no value effective on %', p_key, p_as_of
      USING ERRCODE = 'no_data_found';
  END IF;
  RETURN v_value;
END
$$;

-- The value for the nearest office at or above p_office_id (the same upward walk as
-- hr.office_ancestors) that has a row valid on p_as_of; else the global value.
CREATE FUNCTION hr.param_for_office(p_key text, p_office_id uuid, p_as_of date DEFAULT current_date)
RETURNS text
LANGUAGE plpgsql STABLE
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_value text;
BEGIN
  WITH RECURSIVE up (id, parent_id, depth) AS (
    SELECT o.id, o.parent_id, 0 FROM hr.offices o WHERE o.id = p_office_id
    UNION ALL
    SELECT p.id, p.parent_id, u.depth + 1
      FROM hr.offices p JOIN up u ON p.id = u.parent_id
     WHERE u.depth < 50
  )
  SELECT sp.param_value
    INTO v_value
    FROM hr.system_parameters sp
    LEFT JOIN up ON up.id = sp.office_id
   WHERE sp.param_key = p_key
     AND sp.effective_from <= p_as_of
     AND (sp.office_id IS NULL OR up.id IS NOT NULL)
   ORDER BY (sp.office_id IS NULL), up.depth, sp.effective_from DESC
   LIMIT 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'System parameter "%" has no value effective on % for office %', p_key, p_as_of, p_office_id
      USING ERRCODE = 'no_data_found';
  END IF;
  RETURN v_value;
END
$$;

-- Thana import ------------------------------------------------------------------------
-- Geography stays read-only for rakub_app (specs/02). This trusted function is the one
-- way in; it checks the caller's permission itself.

CREATE FUNCTION hr.add_thana(p_district_code text, p_name_en text, p_name_bn text, p_code text)
RETURNS uuid
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_district uuid;
  v_id       uuid;
BEGIN
  IF NOT hr.has_permission('masters', 'edit') THEN
    RAISE EXCEPTION 'Adding a thana needs edit permission on masters'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  SELECT d.id INTO v_district FROM hr.geo_districts d WHERE d.code = p_district_code;
  IF v_district IS NULL THEN
    RAISE EXCEPTION 'Unknown district code "%"', p_district_code
      USING ERRCODE = 'invalid_parameter_value';
  END IF;

  INSERT INTO hr.geo_thanas (geo_district_id, code, name_en, name_bn)
  VALUES (v_district, nullif(btrim(p_code), ''), p_name_en, p_name_bn)
  RETURNING id INTO v_id;
  RETURN v_id;
END
$$;

-- Views -------------------------------------------------------------------------------

-- Audit rows with the acting user's name. security_invoker: the reader's own RLS on
-- hr.app_users decides whether the username is shown.
CREATE VIEW hr.v_audit_log WITH (security_invoker = true) AS
SELECT l.id,
       l.occurred_at,
       (l.occurred_at AT TIME ZONE 'Asia/Dhaka') AS occurred_at_dhaka,
       l.user_id,
       u.username,
       u.display_name,
       l.table_name,
       l.row_id,
       l.action,
       l.changed_columns,
       l.client_ip,
       l.request_id
  FROM audit.log l
  LEFT JOIN hr.app_users u ON u.id = l.user_id;

-- Users with their current roles. No password columns.
CREATE VIEW hr.v_users_with_roles WITH (security_invoker = true) AS
SELECT u.id,
       u.username,
       u.display_name,
       u.email,
       u.employee_id,
       u.home_office_id,
       o.office_code AS home_office_code,
       o.name_en     AS home_office_name_en,
       u.status,
       u.is_system,
       u.must_change_password,
       u.locked_until,
       u.last_login_at,
       u.password_changed_at,
       coalesce(cr.role_codes, '{}'::text[]) AS role_codes,
       coalesce(cr.roles_text, '')           AS roles_text,
       u.created_at,
       u.updated_at
  FROM hr.app_users u
  LEFT JOIN hr.offices o ON o.id = u.home_office_id
  LEFT JOIN LATERAL (
    SELECT array_agg(DISTINCT r.role_code ORDER BY r.role_code) AS role_codes,
           string_agg(r.role_code || '@' || ur.scope_kind || coalesce(':' || so.name_en, ''),
                      ', ' ORDER BY r.role_code, ur.scope_kind) AS roles_text
      FROM hr.user_roles ur
      JOIN hr.roles r ON r.id = ur.role_id AND r.is_active
      LEFT JOIN hr.offices so ON so.id = ur.scope_office_id
     WHERE ur.user_id = u.id
       AND ur.valid_from <= current_date
       AND (ur.valid_to IS NULL OR ur.valid_to >= current_date)
  ) cr ON true;

-- Every role x resource with the five flags; false where no row exists.
CREATE VIEW hr.v_role_permission_grid WITH (security_invoker = true) AS
SELECT r.id                          AS role_id,
       r.role_code,
       res.id                        AS resource_id,
       res.resource_code,
       res.name_en                   AS resource_name_en,
       res.module_code,
       coalesce(rp.can_view, false)    AS can_view,
       coalesce(rp.can_create, false)  AS can_create,
       coalesce(rp.can_edit, false)    AS can_edit,
       coalesce(rp.can_approve, false) AS can_approve,
       coalesce(rp.can_export, false)  AS can_export,
       rp.id                         AS permission_id
  FROM hr.roles r
 CROSS JOIN hr.resources res
  LEFT JOIN hr.role_permissions rp ON rp.role_id = r.id AND rp.resource_id = res.id;

-- Grants ------------------------------------------------------------------------------

-- Default privileges gave rakub_app INSERT and UPDATE on the views too; they are read-only.
REVOKE INSERT, UPDATE ON hr.v_audit_log, hr.v_users_with_roles, hr.v_role_permission_grid FROM rakub_app;
GRANT SELECT ON hr.v_audit_log, hr.v_users_with_roles, hr.v_role_permission_grid TO rakub_app, rakub_report;

GRANT EXECUTE ON FUNCTION hr.param_for_office(text, uuid, date)   TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.add_thana(text, text, text, text)     TO rakub_app;

SELECT hr.assert_rls_conventions();

COMMIT;
