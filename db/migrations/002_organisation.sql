-- 002_organisation.sql
-- Run as rakub_owner (via db/tools/migrate.ps1).
-- Bangladesh geography, the RAKUB office hierarchy and departments.

BEGIN;

-- Geography (reference data: read-only for rakub_app) --------------------------------

CREATE TABLE hr.geo_divisions (
  id         uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  code       TEXT        NOT NULL UNIQUE,
  name_en    TEXT        NOT NULL UNIQUE,
  name_bn    TEXT        NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
SELECT hr.attach_standard_triggers('hr.geo_divisions');

CREATE TABLE hr.geo_districts (
  id              uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  geo_division_id uuid        NOT NULL REFERENCES hr.geo_divisions (id) ON DELETE RESTRICT,
  code            TEXT        NOT NULL UNIQUE,
  name_en         TEXT        NOT NULL,
  name_bn         TEXT        NOT NULL,
  created_at      timestamptz NOT NULL DEFAULT now(),
  -- Also serves as the index for the geo_division_id foreign key.
  CONSTRAINT geo_districts_division_name_uq UNIQUE (geo_division_id, name_en)
);
SELECT hr.attach_standard_triggers('hr.geo_districts');

CREATE TABLE hr.geo_thanas (
  id              uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  geo_district_id uuid        NOT NULL REFERENCES hr.geo_districts (id) ON DELETE RESTRICT,
  code            TEXT        NULL UNIQUE,
  name_en         TEXT        NOT NULL,
  name_bn         TEXT        NULL,
  created_at      timestamptz NOT NULL DEFAULT now(),
  -- Also serves as the index for the geo_district_id foreign key.
  CONSTRAINT geo_thanas_district_name_uq UNIQUE (geo_district_id, name_en)
);
SELECT hr.attach_standard_triggers('hr.geo_thanas');

REVOKE INSERT, UPDATE ON hr.geo_divisions, hr.geo_districts, hr.geo_thanas FROM rakub_app;

-- Offices -----------------------------------------------------------------------------

CREATE TABLE hr.offices (
  id              uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  office_code     TEXT        NOT NULL UNIQUE,
  name_en         TEXT        NOT NULL,
  name_bn         TEXT        NULL,
  office_level    TEXT        NOT NULL
                    CHECK (office_level IN ('head_office', 'division', 'zone', 'branch',
                                            'div_audit', 'zone_audit',
                                            'training_institute', 'other')),
  parent_id       uuid        NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  geo_district_id uuid        NULL REFERENCES hr.geo_districts (id) ON DELETE RESTRICT,
  address_line    TEXT        NULL,
  phone           TEXT        NULL,
  email           TEXT        NULL,
  opened_on       DATE        NULL,
  closed_on       DATE        NULL,
  is_active       BOOLEAN     NOT NULL DEFAULT true,
  is_sample       BOOLEAN     NOT NULL DEFAULT false,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT offices_closed_after_opened_ck
    CHECK (closed_on IS NULL OR opened_on IS NULL OR closed_on >= opened_on),
  CONSTRAINT offices_inactive_has_closed_on_ck
    CHECK (is_active OR closed_on IS NOT NULL)
);

CREATE INDEX offices_parent_id_idx       ON hr.offices (parent_id);
CREATE INDEX offices_geo_district_id_idx ON hr.offices (geo_district_id);
CREATE INDEX offices_office_level_idx    ON hr.offices (office_level);
CREATE INDEX offices_name_en_trgm_idx    ON hr.offices USING gin (name_en hr.gin_trgm_ops);

SELECT hr.attach_standard_triggers('hr.offices');

-- Tree functions ----------------------------------------------------------------------
-- UNION (not UNION ALL) in the recursive queries stops them looping if bad data ever
-- contained a cycle.

CREATE FUNCTION hr.office_descendants(p_office_id uuid) RETURNS SETOF uuid
LANGUAGE sql STABLE
SET search_path = hr, pg_temp
AS $$
  WITH RECURSIVE tree (id) AS (
    SELECT o.id FROM hr.offices o WHERE o.id = p_office_id
    UNION
    SELECT c.id FROM hr.offices c JOIN tree t ON c.parent_id = t.id
  )
  SELECT id FROM tree
$$;

CREATE FUNCTION hr.office_ancestors(p_office_id uuid) RETURNS SETOF uuid
LANGUAGE sql STABLE
SET search_path = hr, pg_temp
AS $$
  WITH RECURSIVE up (id, parent_id) AS (
    SELECT o.id, o.parent_id FROM hr.offices o WHERE o.id = p_office_id
    UNION
    SELECT p.id, p.parent_id FROM hr.offices p JOIN up u ON p.id = u.parent_id
  )
  SELECT id FROM up
$$;

CREATE FUNCTION hr.office_path(p_office_id uuid) RETURNS text
LANGUAGE sql STABLE
SET search_path = hr, pg_temp
AS $$
  WITH RECURSIVE up (id, parent_id, name_en, depth) AS (
    SELECT o.id, o.parent_id, o.name_en, 0 FROM hr.offices o WHERE o.id = p_office_id
    UNION ALL
    SELECT p.id, p.parent_id, p.name_en, u.depth + 1
      FROM hr.offices p JOIN up u ON p.id = u.parent_id
     WHERE u.depth < 50
  )
  SELECT string_agg(name_en, ' > ' ORDER BY depth DESC) FROM up
$$;

CREATE FUNCTION hr.office_of_level(p_office_id uuid, p_level text) RETURNS uuid
LANGUAGE sql STABLE
SET search_path = hr, pg_temp
AS $$
  WITH RECURSIVE up (id, parent_id, office_level, depth) AS (
    SELECT o.id, o.parent_id, o.office_level, 0 FROM hr.offices o WHERE o.id = p_office_id
    UNION ALL
    SELECT p.id, p.parent_id, p.office_level, u.depth + 1
      FROM hr.offices p JOIN up u ON p.id = u.parent_id
     WHERE u.depth < 50
  )
  SELECT id FROM up WHERE office_level = p_level ORDER BY depth LIMIT 1
$$;

-- Hierarchy rules ---------------------------------------------------------------------

CREATE FUNCTION hr.check_office_parent() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_parent_level  text;
  v_parent_active boolean;
  v_allowed       text[];
  v_count         int;
BEGIN
  IF TG_OP = 'UPDATE'
     AND NEW.parent_id IS NOT DISTINCT FROM OLD.parent_id
     AND NEW.office_level = OLD.office_level
     AND NEW.is_active = OLD.is_active
     AND NEW.geo_district_id IS NOT DISTINCT FROM OLD.geo_district_id THEN
    RETURN NEW;   -- nothing that affects the hierarchy changed
  END IF;

  -- Cycles are checked first, so moving an office under its own descendant always
  -- reports 'cycle' rather than a level mismatch.
  IF NEW.parent_id IS NOT NULL THEN
    IF NEW.parent_id = NEW.id THEN
      RAISE EXCEPTION 'Office % cannot be its own parent (cycle)', NEW.office_code
        USING ERRCODE = 'check_violation';
    END IF;
    IF TG_OP = 'UPDATE' AND NEW.parent_id IS DISTINCT FROM OLD.parent_id
       AND EXISTS (SELECT 1 FROM hr.office_descendants(NEW.id) AS d (id)
                    WHERE d.id = NEW.parent_id) THEN
      RAISE EXCEPTION 'Office % cannot be moved under one of its own descendants (cycle)', NEW.office_code
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  IF NEW.office_level = 'head_office' THEN
    IF NEW.parent_id IS NOT NULL THEN
      RAISE EXCEPTION 'An office at level head_office cannot have a parent office'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.is_active AND EXISTS (SELECT 1 FROM hr.offices o
                                  WHERE o.office_level = 'head_office' AND o.is_active
                                    AND o.id <> NEW.id) THEN
      RAISE EXCEPTION 'There is already an active head_office; only one is allowed'
        USING ERRCODE = 'check_violation';
    END IF;
  ELSE
    IF NEW.parent_id IS NULL THEN
      RAISE EXCEPTION 'An office at level % must have a parent office', NEW.office_level
        USING ERRCODE = 'check_violation';
    END IF;

    SELECT o.office_level, o.is_active
      INTO v_parent_level, v_parent_active
      FROM hr.offices o
     WHERE o.id = NEW.parent_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Parent office % does not exist', NEW.parent_id
        USING ERRCODE = 'foreign_key_violation';
    END IF;

    v_allowed := CASE NEW.office_level
                   WHEN 'division'           THEN ARRAY['head_office']
                   WHEN 'zone'               THEN ARRAY['division']
                   WHEN 'branch'             THEN ARRAY['zone', 'division']
                   WHEN 'div_audit'          THEN ARRAY['head_office']
                   WHEN 'zone_audit'         THEN ARRAY['div_audit']
                   WHEN 'training_institute' THEN ARRAY['head_office']
                   ELSE NULL      -- 'other': any level
                 END;
    IF v_allowed IS NOT NULL AND NOT (v_parent_level = ANY (v_allowed)) THEN
      RAISE EXCEPTION 'An office at level % cannot be placed under an office at level % (allowed parent level: %)',
        NEW.office_level, v_parent_level, array_to_string(v_allowed, ' or ')
        USING ERRCODE = 'check_violation';
    END IF;

    IF NEW.is_active AND NOT v_parent_active THEN
      RAISE EXCEPTION 'An active office cannot be placed under closed office (parent level %)', v_parent_level
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  IF NEW.office_level IN ('division', 'zone', 'branch') AND NEW.geo_district_id IS NULL THEN
    RAISE EXCEPTION 'An office at level % must have geo_district_id', NEW.office_level
      USING ERRCODE = 'check_violation';
  END IF;

  IF TG_OP = 'UPDATE' AND OLD.is_active AND NOT NEW.is_active THEN
    SELECT count(*) INTO v_count
      FROM hr.offices c
     WHERE c.parent_id = NEW.id AND c.is_active;
    IF v_count > 0 THEN
      RAISE EXCEPTION 'Office % cannot be closed: it still has % active child office(s)',
        NEW.office_code, v_count
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  RETURN NEW;
END
$$;

CREATE TRIGGER trg_check_office_parent
  BEFORE INSERT OR UPDATE ON hr.offices
  FOR EACH ROW EXECUTE FUNCTION hr.check_office_parent();

-- Departments -------------------------------------------------------------------------

CREATE TABLE hr.departments (
  id                   uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  dept_code            TEXT        NOT NULL UNIQUE,
  name_en              TEXT        NOT NULL,
  name_bn              TEXT        NULL,
  office_id            uuid        NOT NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  parent_department_id uuid        NULL REFERENCES hr.departments (id) ON DELETE RESTRICT,
  is_active            BOOLEAN     NOT NULL DEFAULT true,
  is_sample            BOOLEAN     NOT NULL DEFAULT false,
  created_at           timestamptz NOT NULL DEFAULT now(),
  updated_at           timestamptz NOT NULL DEFAULT now(),
  -- Also serves as the index for the office_id foreign key.
  CONSTRAINT departments_office_name_uq UNIQUE (office_id, name_en)
);
CREATE INDEX departments_parent_department_id_idx ON hr.departments (parent_department_id);

SELECT hr.attach_standard_triggers('hr.departments');

CREATE FUNCTION hr.check_department_parent() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
BEGIN
  IF NEW.parent_department_id IS NULL
     OR (TG_OP = 'UPDATE'
         AND NEW.parent_department_id IS NOT DISTINCT FROM OLD.parent_department_id) THEN
    RETURN NEW;
  END IF;

  IF NEW.parent_department_id = NEW.id THEN
    RAISE EXCEPTION 'Department % cannot be its own parent (cycle)', NEW.dept_code
      USING ERRCODE = 'check_violation';
  END IF;

  IF EXISTS (
    WITH RECURSIVE up (id, parent_id) AS (
      SELECT d.id, d.parent_department_id FROM hr.departments d
       WHERE d.id = NEW.parent_department_id
      UNION
      SELECT d.id, d.parent_department_id FROM hr.departments d JOIN up u ON d.id = u.parent_id
    )
    SELECT 1 FROM up WHERE up.id = NEW.id
  ) THEN
    RAISE EXCEPTION 'Department % cannot be placed under one of its own sub-departments (cycle)', NEW.dept_code
      USING ERRCODE = 'check_violation';
  END IF;

  RETURN NEW;
END
$$;

CREATE TRIGGER trg_check_department_parent
  BEFORE INSERT OR UPDATE ON hr.departments
  FOR EACH ROW EXECUTE FUNCTION hr.check_department_parent();

-- Office view -------------------------------------------------------------------------
-- division_name_en is the geographic (administrative) division of the office's district.

CREATE VIEW hr.v_offices AS
SELECT o.id,
       o.office_code,
       o.name_en,
       o.name_bn,
       o.office_level,
       o.parent_id,
       p.name_en  AS parent_name_en,
       o.geo_district_id,
       gd.name_en AS district_name_en,
       gv.name_en AS division_name_en,
       hr.office_path(o.id) AS path,
       (SELECT count(*) FROM hr.offices c
         WHERE c.parent_id = o.id AND c.is_active) AS active_child_count,
       o.address_line,
       o.phone,
       o.email,
       o.opened_on,
       o.closed_on,
       o.is_active,
       o.is_sample,
       o.created_at,
       o.updated_at
  FROM hr.offices o
  LEFT JOIN hr.offices       p  ON p.id  = o.parent_id
  LEFT JOIN hr.geo_districts gd ON gd.id = o.geo_district_id
  LEFT JOIN hr.geo_divisions gv ON gv.id = gd.geo_division_id;

-- Default privileges gave rakub_app INSERT and UPDATE on the view too; it is read-only.
REVOKE INSERT, UPDATE ON hr.v_offices FROM rakub_app;

-- Function privileges -----------------------------------------------------------------

GRANT EXECUTE ON FUNCTION hr.office_descendants(uuid)    TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.office_ancestors(uuid)      TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.office_path(uuid)           TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.office_of_level(uuid, text) TO rakub_app, rakub_report;

COMMIT;
