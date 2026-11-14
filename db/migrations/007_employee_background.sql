-- 007_employee_background.sql  (specs/06_db_employee_background.md; numbered 007
-- because 006 is 006_employee_core)
-- Run as rakub_owner (via db/tools/migrate.ps1).
-- Employee background (M01): education, banking diplomas, professional degrees,
-- computer courses, prior experience and siblings, with two masters (exam levels and
-- education boards). Starter rows: db/seed/006_education_masters.sql.
--
-- Row-level security: the six child tables use the step-05 child pattern (read when
-- hr.can_see_employee; insert/update also need employee_records create/edit), ENABLED
-- and FORCED, plus an owner_all policy for rakub_owner (NOBYPASSRLS; the sample seed
-- runs as owner). hr.can_see_employee reads hr.employees, whose policy never reads a
-- background table, so there is no policy recursion.

BEGIN;

-- Masters -----------------------------------------------------------------------------

CREATE TABLE hr.exam_levels (
  id          uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  level_code  TEXT        NOT NULL UNIQUE,
  name_en     TEXT        NOT NULL,
  name_bn     TEXT        NULL,
  level_rank  SMALLINT    NOT NULL UNIQUE,     -- higher = higher qualification
  needs_board BOOLEAN     NOT NULL DEFAULT false,
  is_active   BOOLEAN     NOT NULL DEFAULT true,
  sort_order  SMALLINT    NOT NULL DEFAULT 100,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now()
);
SELECT hr.attach_standard_triggers('hr.exam_levels');

