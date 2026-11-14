-- 003_masters.sql
-- Run as rakub_owner (via db/tools/migrate.ps1).
-- Editable reference lists (masters): pay scales with grades and steps, designations,
-- posts, employee classes, employment statuses, quota types, religions, leave types.
-- Starter rows are in db/seed/003_masters.sql.
--
-- Shared rules for every list table:
--   * codes are lower_snake_case, UNIQUE and permanent (a trigger refuses renaming);
--   * rows are never deleted: rakub_app has no DELETE, deactivate with is_active = false;
--   * provisional data is flagged (grade_confirmed, steps_verified, rules_confirmed).

BEGIN;

-- Code guard --------------------------------------------------------------------------
-- TG_ARGV[0] names the code column. A code may never change once the row exists.

CREATE FUNCTION hr.prevent_code_change() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_col text := TG_ARGV[0];
  v_old text := to_jsonb(OLD) ->> v_col;
  v_new text := to_jsonb(NEW) ->> v_col;
BEGIN
  IF v_new IS DISTINCT FROM v_old THEN
    RAISE EXCEPTION 'Column %.% is permanent: code "%" cannot be changed to "%"',
      TG_TABLE_NAME, v_col, v_old, v_new
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

-- Pay scales --------------------------------------------------------------------------

CREATE TABLE hr.pay_scales (
  id                   uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  scale_code           TEXT        NOT NULL UNIQUE
                         CHECK (scale_code ~ '^[a-z][a-z0-9_]*$'),
  name_en              TEXT        NOT NULL,
  effective_from       DATE        NOT NULL,
  effective_to         DATE        NULL,
  annual_increment_bps INTEGER     NOT NULL CHECK (annual_increment_bps BETWEEN 0 AND 5000),
  step_rounding_poisha BIGINT      NOT NULL CHECK (step_rounding_poisha > 0),
  currency_code        CHAR(3)     NOT NULL DEFAULT 'BDT',
  is_current           BOOLEAN     NOT NULL DEFAULT false,
  is_active            BOOLEAN     NOT NULL DEFAULT true,
  sort_order           SMALLINT    NOT NULL DEFAULT 100,
  created_at           timestamptz NOT NULL DEFAULT now(),
  updated_at           timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT pay_scales_effective_range_ck
    CHECK (effective_to IS NULL OR effective_to > effective_from)
);

-- At most one current pay scale.
CREATE UNIQUE INDEX pay_scales_one_current_uq ON hr.pay_scales (is_current) WHERE is_current;

SELECT hr.attach_standard_triggers('hr.pay_scales');
CREATE TRIGGER trg_code_permanent BEFORE UPDATE ON hr.pay_scales
  FOR EACH ROW EXECUTE FUNCTION hr.prevent_code_change('scale_code');

-- Pay grades --------------------------------------------------------------------------

CREATE TABLE hr.pay_grades (
  id                 uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  pay_scale_id       uuid        NOT NULL REFERENCES hr.pay_scales (id) ON DELETE RESTRICT,
  grade_no           SMALLINT    NOT NULL CHECK (grade_no BETWEEN 1 AND 20),
  start_basic_poisha BIGINT      NOT NULL CHECK (start_basic_poisha > 0),
  max_basic_poisha   BIGINT      NOT NULL,
  currency_code      CHAR(3)     NOT NULL DEFAULT 'BDT',
  steps_verified     BOOLEAN     NOT NULL DEFAULT false,
  is_active          BOOLEAN     NOT NULL DEFAULT true,
  sort_order         SMALLINT    NOT NULL DEFAULT 100,
  created_at         timestamptz NOT NULL DEFAULT now(),
  updated_at         timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT pay_grades_max_ge_start_ck CHECK (max_basic_poisha >= start_basic_poisha),
  -- Also serves as the index for the pay_scale_id foreign key.
  CONSTRAINT pay_grades_scale_grade_uq UNIQUE (pay_scale_id, grade_no)
);
SELECT hr.attach_standard_triggers('hr.pay_grades');

-- Pay grade steps ---------------------------------------------------------------------

