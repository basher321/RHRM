-- 001_foundation.sql
-- Run as rakub_owner (via db/tools/migrate.ps1).
-- Schemas, extensions, privileges, migration log, audit trail, system parameters,
-- document number sequences and shared helper functions. No HR business tables.

BEGIN;

DO $$
BEGIN
  IF current_setting('server_version_num')::int < 160000 THEN
    RAISE EXCEPTION 'PostgreSQL 16 or newer is required (found %)', current_setting('server_version');
  END IF;
  IF current_user <> 'rakub_owner' THEN
    RAISE EXCEPTION '001_foundation must be run as rakub_owner (current user: %)', current_user;
  END IF;
END
$$;

-- Schemas -----------------------------------------------------------------------------

REVOKE CREATE ON SCHEMA public FROM PUBLIC;

CREATE SCHEMA hr AUTHORIZATION rakub_owner;
CREATE SCHEMA audit AUTHORIZATION rakub_owner;

GRANT USAGE ON SCHEMA hr, audit TO rakub_app, rakub_report;

-- Extensions --------------------------------------------------------------------------
-- Installed into hr so that nothing is created in the public schema.

CREATE EXTENSION pgcrypto WITH SCHEMA hr;
CREATE EXTENSION pg_trgm WITH SCHEMA hr;
CREATE EXTENSION btree_gist WITH SCHEMA hr;

-- Default privileges (apply to objects rakub_owner creates from here on) ---------------

ALTER DEFAULT PRIVILEGES FOR ROLE rakub_owner IN SCHEMA hr
  GRANT SELECT, INSERT, UPDATE ON TABLES TO rakub_app;
ALTER DEFAULT PRIVILEGES FOR ROLE rakub_owner IN SCHEMA hr
  GRANT SELECT ON TABLES TO rakub_report;
ALTER DEFAULT PRIVILEGES FOR ROLE rakub_owner IN SCHEMA hr
  GRANT USAGE, SELECT ON SEQUENCES TO rakub_app;
-- A schema-level default cannot remove the global PUBLIC grant, so this one is global.
ALTER DEFAULT PRIVILEGES FOR ROLE rakub_owner
  REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;

-- Migration log -----------------------------------------------------------------------

CREATE TABLE hr.schema_migrations (
  filename        TEXT        PRIMARY KEY,
  checksum_sha256 TEXT        NOT NULL,
  applied_at      timestamptz NOT NULL DEFAULT now(),
  applied_by      TEXT        NOT NULL DEFAULT current_user
);
REVOKE INSERT, UPDATE ON hr.schema_migrations FROM rakub_app;

-- Audit trail -------------------------------------------------------------------------

CREATE TABLE audit.log (
  id              BIGINT      GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  occurred_at     timestamptz NOT NULL DEFAULT now(),
  user_id         uuid        NULL,
  client_ip       TEXT        NULL,
  request_id      TEXT        NULL,
  db_role         TEXT        NOT NULL DEFAULT current_user,
  table_name      TEXT        NOT NULL,
  row_id          uuid        NULL,
  action          TEXT        NOT NULL CHECK (action IN ('insert', 'update', 'delete')),
  old_data        jsonb       NULL,
  new_data        jsonb       NULL,
  changed_columns TEXT[]      NULL
);

CREATE INDEX log_occurred_at_brin ON audit.log USING brin (occurred_at);
CREATE INDEX log_table_row_idx    ON audit.log (table_name, row_id);
CREATE INDEX log_user_id_idx      ON audit.log (user_id);

REVOKE ALL ON audit.log FROM PUBLIC;
GRANT SELECT ON audit.log TO rakub_app, rakub_report;

-- Helper functions --------------------------------------------------------------------

CREATE FUNCTION hr.current_user_id() RETURNS uuid
LANGUAGE plpgsql STABLE
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_raw text := current_setting('app.user_id', true);
BEGIN
  IF v_raw IS NULL OR btrim(v_raw) = '' THEN
    RETURN NULL;
  END IF;
  BEGIN
    RETURN v_raw::uuid;
  EXCEPTION WHEN invalid_text_representation THEN
    RAISE EXCEPTION 'Session setting app.user_id is "%", which is not a valid uuid', v_raw
      USING ERRCODE = 'invalid_parameter_value';
  END;
END
$$;

CREATE FUNCTION hr.set_updated_at() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
BEGIN
  NEW.updated_at := now();
  RETURN NEW;
END
$$;

-- SECURITY DEFINER: runs as rakub_owner so it can write audit.log, which no other role
-- may change. db_role records session_user (the login role, e.g. rakub_app), because
-- current_user inside this function is always rakub_owner.
CREATE FUNCTION audit.log_change() RETURNS trigger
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