CREATE TABLE hr.education_boards (
  id         uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  board_code TEXT        NOT NULL UNIQUE,
  name_en    TEXT        NOT NULL,
  name_bn    TEXT        NULL,
  is_active  BOOLEAN     NOT NULL DEFAULT true,
  sort_order SMALLINT    NOT NULL DEFAULT 100,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
SELECT hr.attach_standard_triggers('hr.education_boards');

-- Education ---------------------------------------------------------------------------

CREATE TABLE hr.employee_education (
  id                      uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id             uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  exam_level_id           uuid        NOT NULL REFERENCES hr.exam_levels (id) ON DELETE RESTRICT,
  exam_name               TEXT        NOT NULL,            -- e.g. 'B.Sc. (Hons)'
  group_subject           TEXT        NULL,
  institution             TEXT        NOT NULL,
  board_id                uuid        NULL REFERENCES hr.education_boards (id) ON DELETE RESTRICT,
  university_name         TEXT        NULL,
  passing_year            SMALLINT    NOT NULL,
  result_type             TEXT        NOT NULL
                            CHECK (result_type IN ('division', 'class', 'gpa', 'cgpa', 'grade', 'pass')),
  result_text             TEXT        NULL,                -- e.g. '1st Division'
  gpa_x100                INTEGER     NULL,
  gpa_scale_x100          INTEGER     NULL CHECK (gpa_scale_x100 IN (400, 500)),
  certificate_document_id uuid        NULL REFERENCES hr.documents (id) ON DELETE RESTRICT,
  created_at              timestamptz NOT NULL DEFAULT now(),
  updated_at              timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT employee_education_result_ck CHECK (
    CASE WHEN result_type IN ('gpa', 'cgpa')
         THEN gpa_x100 IS NOT NULL AND gpa_scale_x100 IS NOT NULL
              AND gpa_x100 > 0 AND gpa_x100 <= gpa_scale_x100
         ELSE result_text IS NOT NULL
    END),
  -- Also serves as the index for the employee_id foreign key.
  CONSTRAINT employee_education_level_exam_uq UNIQUE (employee_id, exam_level_id, exam_name)
);
CREATE INDEX employee_education_exam_level_id_idx           ON hr.employee_education (exam_level_id);
CREATE INDEX employee_education_board_id_idx                ON hr.employee_education (board_id);
CREATE INDEX employee_education_certificate_document_id_idx ON hr.employee_education (certificate_document_id);
SELECT hr.attach_standard_triggers('hr.employee_education');

-- Banking diplomas --------------------------------------------------------------------

CREATE TABLE hr.employee_banking_diplomas (
  id              uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id     uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  exam            TEXT        NOT NULL CHECK (exam IN ('jaibb', 'daibb', 'other')),
  exam_other_name TEXT        NULL,
  part            TEXT        NOT NULL CHECK (part IN ('part_1', 'part_2', 'full')),
  passed_month    DATE        NOT NULL CHECK (extract(day FROM passed_month) = 1),
  remarks         TEXT        NULL,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT employee_banking_diplomas_other_name_ck
    CHECK ((exam = 'other') = (exam_other_name IS NOT NULL)),
  -- NULLS NOT DISTINCT: exam_other_name is NULL for JAIBB/DAIBB, and a duplicate
  -- JAIBB part_1 must still clash. Also serves as the index for employee_id.
  CONSTRAINT employee_banking_diplomas_uq
    UNIQUE NULLS NOT DISTINCT (employee_id, exam, exam_other_name, part)
);
SELECT hr.attach_standard_triggers('hr.employee_banking_diplomas');

-- Professional degrees and computer courses -------------------------------------------

CREATE TABLE hr.employee_professional_degrees (
  id             uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id    uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  degree         TEXT        NOT NULL,
  institution    TEXT        NOT NULL,
  duration_value SMALLINT    NULL CHECK (duration_value > 0),
  duration_unit  TEXT        NULL CHECK (duration_unit IN ('days', 'weeks', 'months', 'years')),
  passing_year   SMALLINT    NOT NULL,
  remarks        TEXT        NULL,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT employee_professional_degrees_duration_ck
    CHECK ((duration_value IS NULL) = (duration_unit IS NULL))
);
CREATE INDEX employee_professional_degrees_employee_id_idx ON hr.employee_professional_degrees (employee_id);
SELECT hr.attach_standard_triggers('hr.employee_professional_degrees');

CREATE TABLE hr.employee_computer_courses (
  id             uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id    uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  course_title   TEXT        NOT NULL,
  institution    TEXT        NOT NULL,
  duration_value SMALLINT    NULL CHECK (duration_value > 0),
  duration_unit  TEXT        NULL CHECK (duration_unit IN ('days', 'weeks', 'months', 'years')),
  passing_date   DATE        NOT NULL,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT employee_computer_courses_duration_ck
    CHECK ((duration_value IS NULL) = (duration_unit IS NULL))
);
CREATE INDEX employee_computer_courses_employee_id_idx ON hr.employee_computer_courses (employee_id);
SELECT hr.attach_standard_triggers('hr.employee_computer_courses');

-- Prior experience --------------------------------------------------------------------

CREATE TABLE hr.employee_prior_experience (
  id               uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id      uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  organisation     TEXT        NOT NULL,
  designation_text TEXT        NULL,
  from_date        DATE        NOT NULL,
  to_date          DATE        NOT NULL,
  is_government    BOOLEAN     NOT NULL DEFAULT false,
  remarks          TEXT        NULL,
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT employee_prior_experience_dates_ck CHECK (to_date >= from_date)
);
CREATE INDEX employee_prior_experience_employee_id_idx ON hr.employee_prior_experience (employee_id);
SELECT hr.attach_standard_triggers('hr.employee_prior_experience');

-- Siblings ----------------------------------------------------------------------------

CREATE TABLE hr.employee_siblings (
  id                uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id       uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  name_en           TEXT        NOT NULL,
  name_bn           TEXT        NULL,
  relation          TEXT        NOT NULL CHECK (relation IN ('brother', 'sister')),
  date_of_birth     DATE        NULL,
  occupation        TEXT        NULL,
  address           TEXT        NULL,
  mobile            TEXT        NULL,
  rakub_employee_id uuid        NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  created_at        timestamptz NOT NULL DEFAULT now(),
  updated_at        timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT employee_siblings_not_self_ck
    CHECK (rakub_employee_id IS NULL OR rakub_employee_id <> employee_id)
);
CREATE INDEX employee_siblings_employee_id_idx       ON hr.employee_siblings (employee_id);
CREATE INDEX employee_siblings_rakub_employee_id_idx ON hr.employee_siblings (rakub_employee_id);
SELECT hr.attach_standard_triggers('hr.employee_siblings');

-- Triggers ----------------------------------------------------------------------------
-- Both read hr.employees as the caller. If the caller cannot see the employee the
-- check is skipped and the row is then refused by RLS.

-- Board required when the level needs one; passing year between birth year + 10 and
-- the current year.
CREATE FUNCTION hr.check_education_row() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_needs_board boolean;
  v_level_code  text;
  v_dob         date;
  v_min_year    int;
  v_max_year    int;
BEGIN
  SELECT l.needs_board, l.level_code INTO v_needs_board, v_level_code
    FROM hr.exam_levels l WHERE l.id = NEW.exam_level_id;
  IF v_needs_board AND NEW.board_id IS NULL THEN
    RAISE EXCEPTION 'An education board is required for exam level %', v_level_code
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT e.date_of_birth INTO v_dob FROM hr.employees e WHERE e.id = NEW.employee_id;
  IF v_dob IS NOT NULL THEN
    v_min_year := extract(year FROM v_dob)::int + 10;
    v_max_year := extract(year FROM current_date)::int;
    IF NEW.passing_year < v_min_year OR NEW.passing_year > v_max_year THEN
      RAISE EXCEPTION 'Passing year % must be between % (birth year + 10) and % (this year)',
        NEW.passing_year, v_min_year, v_max_year
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_check_education_row
  BEFORE INSERT OR UPDATE ON hr.employee_education
  FOR EACH ROW EXECUTE FUNCTION hr.check_education_row();

-- Prior experience must end before the RAKUB joining date.
CREATE FUNCTION hr.check_prior_experience() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_joining date;
BEGIN
  SELECT e.joining_date INTO v_joining FROM hr.employees e WHERE e.id = NEW.employee_id;
  IF v_joining IS NOT NULL AND NEW.to_date >= v_joining THEN
    RAISE EXCEPTION 'Prior experience must end before the RAKUB joining date % (to_date is %)',
      v_joining, NEW.to_date
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_check_prior_experience
  BEFORE INSERT OR UPDATE ON hr.employee_prior_experience
  FOR EACH ROW EXECUTE FUNCTION hr.check_prior_experience();

-- Functions ---------------------------------------------------------------------------

-- Years and months between two dates, days dropped: '1 yr 8 mo', '3 mo', '2 yrs';
-- '0 mo' under one month; NULL when a date is missing or p_to is before p_from.
CREATE FUNCTION hr.duration_between(p_from date, p_to date) RETURNS text
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
  WITH a AS (
    SELECT extract(year  FROM age(p_to, p_from))::int AS y,
           extract(month FROM age(p_to, p_from))::int AS m
  )
  SELECT CASE
           WHEN p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN NULL
           WHEN a.y = 0 AND a.m = 0 THEN '0 mo'
           ELSE concat_ws(' ',
                  CASE WHEN a.y = 1 THEN '1 yr' WHEN a.y > 1 THEN a.y || ' yrs' END,
                  CASE WHEN a.m > 0 THEN a.m || ' mo' END)
         END
    FROM a
$$;

-- The employee's education row with the highest level_rank; the latest passing_year
-- breaks ties (then the latest row, so the answer is always the same).
CREATE FUNCTION hr.highest_education(p_employee_id uuid) RETURNS hr.employee_education
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
  SELECT ed.*
    FROM hr.employee_education ed
    JOIN hr.exam_levels l ON l.id = ed.exam_level_id
   WHERE ed.employee_id = p_employee_id
   ORDER BY l.level_rank DESC, ed.passing_year DESC, ed.created_at DESC, ed.id DESC
   LIMIT 1
$$;

-- Views (RLS applies through security_invoker) ---------------------------------------

CREATE VIEW hr.v_employee_highest_education WITH (security_invoker = true) AS
SELECT DISTINCT ON (ed.employee_id)
       ed.employee_id,
       ed.exam_name,
       l.name_en AS level_name_en,
       ed.institution,
       ed.passing_year,
       CASE WHEN ed.result_type IN ('gpa', 'cgpa')
            THEN upper(ed.result_type) || ' '
                 || (ed.gpa_x100 / 100)::text || '.' || lpad((ed.gpa_x100 % 100)::text, 2, '0')
                 || ' of ' || (ed.gpa_scale_x100 / 100)::text
            ELSE ed.result_text
       END AS result_display
  FROM hr.employee_education ed
  JOIN hr.exam_levels l ON l.id = ed.exam_level_id
 ORDER BY ed.employee_id, l.level_rank DESC, ed.passing_year DESC, ed.created_at DESC, ed.id DESC;

CREATE VIEW hr.v_employee_experience WITH (security_invoker = true) AS
SELECT x.id,
       x.employee_id,
       x.organisation,
       x.designation_text,
       x.from_date,
       x.to_date,
       x.is_government,
       x.remarks,
       hr.duration_between(x.from_date, x.to_date) AS duration_text
  FROM hr.employee_prior_experience x;

-- Row-level security ------------------------------------------------------------------

ALTER TABLE hr.employee_education            ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_education            FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_banking_diplomas     ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_banking_diplomas     FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_professional_degrees ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_professional_degrees FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_computer_courses     ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_computer_courses     FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_prior_experience     ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_prior_experience     FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_siblings             ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_siblings             FORCE ROW LEVEL SECURITY;

CREATE POLICY owner_all ON hr.employee_education            TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.employee_banking_diplomas     TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.employee_professional_degrees TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.employee_computer_courses     TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.employee_prior_experience     TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.employee_siblings             TO rakub_owner USING (true) WITH CHECK (true);

-- Step-05 child pattern. Calls with only constant arguments are wrapped in (SELECT ...)
-- so they run once per query; the meaning is unchanged.
CREATE POLICY employee_education_select ON hr.employee_education FOR SELECT TO rakub_app
  USING (hr.can_see_employee(employee_id));
CREATE POLICY employee_education_insert ON hr.employee_education FOR INSERT TO rakub_app
  WITH CHECK (hr.can_see_employee(employee_id)
              AND (SELECT hr.has_permission('employee_records', 'create')));
CREATE POLICY employee_education_update ON hr.employee_education FOR UPDATE TO rakub_app
  USING      (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('employee_records', 'edit')))
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('employee_records', 'edit')));