CREATE TABLE hr.pay_grade_steps (
  id            uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  pay_grade_id  uuid        NOT NULL REFERENCES hr.pay_grades (id) ON DELETE RESTRICT,
  step_no       SMALLINT    NOT NULL CHECK (step_no >= 1),
  basic_poisha  BIGINT      NOT NULL CHECK (basic_poisha > 0),
  currency_code CHAR(3)     NOT NULL DEFAULT 'BDT',
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now(),
  -- Also serves as the index for the pay_grade_id foreign key.
  CONSTRAINT pay_grade_steps_grade_step_uq  UNIQUE (pay_grade_id, step_no),
  CONSTRAINT pay_grade_steps_grade_basic_uq UNIQUE (pay_grade_id, basic_poisha)
);
SELECT hr.attach_standard_triggers('hr.pay_grade_steps');

-- Step generation ---------------------------------------------------------------------
-- step 1 = start basic; step n+1 = step n x (10000 + bps) / 10000, rounded UP to a
-- multiple of step_rounding_poisha; the step that reaches or passes max basic is capped
-- at max basic and is the last. BIGINT arithmetic only.

CREATE FUNCTION hr.generate_grade_steps(p_pay_grade_id uuid) RETURNS INTEGER
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  c_max_steps constant int := 100;   -- safety stop; real scales have about 20 steps
  v_grade_no  smallint;
  v_start     bigint;
  v_max       bigint;
  v_bps       bigint;
  v_round     bigint;
  v_basic     bigint;
  v_next      bigint;
  v_step      int := 1;
BEGIN
  -- Lock the grade so two concurrent calls cannot both generate steps.
  SELECT g.grade_no, g.start_basic_poisha, g.max_basic_poisha,
         s.annual_increment_bps, s.step_rounding_poisha
    INTO v_grade_no, v_start, v_max, v_bps, v_round
    FROM hr.pay_grades g
    JOIN hr.pay_scales s ON s.id = g.pay_scale_id
   WHERE g.id = p_pay_grade_id
     FOR UPDATE OF g;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Pay grade % does not exist', p_pay_grade_id
      USING ERRCODE = 'no_data_found';
  END IF;

  IF EXISTS (SELECT 1 FROM hr.pay_grade_steps WHERE pay_grade_id = p_pay_grade_id) THEN
    RAISE EXCEPTION 'Pay grade % (grade %) already has steps; no steps were generated',
      p_pay_grade_id, v_grade_no
      USING ERRCODE = 'unique_violation';
  END IF;

  IF v_start < v_max AND v_bps = 0 THEN
    RAISE EXCEPTION 'Grade % cannot be stepped: annual_increment_bps is 0 but start basic is below max basic',
      v_grade_no
      USING ERRCODE = 'check_violation';
  END IF;

  v_basic := v_start;
  INSERT INTO hr.pay_grade_steps (pay_grade_id, step_no, basic_poisha)
  VALUES (p_pay_grade_id, 1, v_basic);

  WHILE v_basic < v_max LOOP
    -- ceil(basic x (10000 + bps) / (10000 x rounding)) x rounding, in integers.
    v_next := ((v_basic * (10000 + v_bps) + 10000 * v_round - 1) / (10000 * v_round)) * v_round;
    IF v_next > v_max THEN
      v_next := v_max;
    END IF;
    v_step := v_step + 1;
    IF v_step > c_max_steps THEN
      RAISE EXCEPTION 'Grade % needs more than % steps; check its figures', v_grade_no, c_max_steps
        USING ERRCODE = 'check_violation';
    END IF;
    INSERT INTO hr.pay_grade_steps (pay_grade_id, step_no, basic_poisha)
    VALUES (p_pay_grade_id, v_step, v_next);
    v_basic := v_next;
  END LOOP;

  RETURN v_step;
END
$$;

GRANT EXECUTE ON FUNCTION hr.generate_grade_steps(uuid) TO rakub_app;

-- Designations ------------------------------------------------------------------------

CREATE TABLE hr.designations (
  id               uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  desig_code       TEXT        NOT NULL UNIQUE CHECK (desig_code ~ '^[a-z][a-z0-9_]*$'),
  short_name       TEXT        NOT NULL,
  name_en          TEXT        NOT NULL,
  name_bn          TEXT        NULL,
  staff_category   TEXT        NOT NULL CHECK (staff_category IN ('executive', 'officer', 'staff')),
  cadre            TEXT        NOT NULL DEFAULT 'general'
                     CHECK (cadre IN ('general', 'ict', 'engineering', 'other')),
  default_grade_no SMALLINT    NULL CHECK (default_grade_no BETWEEN 1 AND 20),
  -- 1 = most senior; used for seniority lists. DEFERRABLE so a single UPDATE (or a
  -- transaction with SET CONSTRAINTS ... DEFERRED) can renumber ranks.
  rank_order       SMALLINT    NOT NULL,
  grade_confirmed  BOOLEAN     NOT NULL DEFAULT false,
  is_active        BOOLEAN     NOT NULL DEFAULT true,
  sort_order       SMALLINT    NOT NULL DEFAULT 100,
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT designations_rank_order_uq UNIQUE (rank_order) DEFERRABLE INITIALLY IMMEDIATE
);
SELECT hr.attach_standard_triggers('hr.designations');
CREATE TRIGGER trg_code_permanent BEFORE UPDATE ON hr.designations
  FOR EACH ROW EXECUTE FUNCTION hr.prevent_code_change('desig_code');