CREATE FUNCTION hr.attach_standard_triggers(p_table regclass) RETURNS void
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_name text;
BEGIN
  SELECT format('%I.%I', n.nspname, c.relname)
    INTO v_name
    FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
   WHERE c.oid = p_table;

  IF EXISTS (SELECT 1 FROM pg_catalog.pg_attribute
              WHERE attrelid = p_table AND attname = 'updated_at'
                AND attnum > 0 AND NOT attisdropped)
     AND NOT EXISTS (SELECT 1 FROM pg_catalog.pg_trigger
                      WHERE tgrelid = p_table AND tgname = 'trg_set_updated_at') THEN
    EXECUTE format('CREATE TRIGGER trg_set_updated_at BEFORE UPDATE ON %s '
                   'FOR EACH ROW EXECUTE FUNCTION hr.set_updated_at()', v_name);
  END IF;

  IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_trigger
                  WHERE tgrelid = p_table AND tgname = 'trg_audit') THEN
    EXECUTE format('CREATE TRIGGER trg_audit AFTER INSERT OR UPDATE OR DELETE ON %s '
                   'FOR EACH ROW EXECUTE FUNCTION audit.log_change()', v_name);
  END IF;
END
$$;

-- System parameters -------------------------------------------------------------------

CREATE TABLE hr.system_parameters (
  id             uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  param_key      TEXT        NOT NULL,
  category       TEXT        NOT NULL
                   CHECK (category IN ('functional', 'financial', 'security', 'system')),
  value_type     TEXT        NOT NULL
                   CHECK (value_type IN ('text', 'integer', 'boolean', 'date', 'bps', 'poisha')),
  param_value    TEXT        NOT NULL,
  effective_from DATE        NOT NULL DEFAULT current_date,
  description_en TEXT        NOT NULL,
  description_bn TEXT        NULL,
  is_editable    BOOLEAN     NOT NULL DEFAULT true,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT system_parameters_key_from_uq UNIQUE (param_key, effective_from)
);
SELECT hr.attach_standard_triggers('hr.system_parameters');

CREATE FUNCTION hr.param(p_key text, p_as_of date DEFAULT current_date) RETURNS text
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

-- Document number sequences -----------------------------------------------------------

CREATE TABLE hr.number_sequences (
  id             uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  seq_key        TEXT        NOT NULL UNIQUE,
  prefix         TEXT        NOT NULL DEFAULT '',
  next_value     BIGINT      NOT NULL DEFAULT 1 CHECK (next_value >= 1),
  pad_width      SMALLINT    NOT NULL DEFAULT 6 CHECK (pad_width BETWEEN 1 AND 12),
  description_en TEXT        NOT NULL,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now()
);
SELECT hr.attach_standard_triggers('hr.number_sequences');
REVOKE INSERT, UPDATE ON hr.number_sequences FROM rakub_app;

-- The UPDATE takes a row lock, so concurrent callers queue and each gets its own value.
-- A value wider than pad_width is returned in full, never truncated.
CREATE FUNCTION hr.next_number(p_seq_key text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_result text;
BEGIN
  UPDATE hr.number_sequences ns
     SET next_value = ns.next_value + 1
   WHERE ns.seq_key = p_seq_key
  RETURNING ns.prefix
            || lpad((ns.next_value - 1)::text,
                    greatest(ns.pad_width::int, length((ns.next_value - 1)::text)),
                    '0')
    INTO v_result;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Number sequence "%" does not exist', p_seq_key
      USING ERRCODE = 'no_data_found';
  END IF;
  RETURN v_result;
END
$$;

-- Fiscal-year helpers (fiscal year = 1 July to 30 June, named by its start year) --------

CREATE FUNCTION hr.fiscal_year_of(p_date date) RETURNS smallint
LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE
SET search_path = hr, pg_temp
AS $$
  SELECT (extract(year FROM p_date)::int
          - CASE WHEN extract(month FROM p_date) < 7 THEN 1 ELSE 0 END)::smallint
$$;

CREATE FUNCTION hr.fiscal_year_label(p_fy smallint) RETURNS text
LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE
SET search_path = hr, pg_temp
AS $$
  SELECT p_fy::text || '-' || lpad(((p_fy::int + 1) % 100)::text, 2, '0')
$$;

CREATE FUNCTION hr.pf_half_of(p_date date) RETURNS text
LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE
SET search_path = hr, pg_temp
AS $$
  SELECT CASE WHEN extract(month FROM p_date) >= 7 THEN 'jul_dec' ELSE 'jan_jun' END
$$;

-- Function privileges -----------------------------------------------------------------
-- Default privileges already removed PUBLIC EXECUTE; repeated here for the functions
-- where it matters most.

REVOKE EXECUTE ON FUNCTION hr.attach_standard_triggers(regclass) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION hr.next_number(text) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION audit.log_change() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION hr.set_updated_at() FROM PUBLIC;

GRANT EXECUTE ON FUNCTION hr.next_number(text) TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.param(text, date) TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.current_user_id() TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.fiscal_year_of(date) TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.fiscal_year_label(smallint) TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.pf_half_of(date) TO rakub_app, rakub_report;

COMMIT;