CREATE POLICY employee_banking_diplomas_select ON hr.employee_banking_diplomas FOR SELECT TO rakub_app
  USING (hr.can_see_employee(employee_id));
CREATE POLICY employee_banking_diplomas_insert ON hr.employee_banking_diplomas FOR INSERT TO rakub_app
  WITH CHECK (hr.can_see_employee(employee_id)
              AND (SELECT hr.has_permission('employee_records', 'create')));
CREATE POLICY employee_banking_diplomas_update ON hr.employee_banking_diplomas FOR UPDATE TO rakub_app
  USING      (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('employee_records', 'edit')))
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('employee_records', 'edit')));

CREATE POLICY employee_professional_degrees_select ON hr.employee_professional_degrees FOR SELECT TO rakub_app
  USING (hr.can_see_employee(employee_id));
CREATE POLICY employee_professional_degrees_insert ON hr.employee_professional_degrees FOR INSERT TO rakub_app
  WITH CHECK (hr.can_see_employee(employee_id)
              AND (SELECT hr.has_permission('employee_records', 'create')));
CREATE POLICY employee_professional_degrees_update ON hr.employee_professional_degrees FOR UPDATE TO rakub_app
  USING      (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('employee_records', 'edit')))
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('employee_records', 'edit')));

CREATE POLICY employee_computer_courses_select ON hr.employee_computer_courses FOR SELECT TO rakub_app
  USING (hr.can_see_employee(employee_id));