-- Posts -------------------------------------------------------------------------------

CREATE TABLE hr.posts (
  id                    uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  post_code             TEXT        NOT NULL UNIQUE CHECK (post_code ~ '^[a-z][a-z0-9_]*$'),
  name_en               TEXT        NOT NULL,
  name_bn               TEXT        NULL,
  allowed_office_levels TEXT[]      NOT NULL,
  is_head_of_office     BOOLEAN     NOT NULL DEFAULT false,
  is_active             BOOLEAN     NOT NULL DEFAULT true,
  sort_order            SMALLINT    NOT NULL DEFAULT 100,
  created_at            timestamptz NOT NULL DEFAULT now(),
  updated_at            timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT posts_allowed_office_levels_ck
    CHECK (cardinality(allowed_office_levels) > 0
           AND allowed_office_levels <@ ARRAY['head_office', 'division', 'zone', 'branch',
                                              'div_audit', 'zone_audit',
                                              'training_institute', 'other']::text[])
);
SELECT hr.attach_standard_triggers('hr.posts');
CREATE TRIGGER trg_code_permanent BEFORE UPDATE ON hr.posts
  FOR EACH ROW EXECUTE FUNCTION hr.prevent_code_change('post_code');

-- Employee classes --------------------------------------------------------------------

CREATE TABLE hr.employee_classes (
  id         uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  class_code TEXT        NOT NULL UNIQUE CHECK (class_code ~ '^[a-z][a-z0-9_]*$'),
  name_en    TEXT        NOT NULL,
  name_bn    TEXT        NULL,
  is_regular BOOLEAN     NOT NULL DEFAULT false,   -- true only for permanent staff
  is_active  BOOLEAN     NOT NULL DEFAULT true,
  sort_order SMALLINT    NOT NULL DEFAULT 100,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
SELECT hr.attach_standard_triggers('hr.employee_classes');
CREATE TRIGGER trg_code_permanent BEFORE UPDATE ON hr.employee_classes
  FOR EACH ROW EXECUTE FUNCTION hr.prevent_code_change('class_code');

-- Employment statuses -----------------------------------------------------------------

CREATE TABLE hr.employment_statuses (
  id           uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  status_code  TEXT        NOT NULL UNIQUE CHECK (status_code ~ '^[a-z][a-z0-9_]*$'),
  name_en      TEXT        NOT NULL,
  name_bn      TEXT        NULL,
  status_kind  TEXT        NOT NULL
                 CHECK (status_kind IN ('active', 'prl', 'suspended', 'separated', 'other')),
  draws_salary BOOLEAN     NOT NULL,
  is_active    BOOLEAN     NOT NULL DEFAULT true,
  sort_order   SMALLINT    NOT NULL DEFAULT 100,
  created_at   timestamptz NOT NULL DEFAULT now(),
  updated_at   timestamptz NOT NULL DEFAULT now()
);
SELECT hr.attach_standard_triggers('hr.employment_statuses');
CREATE TRIGGER trg_code_permanent BEFORE UPDATE ON hr.employment_statuses
  FOR EACH ROW EXECUTE FUNCTION hr.prevent_code_change('status_code');

-- Quota types -------------------------------------------------------------------------

CREATE TABLE hr.quota_types (
  id         uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  quota_code TEXT        NOT NULL UNIQUE CHECK (quota_code ~ '^[a-z][a-z0-9_]*$'),
  name_en    TEXT        NOT NULL,
  name_bn    TEXT        NULL,
  is_active  BOOLEAN     NOT NULL DEFAULT true,
  sort_order SMALLINT    NOT NULL DEFAULT 100,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
SELECT hr.attach_standard_triggers('hr.quota_types');
CREATE TRIGGER trg_code_permanent BEFORE UPDATE ON hr.quota_types
  FOR EACH ROW EXECUTE FUNCTION hr.prevent_code_change('quota_code');

-- Religions ---------------------------------------------------------------------------

CREATE TABLE hr.religions (
  id            uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  religion_code TEXT        NOT NULL UNIQUE CHECK (religion_code ~ '^[a-z][a-z0-9_]*$'),
  name_en       TEXT        NOT NULL,
  name_bn       TEXT        NULL,
  is_active     BOOLEAN     NOT NULL DEFAULT true,
  sort_order    SMALLINT    NOT NULL DEFAULT 100,
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now()
);
SELECT hr.attach_standard_triggers('hr.religions');
CREATE TRIGGER trg_code_permanent BEFORE UPDATE ON hr.religions
  FOR EACH ROW EXECUTE FUNCTION hr.prevent_code_change('religion_code');

-- Leave types -------------------------------------------------------------------------

CREATE TABLE hr.leave_types (
  id                   uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  leave_code           TEXT        NOT NULL UNIQUE CHECK (leave_code ~ '^[a-z][a-z0-9_]*$'),
  name_en              TEXT        NOT NULL,
  name_bn              TEXT        NULL,
  pay_rule             TEXT        NOT NULL CHECK (pay_rule IN ('full', 'half', 'none')),
  accrual_rule         TEXT        NOT NULL
                         CHECK (accrual_rule IN ('per_duty_days', 'per_calendar_year', 'none')),
  accrual_divisor      SMALLINT    NULL CHECK (accrual_divisor > 0),   -- 1 day per N duty days
  annual_quota_days    SMALLINT    NULL CHECK (annual_quota_days > 0),
  max_balance_days     SMALLINT    NULL CHECK (max_balance_days > 0),
  max_days_per_spell   SMALLINT    NULL CHECK (max_days_per_spell > 0),
  max_times_in_service SMALLINT    NULL CHECK (max_times_in_service > 0),
  gender_rule          TEXT        NOT NULL DEFAULT 'any'
                         CHECK (gender_rule IN ('any', 'female', 'male')),
  is_encashable        BOOLEAN     NOT NULL DEFAULT false,
  needs_certificate    BOOLEAN     NOT NULL DEFAULT false,
  is_prl               BOOLEAN     NOT NULL DEFAULT false,
  rules_confirmed      BOOLEAN     NOT NULL DEFAULT false,
  is_active            BOOLEAN     NOT NULL DEFAULT true,
  sort_order           SMALLINT    NOT NULL DEFAULT 100,
  created_at           timestamptz NOT NULL DEFAULT now(),
  updated_at           timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT leave_types_duty_days_divisor_ck
    CHECK (accrual_rule <> 'per_duty_days' OR accrual_divisor IS NOT NULL),
  CONSTRAINT leave_types_calendar_quota_ck
    CHECK (accrual_rule <> 'per_calendar_year' OR annual_quota_days IS NOT NULL)
);

-- At most one active PRL leave type.
CREATE UNIQUE INDEX leave_types_one_active_prl_uq ON hr.leave_types (is_prl)
  WHERE is_prl AND is_active;

SELECT hr.attach_standard_triggers('hr.leave_types');
CREATE TRIGGER trg_code_permanent BEFORE UPDATE ON hr.leave_types
  FOR EACH ROW EXECUTE FUNCTION hr.prevent_code_change('leave_code');

-- Pay grade steps view ----------------------------------------------------------------

CREATE VIEW hr.v_pay_grade_steps AS
SELECT s.scale_code,
       g.grade_no,
       st.step_no,
       st.basic_poisha,
       to_char(st.basic_poisha / 100, 'FM999,999,999,999,990')
         || '.' || lpad((st.basic_poisha % 100)::text, 2, '0') AS basic_taka,
       g.steps_verified
  FROM hr.pay_grade_steps st
  JOIN hr.pay_grades      g ON g.id = st.pay_grade_id
  JOIN hr.pay_scales      s ON s.id = g.pay_scale_id;

-- Default privileges gave rakub_app INSERT and UPDATE on the view too; it is read-only.
REVOKE INSERT, UPDATE ON hr.v_pay_grade_steps FROM rakub_app;
GRANT SELECT ON hr.v_pay_grade_steps TO rakub_app, rakub_report;

COMMIT;