CREATE POLICY employee_computer_courses_insert ON hr.employee_computer_courses FOR INSERT TO rakub_app
  WITH CHECK (hr.can_see_employee(employee_id)
              AND (SELECT hr.has_permission('employee_records', 'create')));
CREATE POLICY employee_computer_courses_update ON hr.employee_computer_courses FOR UPDATE TO rakub_app
  USING      (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('employee_records', 'edit')))
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('employee_records', 'edit')));

CREATE POLICY employee_prior_experience_select ON hr.employee_prior_experience FOR SELECT TO rakub_app
  USING (hr.can_see_employee(employee_id));
CREATE POLICY employee_prior_experience_insert ON hr.employee_prior_experience FOR INSERT TO rakub_app
  WITH CHECK (hr.can_see_employee(employee_id)
              AND (SELECT hr.has_permission('employee_records', 'create')));
CREATE POLICY employee_prior_experience_update ON hr.employee_prior_experience FOR UPDATE TO rakub_app
  USING      (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('employee_records', 'edit')))
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('employee_records', 'edit')));

CREATE POLICY employee_siblings_select ON hr.employee_siblings FOR SELECT TO rakub_app
  USING (hr.can_see_employee(employee_id));
CREATE POLICY employee_siblings_insert ON hr.employee_siblings FOR INSERT TO rakub_app
  WITH CHECK (hr.can_see_employee(employee_id)
              AND (SELECT hr.has_permission('employee_records', 'create')));
CREATE POLICY employee_siblings_update ON hr.employee_siblings FOR UPDATE TO rakub_app
  USING      (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('employee_records', 'edit')))
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('employee_records', 'edit')));

-- Grants ------------------------------------------------------------------------------

-- Default privileges gave rakub_app INSERT and UPDATE on the views too; they are read-only.
REVOKE INSERT, UPDATE ON hr.v_employee_highest_education, hr.v_employee_experience FROM rakub_app;
GRANT SELECT ON hr.v_employee_highest_education, hr.v_employee_experience TO rakub_app, rakub_report;

GRANT EXECUTE ON FUNCTION hr.duration_between(date, date) TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.highest_education(uuid)      TO rakub_app, rakub_report;

COMMIT;
