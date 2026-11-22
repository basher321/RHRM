-- 022_payroll_engine.sql  (spec 21 - Payroll engine, source spec item 24 a-m and the
-- receivables / payables list; numbered 022 because 021 is 021_discipline_audit)
-- Run as rakub_owner (via db/tools/migrate.ps1).
-- Payrolls, pay entities and bank accounts; pay components with dated versions and a
-- safe formula language; pay groups by eligibility; cycles, calendars and runs with
-- calculation, reset, selective recalculation, approval and finalisation; inputs;
-- results, payslips and run views; receivables and payables; the finalisation postings
-- promised by steps 16, 18, 19 and 20.
-- Payrolls, cycles, variables, starter components and groups: db/seed/021_payroll.sql.
--
-- Actors are recognised by identity:
--   own    - the employee linked to the current user (hr.current_employee_id());
--   system - current_user = rakub_owner, i.e. inside the SECURITY DEFINER functions of
--            this migration (and seed scripts); business rules still apply to it,
--            permission and different-user checks do not.
-- Resource payroll_runs: view to read; create or edit to add and change definitions,
-- runs, inputs, receivables and payables; edit to calculate, reset and recalculate;
-- approve (not the creator) to approve and finalise a run and to approve receivables and
-- payables; approve also to change a component version that covers the period of a run
-- that is not yet finalised.
--
-- Formulas: hr.validate_formula tokenizes and allows only numbers, + - * / ( ) , < <= >
-- >= = <>, AND, OR, NOT, MIN, MAX, ROUND, FLOOR, CEIL, IF, seeded variables and active
-- component codes. hr.formula_sql turns a valid formula into a SQL expression (MIN ->
-- LEAST, MAX -> GREATEST, ROUND / FLOOR / CEIL / IF -> hr.formula_round / _floor / _ceil
-- / _if; every number becomes a numeric literal); the identifiers become literals
-- (hr.eval_formula) or references to the per-employee variables and lines (the run
-- calculation). A name that is a variable means the variable (BASIC is the monthly
-- basic, not the prorated BASIC line); any other name is the amount of that component's
-- line already computed for the employee (0 when there is none).
--
-- Calculation (hr.calculate_pay_run / hr.recalculate_components) is set-based: one
-- temporary table holds every employee's variables and computed lines, then one
-- statement per component, in processing order, computes that component for all
-- employees. Each amount: calc type (with overrides) -> proration (paid_days or
-- calendar_days, not for input components) -> min / max clamp -> rounding; never below 0.
--
-- hr.pay_component_dependencies is a view over pay_component_versions.depends_on (set
-- by the version trigger), so no row is ever deleted to rebuild it.
--
-- Also replaces hr.check_medical_claim (017): unchanged, except that an approved claim
-- may have paid_via set to 'payroll' (or back to NULL) with approve on medical_claims,
-- so the run can pay it (spec 21 F: approved claims with paid_via 'payroll').
--
-- Results (pay_run_employees, pay_run_lines) are written only by the functions of this
-- migration; rakub_app has no INSERT / UPDATE policy and no DELETE on them. A reset
-- deletes the run's own result rows - the only DELETE in the payroll engine.
--
-- RLS recursion: policies call hr.has_permission, hr.has_all_offices, hr.can_see_office
-- (SECURITY DEFINER), hr.can_see_employee / hr.current_employee_id and
-- hr.pay_run_is_finalised (SECURITY DEFINER). Line policies read pay_run_employees,
-- whose policies read no other payroll table; the run policy reads pay_run_employees.

BEGIN;

-- =====================================================================================
-- Rounding and formula helper functions (IMMUTABLE, no table access)
-- =====================================================================================

-- x rounded to a multiple of p_step: 'half_up' (halves away from zero), 'up' (ceiling),
-- 'down' (floor). Exact NUMERIC arithmetic.
CREATE FUNCTION hr.round_to(p_x numeric, p_step numeric, p_mode text) RETURNS numeric
LANGUAGE sql IMMUTABLE
SET search_path = hr, pg_temp
AS $$
  SELECT CASE
           WHEN p_x IS NULL THEN NULL
           WHEN p_step IS NULL OR p_step <= 0 THEN p_x
           WHEN p_mode = 'up'   THEN ceil(p_x / p_step) * p_step
           WHEN p_mode = 'down' THEN floor(p_x / p_step) * p_step
           ELSE sign(p_x) * floor(abs(p_x) / p_step + 0.5) * p_step
         END
$$;

CREATE FUNCTION hr.formula_round(p_x numeric, p_step numeric DEFAULT 1) RETURNS numeric
LANGUAGE sql IMMUTABLE SET search_path = hr, pg_temp
AS $$ SELECT hr.round_to(p_x, p_step, 'half_up') $$;

CREATE FUNCTION hr.formula_floor(p_x numeric, p_step numeric DEFAULT 1) RETURNS numeric
LANGUAGE sql IMMUTABLE SET search_path = hr, pg_temp
AS $$ SELECT hr.round_to(p_x, p_step, 'down') $$;

CREATE FUNCTION hr.formula_ceil(p_x numeric, p_step numeric DEFAULT 1) RETURNS numeric
LANGUAGE sql IMMUTABLE SET search_path = hr, pg_temp
AS $$ SELECT hr.round_to(p_x, p_step, 'up') $$;

CREATE FUNCTION hr.formula_if(p_cond boolean, p_a numeric, p_b numeric) RETURNS numeric
LANGUAGE sql IMMUTABLE SET search_path = hr, pg_temp
AS $$ SELECT CASE WHEN p_cond THEN p_a ELSE p_b END $$;

-- =====================================================================================
-- A. Payrolls, pay entities, bank accounts
-- =====================================================================================

CREATE TABLE hr.payrolls (
  id               uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  payroll_code     TEXT        NOT NULL UNIQUE,
  name_en          TEXT        NOT NULL,
  staff_categories TEXT[]      NOT NULL,
  class_codes      TEXT[]      NULL,
  is_active        BOOLEAN     NOT NULL DEFAULT true,
  sort_order       SMALLINT    NOT NULL DEFAULT 100,
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT payrolls_categories_ck
    CHECK (cardinality(staff_categories) > 0
           AND staff_categories <@ ARRAY['executive', 'officer', 'staff']::text[])
);
SELECT hr.attach_standard_triggers('hr.payrolls');

CREATE TABLE hr.pay_entities (
  id          uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  entity_code TEXT        NOT NULL UNIQUE,
  name_en     TEXT        NOT NULL,
  entity_kind TEXT        NOT NULL CHECK (entity_kind IN ('disbursing_office', 'cost_centre', 'bank')),
  office_id   uuid        NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  is_active   BOOLEAN     NOT NULL DEFAULT true,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now(),
  -- Lets employee_pay_entities copy the kind through a composite foreign key.
  CONSTRAINT pay_entities_id_kind_uq UNIQUE (id, entity_kind)
);
CREATE INDEX pay_entities_office_id_idx ON hr.pay_entities (office_id);
SELECT hr.attach_standard_triggers('hr.pay_entities');

CREATE TABLE hr.employee_pay_entities (
  id             uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id    uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  pay_entity_id  uuid        NOT NULL,
  entity_kind    TEXT        NOT NULL,
  effective_from DATE        NOT NULL,
  effective_to   DATE        NULL,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT employee_pay_entities_entity_fk FOREIGN KEY (pay_entity_id, entity_kind)
    REFERENCES hr.pay_entities (id, entity_kind) ON DELETE RESTRICT,
  CONSTRAINT employee_pay_entities_dates_ck CHECK (effective_to IS NULL OR effective_to > effective_from),
  -- Its gist index also serves the employee_id foreign key.
  CONSTRAINT employee_pay_entities_no_overlap EXCLUDE USING gist
    (employee_id WITH =, entity_kind WITH =, daterange(effective_from, effective_to, '[)') WITH &&)
);
CREATE INDEX employee_pay_entities_entity_idx ON hr.employee_pay_entities (pay_entity_id, entity_kind);
SELECT hr.attach_standard_triggers('hr.employee_pay_entities');

CREATE TABLE hr.employee_bank_accounts (
  id             uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id    uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  bank_name      TEXT        NOT NULL,
  branch_name    TEXT        NULL,
  account_no_enc BYTEA       NOT NULL,
  account_last4  CHAR(4)     NOT NULL,
  routing_no     TEXT        NULL,
  effective_from DATE        NOT NULL,
  effective_to   DATE        NULL,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT employee_bank_accounts_dates_ck CHECK (effective_to IS NULL OR effective_to > effective_from),
  -- Its gist index also serves the employee_id foreign key.
  CONSTRAINT employee_bank_accounts_no_overlap EXCLUDE USING gist
    (employee_id WITH =, daterange(effective_from, effective_to, '[)') WITH &&)
);
SELECT hr.attach_standard_triggers('hr.employee_bank_accounts');

-- Stores a bank account (number encrypted with app.enc_key, last 4 digits in clear) from
-- p_from and closes the employee's open account the day before ('[)': effective_to =
-- p_from). Needs edit on payroll_runs and the employee's office in scope. The account
-- number is never returned or logged.
CREATE FUNCTION hr.set_bank_account(p_employee_id uuid, p_bank text, p_branch text, p_account_no text,
                                    p_routing text, p_from date) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_key    text := current_setting('app.enc_key', true);
  v_office uuid;
  v_id     uuid;
BEGIN
  IF v_key IS NULL OR v_key = '' THEN
    RAISE EXCEPTION 'set_bank_account: app.enc_key is not set; nothing was stored'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF NOT hr.has_permission('payroll_runs', 'edit') THEN
    RAISE EXCEPTION 'set_bank_account: not permitted (needs edit on payroll_runs)'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT coalesce(e.current_office_id, e.appointed_office_id) INTO v_office FROM hr.employees e WHERE e.id = p_employee_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'set_bank_account: employee % does not exist', p_employee_id
      USING ERRCODE = 'no_data_found';
  END IF;
  IF NOT hr.can_see_office(v_office) THEN
    RAISE EXCEPTION 'set_bank_account: the employee''s office is not in your scope'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_account_no IS NULL OR p_account_no !~ '^[0-9A-Za-z-]{4,34}$' THEN
    RAISE EXCEPTION 'set_bank_account: the account number must be 4 to 34 letters, digits or hyphens'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF nullif(btrim(p_bank), '') IS NULL OR p_from IS NULL THEN
    RAISE EXCEPTION 'set_bank_account: bank name and start date are required'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('bank_account:' || p_employee_id, 0));
  IF EXISTS (SELECT 1 FROM hr.employee_bank_accounts b
              WHERE b.employee_id = p_employee_id AND b.effective_from >= p_from) THEN
    RAISE EXCEPTION 'set_bank_account: the employee already has an account from % or later', p_from
      USING ERRCODE = 'check_violation';
  END IF;
  UPDATE hr.employee_bank_accounts SET effective_to = p_from
   WHERE employee_id = p_employee_id AND effective_to IS NULL;
  INSERT INTO hr.employee_bank_accounts (employee_id, bank_name, branch_name, account_no_enc, account_last4,
                                         routing_no, effective_from)
  VALUES (p_employee_id, btrim(p_bank), nullif(btrim(p_branch), ''), hr.pgp_sym_encrypt(p_account_no, v_key),
          right(p_account_no, 4), nullif(btrim(p_routing), ''), p_from)
  RETURNING id INTO v_id;
  RETURN v_id;
END
$$;

-- The one active payroll whose staff_categories contain the category of the employee's
-- designation on p_date (and whose class_codes, when set, contain the employee's class).
-- 21000 'employee matches N payrolls' when not exactly one.
CREATE FUNCTION hr.payroll_for(p_employee_id uuid, p_date date) RETURNS uuid
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_cat   text;
  v_class text;
  v_ids   uuid[];
BEGIN
  SELECT d.staff_category INTO v_cat
    FROM hr.employee_postings p JOIN hr.designations d ON d.id = p.designation_id
   WHERE p.employee_id = p_employee_id AND p.effective_from <= p_date
     AND (p.effective_to IS NULL OR p_date < p.effective_to)
   ORDER BY p.effective_from DESC LIMIT 1;
  IF v_cat IS NULL THEN
    SELECT d.staff_category INTO v_cat
      FROM hr.employees e JOIN hr.designations d ON d.id = e.current_designation_id
     WHERE e.id = p_employee_id;
  END IF;
  SELECT c.class_code INTO v_class
    FROM hr.employee_class_history h JOIN hr.employee_classes c ON c.id = h.class_id
   WHERE h.employee_id = p_employee_id AND h.effective_from <= p_date
     AND (h.effective_to IS NULL OR p_date < h.effective_to)
   ORDER BY h.effective_from DESC LIMIT 1;
  SELECT array_agg(p.id ORDER BY p.sort_order, p.payroll_code) INTO v_ids
    FROM hr.payrolls p
   WHERE p.is_active
     AND v_cat = ANY (p.staff_categories)
     AND (p.class_codes IS NULL OR v_class = ANY (p.class_codes));
  IF coalesce(cardinality(v_ids), 0) <> 1 THEN
    RAISE EXCEPTION 'employee matches % payrolls (employee %, %)', coalesce(cardinality(v_ids), 0), p_employee_id, p_date
      USING ERRCODE = 'cardinality_violation';
  END IF;
  RETURN v_ids[1];
END
$$;

-- =====================================================================================
-- C. Formula language (variables first: the version trigger uses them)
-- =====================================================================================

CREATE TABLE hr.formula_variables (
  id            uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  variable_code TEXT        NOT NULL UNIQUE CHECK (variable_code ~ '^[A-Z][A-Z0-9_]{1,29}$'),
  description   TEXT        NOT NULL,
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now()
);
SELECT hr.attach_standard_triggers('hr.formula_variables');
REVOKE INSERT, UPDATE ON hr.formula_variables FROM rakub_app;

-- =====================================================================================
-- B. Pay components and versions
-- =====================================================================================

CREATE TABLE hr.pay_components (
  id             uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  component_code TEXT        NOT NULL UNIQUE CHECK (component_code ~ '^[A-Z][A-Z0-9_]{1,29}$'),
  name_en        TEXT        NOT NULL,
  name_bn        TEXT        NULL,
  component_kind TEXT        NOT NULL CHECK (component_kind IN ('earning', 'deduction', 'employer', 'info')),
  is_taxable     BOOLEAN     NOT NULL DEFAULT false,
  payslip_order  SMALLINT    NOT NULL DEFAULT 100,
  is_active      BOOLEAN     NOT NULL DEFAULT true,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now()
);
SELECT hr.attach_standard_triggers('hr.pay_components');

CREATE TABLE hr.pay_component_versions (
  id                   uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  component_id         uuid        NOT NULL REFERENCES hr.pay_components (id) ON DELETE RESTRICT,
  effective_from       DATE        NOT NULL,
  effective_to         DATE        NULL,
  calc_type            TEXT        NOT NULL CHECK (calc_type IN ('fixed', 'percent_of', 'formula', 'input')),
  fixed_poisha         BIGINT      NULL CHECK (fixed_poisha >= 0),
  rate_bps             INTEGER     NULL CHECK (rate_bps >= 0),
  base_component_code  TEXT        NULL,
  formula              TEXT        NULL,
  processing_order     SMALLINT    NOT NULL,
  frequency            TEXT        NOT NULL DEFAULT 'monthly'
                         CHECK (frequency IN ('monthly', 'quarterly', 'half_yearly', 'yearly', 'one_time')),
  pay_months           SMALLINT[]  NULL,
  rounding_mode        TEXT        NOT NULL DEFAULT 'half_up' CHECK (rounding_mode IN ('half_up', 'up', 'down')),
  rounding_step_poisha BIGINT      NOT NULL DEFAULT 1 CHECK (rounding_step_poisha > 0),
  proration            TEXT        NOT NULL DEFAULT 'paid_days'
                         CHECK (proration IN ('none', 'calendar_days', 'paid_days')),
  override_level       TEXT        NOT NULL DEFAULT 'none' CHECK (override_level IN ('none', 'group', 'employee')),
  min_poisha           BIGINT      NULL CHECK (min_poisha >= 0),
  max_poisha           BIGINT      NULL CHECK (max_poisha >= 0),
  depends_on           TEXT[]      NOT NULL DEFAULT '{}',          -- set by trigger
  created_at           timestamptz NOT NULL DEFAULT now(),
  updated_at           timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT pay_component_versions_dates_ck CHECK (effective_to IS NULL OR effective_to > effective_from),
  CONSTRAINT pay_component_versions_fixed_ck
    CHECK (calc_type <> 'fixed' OR (fixed_poisha IS NOT NULL AND rate_bps IS NULL AND formula IS NULL)),
  CONSTRAINT pay_component_versions_percent_ck
    CHECK (calc_type <> 'percent_of' OR (rate_bps IS NOT NULL AND base_component_code IS NOT NULL AND formula IS NULL)),
  CONSTRAINT pay_component_versions_formula_ck
    CHECK (calc_type <> 'formula' OR (nullif(btrim(formula), '') IS NOT NULL AND fixed_poisha IS NULL AND rate_bps IS NULL)),
  CONSTRAINT pay_component_versions_input_ck
    CHECK (calc_type <> 'input' OR (fixed_poisha IS NULL AND rate_bps IS NULL AND formula IS NULL
                                    AND base_component_code IS NULL)),
  CONSTRAINT pay_component_versions_months_ck
    CHECK (frequency = 'monthly' OR (pay_months IS NOT NULL AND cardinality(pay_months) > 0
                                     AND pay_months <@ ARRAY[1,2,3,4,5,6,7,8,9,10,11,12]::smallint[])),
  CONSTRAINT pay_component_versions_minmax_ck
    CHECK (min_poisha IS NULL OR max_poisha IS NULL OR min_poisha <= max_poisha),
  -- Its gist index also serves the component_id foreign key.
  CONSTRAINT pay_component_versions_no_overlap EXCLUDE USING gist
    (component_id WITH =, daterange(effective_from, effective_to, '[)') WITH &&)
);
SELECT hr.attach_standard_triggers('hr.pay_component_versions');

-- Component-level dependencies (from every version of the component).
CREATE VIEW hr.pay_component_dependencies WITH (security_invoker = true) AS
SELECT DISTINCT v.component_id, d.code AS depends_on_code
  FROM hr.pay_component_versions v
 CROSS JOIN LATERAL unnest(v.depends_on) AS d (code);

-- Tokens of a formula: kind ('num', 'ident', 'op', 'lparen', 'rparen', 'comma') and text.
-- Raises 22023 'invalid formula: <token>' for anything outside the language.
CREATE FUNCTION hr.formula_tokens(p_formula text, OUT pos integer, OUT kind text, OUT tok text)
RETURNS SETOF record
LANGUAGE plpgsql IMMUTABLE
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_len integer := length(coalesce(p_formula, ''));
  i     integer := 1;
  n     integer := 0;
  c     text;
  v_m   text;
BEGIN
  IF nullif(btrim(p_formula), '') IS NULL THEN
    RAISE EXCEPTION 'invalid formula: empty'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  WHILE i <= v_len LOOP
    c := substr(p_formula, i, 1);
    IF c ~ '\s' THEN
      i := i + 1;
      CONTINUE;
    END IF;
    n := n + 1;
    pos := n;
    IF substr(p_formula, i, 2) = '--' THEN
      RAISE EXCEPTION 'invalid formula: -- (in %)', p_formula
        USING ERRCODE = 'invalid_parameter_value';
    END IF;
    IF c ~ '[0-9]' THEN
      v_m := substring(substr(p_formula, i) FROM '^[0-9]+(?:\.[0-9]+)?');
      kind := 'num'; tok := v_m;
      i := i + length(v_m);
    ELSIF c ~ '[A-Za-z_]' THEN
      v_m := substring(substr(p_formula, i) FROM '^[A-Za-z_][A-Za-z0-9_]*');
      kind := 'ident'; tok := v_m;
      i := i + length(v_m);
    ELSIF substr(p_formula, i, 2) IN ('<=', '>=', '<>') THEN
      kind := 'op'; tok := substr(p_formula, i, 2);
      i := i + 2;
    ELSIF c IN ('+', '-', '*', '/', '<', '>', '=') THEN
      kind := 'op'; tok := c;
      i := i + 1;
    ELSIF c = '(' THEN
      kind := 'lparen'; tok := c; i := i + 1;
    ELSIF c = ')' THEN
      kind := 'rparen'; tok := c; i := i + 1;
    ELSIF c = ',' THEN
      kind := 'comma'; tok := c; i := i + 1;
    ELSE
      RAISE EXCEPTION 'invalid formula: % (in %)', c, p_formula
        USING ERRCODE = 'invalid_parameter_value';
    END IF;
    RETURN NEXT;
  END LOOP;
END
$$;

-- Validates a formula and returns the identifiers it references (variables and
-- component codes, in order of first use). Raises 22023 'invalid formula: <token>'.
CREATE FUNCTION hr.validate_formula(p_formula text) RETURNS text[]
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  t       record;
  v_depth integer := 0;
  v_ids   text[]  := '{}';
  v_word  text;
BEGIN
  FOR t IN SELECT * FROM hr.formula_tokens(p_formula) ORDER BY pos LOOP
    IF t.kind = 'lparen' THEN
      v_depth := v_depth + 1;
    ELSIF t.kind = 'rparen' THEN
      v_depth := v_depth - 1;
      IF v_depth < 0 THEN
        RAISE EXCEPTION 'invalid formula: unbalanced ) (in %)', p_formula
          USING ERRCODE = 'invalid_parameter_value';
      END IF;
    ELSIF t.kind = 'ident' THEN
      v_word := upper(t.tok);
      IF v_word IN ('AND', 'OR', 'NOT', 'MIN', 'MAX', 'ROUND', 'FLOOR', 'CEIL', 'IF') THEN
        CONTINUE;
      END IF;
      IF NOT EXISTS (SELECT 1 FROM hr.formula_variables fv WHERE fv.variable_code = t.tok)
         AND NOT EXISTS (SELECT 1 FROM hr.pay_components pc WHERE pc.component_code = t.tok AND pc.is_active) THEN
        RAISE EXCEPTION 'invalid formula: % (in %)', t.tok, p_formula
          USING ERRCODE = 'invalid_parameter_value';
      END IF;
      IF NOT (t.tok = ANY (v_ids)) THEN
        v_ids := v_ids || t.tok;
      END IF;
    END IF;
  END LOOP;
  IF v_depth <> 0 THEN
    RAISE EXCEPTION 'invalid formula: unbalanced ( (in %)', p_formula
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  RETURN v_ids;
END
$$;

-- SQL text of a validated formula. p_mode 'literal': identifiers become numeric
-- literals from p_values; 'rows': variables become (t.vars ->> 'X')::numeric and
-- component codes coalesce((t.lines ->> 'X')::numeric, 0); with p_earning_basic, BASIC
-- becomes the subsistence-adjusted basic (t.vars ->> 'BASIC_EARN').
CREATE FUNCTION hr.formula_sql(p_formula text, p_mode text, p_values jsonb DEFAULT NULL,
                               p_earning_basic boolean DEFAULT false) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  t      record;
  v_sql  text := '';
  v_word text;
  v_var  boolean;
BEGIN
  PERFORM hr.validate_formula(p_formula);
  FOR t IN SELECT * FROM hr.formula_tokens(p_formula) ORDER BY pos LOOP
    IF t.kind = 'num' THEN
      v_sql := v_sql || ' ' || t.tok || '::numeric';
    ELSIF t.kind = 'ident' THEN
      v_word := upper(t.tok);
      IF v_word IN ('AND', 'OR', 'NOT') THEN
        v_sql := v_sql || ' ' || v_word;
      ELSIF v_word = 'MIN' THEN v_sql := v_sql || ' LEAST';
      ELSIF v_word = 'MAX' THEN v_sql := v_sql || ' GREATEST';
      ELSIF v_word = 'ROUND' THEN v_sql := v_sql || ' hr.formula_round';
      ELSIF v_word = 'FLOOR' THEN v_sql := v_sql || ' hr.formula_floor';
      ELSIF v_word = 'CEIL' THEN v_sql := v_sql || ' hr.formula_ceil';
      ELSIF v_word = 'IF' THEN v_sql := v_sql || ' hr.formula_if';
      ELSIF p_mode = 'literal' THEN
        IF p_values IS NULL OR NOT (p_values ? t.tok) OR jsonb_typeof(p_values -> t.tok) <> 'number' THEN
          RAISE EXCEPTION 'formula %: no numeric value given for %', p_formula, t.tok
            USING ERRCODE = 'invalid_parameter_value';
        END IF;
        v_sql := v_sql || ' (' || (p_values ->> t.tok) || ')::numeric';
      ELSE
        v_var := EXISTS (SELECT 1 FROM hr.formula_variables fv WHERE fv.variable_code = t.tok);
        IF v_var AND t.tok = 'BASIC' AND p_earning_basic THEN
          v_sql := v_sql || ' (t.vars ->> ''BASIC_EARN'')::numeric';
        ELSIF v_var THEN
          v_sql := v_sql || format(' (t.vars ->> %L)::numeric', t.tok);
        ELSE
          v_sql := v_sql || format(' coalesce((t.lines ->> %L)::numeric, 0)', t.tok);
        END IF;
      END IF;
    ELSE
      v_sql := v_sql || ' ' || t.tok;
    END IF;
  END LOOP;
  RETURN '(' || v_sql || ' )';
END
$$;

-- Evaluates a formula with the given values (money in poisha, other values as plain
-- numbers) in NUMERIC. Division by zero: 22012 'division by zero in formula <formula>'.
CREATE FUNCTION hr.eval_formula(p_formula text, p_values jsonb) RETURNS numeric
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_sql    text := hr.formula_sql(p_formula, 'literal', coalesce(p_values, '{}'::jsonb));
  v_result numeric;
BEGIN
  BEGIN
    EXECUTE 'SELECT ' || v_sql INTO v_result;
  EXCEPTION
    WHEN division_by_zero THEN
      RAISE EXCEPTION 'division by zero in formula %', p_formula
        USING ERRCODE = 'division_by_zero';
    WHEN datatype_mismatch OR undefined_function OR syntax_error THEN
      RAISE EXCEPTION 'invalid formula: % (it does not evaluate to a number)', p_formula
        USING ERRCODE = 'invalid_parameter_value';
  END;
  RETURN v_result;
END
$$;

-- Versions: needs edit on payroll_runs (approve when the version covers the period of a
-- run not yet finalised); validates the formula and records depends_on (component codes
-- other than variables, plus base_component_code); a dependency cycle or a dependency
-- whose processing_order is not lower is rejected.
CREATE FUNCTION hr.check_pay_component_version() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system boolean := current_user = 'rakub_owner';
  v_code   text;
  v_ids    text[];
  v_deps   text[] := '{}';
  v_id     text;
  v_cycle  boolean;
  v_order  smallint;
BEGIN
  IF NOT v_system THEN
    IF NOT hr.has_permission('payroll_runs', 'edit') THEN
      RAISE EXCEPTION 'Changing pay component versions needs edit on payroll_runs'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF NOT hr.has_permission('payroll_runs', 'approve')
       AND EXISTS (SELECT 1 FROM hr.pay_runs r JOIN hr.pay_calendars c ON c.id = r.calendar_id
                    WHERE r.status IN ('draft', 'calculated', 'approved')
                      AND daterange(c.period_start, c.period_end, '[]')
                          && daterange(NEW.effective_from, NEW.effective_to, '[)')) THEN
      RAISE EXCEPTION 'This version covers the period of a pay run that is not finalised; it needs approve on payroll_runs'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
  END IF;
  IF TG_OP = 'UPDATE' AND NEW.component_id IS DISTINCT FROM OLD.component_id THEN
    RAISE EXCEPTION 'The component of a version cannot change'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT component_code INTO v_code FROM hr.pay_components WHERE id = NEW.component_id;
  IF NEW.calc_type = 'formula' THEN
    v_ids := hr.validate_formula(NEW.formula);
    FOREACH v_id IN ARRAY v_ids LOOP
      IF NOT EXISTS (SELECT 1 FROM hr.formula_variables fv WHERE fv.variable_code = v_id) THEN
        v_deps := v_deps || v_id;
      END IF;
    END LOOP;
  ELSIF NEW.calc_type = 'percent_of' THEN
    IF NOT EXISTS (SELECT 1 FROM hr.pay_components pc WHERE pc.component_code = NEW.base_component_code) THEN
      RAISE EXCEPTION 'invalid formula: % (base component does not exist)', NEW.base_component_code
        USING ERRCODE = 'invalid_parameter_value';
    END IF;
    v_deps := ARRAY[NEW.base_component_code];
  END IF;

  IF v_code = ANY (v_deps) THEN
    RAISE EXCEPTION 'Component % depends on itself: dependency cycle', v_code
      USING ERRCODE = 'check_violation';
  END IF;

  -- Cycle: does any new dependency (transitively) depend on this component?
  IF cardinality(v_deps) > 0 THEN
    WITH RECURSIVE reach (code) AS (
      SELECT unnest(v_deps)
      UNION
      SELECT d.depends_on_code
        FROM reach r
        JOIN hr.pay_components c ON c.component_code = r.code
        JOIN hr.pay_component_dependencies d ON d.component_id = c.id
       WHERE c.id <> NEW.component_id
    )
    SELECT EXISTS (SELECT 1 FROM reach WHERE code = v_code) INTO v_cycle;
    IF v_cycle THEN
      RAISE EXCEPTION 'Component % would create a dependency cycle (through %)', v_code, array_to_string(v_deps, ', ')
        USING ERRCODE = 'check_violation';
    END IF;

    -- Each dependency must be processed earlier (its version valid on effective_from,
    -- otherwise its latest version).
    FOREACH v_id IN ARRAY v_deps LOOP
      SELECT v.processing_order INTO v_order
        FROM hr.pay_components c
        JOIN hr.pay_component_versions v ON v.component_id = c.id
       WHERE c.component_code = v_id
       ORDER BY (v.effective_from <= NEW.effective_from
                 AND (v.effective_to IS NULL OR NEW.effective_from < v.effective_to)) DESC,
                v.effective_from DESC
       LIMIT 1;
      IF v_order IS NOT NULL AND v_order >= NEW.processing_order THEN
        RAISE EXCEPTION 'Component % (order %) uses % whose processing_order is not lower (%)',
          v_code, NEW.processing_order, v_id, v_order
          USING ERRCODE = 'check_violation';
      END IF;
    END LOOP;
  END IF;

  NEW.depends_on := v_deps;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_pay_component_version BEFORE INSERT OR UPDATE ON hr.pay_component_versions
  FOR EACH ROW EXECUTE FUNCTION hr.check_pay_component_version();

-- =====================================================================================
-- D. Pay groups and assignments
-- =====================================================================================

CREATE TABLE hr.pay_groups (
  id         uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  group_code TEXT        NOT NULL UNIQUE,
  name_en    TEXT        NOT NULL,
  payroll_id uuid        NOT NULL REFERENCES hr.payrolls (id) ON DELETE RESTRICT,
  is_active  BOOLEAN     NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX pay_groups_payroll_id_idx ON hr.pay_groups (payroll_id);
SELECT hr.attach_standard_triggers('hr.pay_groups');

CREATE TABLE hr.pay_group_rules (
  id                uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  group_id          uuid        NOT NULL REFERENCES hr.pay_groups (id) ON DELETE RESTRICT,
  grade_from        SMALLINT    NULL CHECK (grade_from BETWEEN 1 AND 20),
  grade_to          SMALLINT    NULL CHECK (grade_to BETWEEN 1 AND 20),
  class_codes       TEXT[]      NULL,
  office_levels     TEXT[]      NULL,
  gender            TEXT        NULL CHECK (gender IN ('male', 'female', 'third_gender')),
  designation_codes TEXT[]      NULL,
  effective_from    DATE        NOT NULL,
  effective_to      DATE        NULL,
  created_at        timestamptz NOT NULL DEFAULT now(),
  updated_at        timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT pay_group_rules_grades_ck CHECK (grade_from IS NULL OR grade_to IS NULL OR grade_from <= grade_to),
  CONSTRAINT pay_group_rules_dates_ck  CHECK (effective_to IS NULL OR effective_to > effective_from)
);
CREATE INDEX pay_group_rules_group_id_idx ON hr.pay_group_rules (group_id);
SELECT hr.attach_standard_triggers('hr.pay_group_rules');

CREATE TABLE hr.pay_group_components (
  id                    uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  group_id              uuid        NOT NULL REFERENCES hr.pay_groups (id) ON DELETE RESTRICT,
  component_id          uuid        NOT NULL REFERENCES hr.pay_components (id) ON DELETE RESTRICT,
  override_fixed_poisha BIGINT      NULL CHECK (override_fixed_poisha >= 0),
  override_rate_bps     INTEGER     NULL CHECK (override_rate_bps >= 0),
  created_at            timestamptz NOT NULL DEFAULT now(),
  updated_at            timestamptz NOT NULL DEFAULT now(),
  -- Also serves the group_id foreign key.
  CONSTRAINT pay_group_components_group_component_uq UNIQUE (group_id, component_id)
);
CREATE INDEX pay_group_components_component_id_idx ON hr.pay_group_components (component_id);
SELECT hr.attach_standard_triggers('hr.pay_group_components');

CREATE TABLE hr.employee_pay_components (
  id                    uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id           uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  component_id          uuid        NOT NULL REFERENCES hr.pay_components (id) ON DELETE RESTRICT,
  override_fixed_poisha BIGINT      NULL CHECK (override_fixed_poisha >= 0),
  override_rate_bps     INTEGER     NULL CHECK (override_rate_bps >= 0),
  effective_from        DATE        NOT NULL,
  effective_to          DATE        NULL,
  reason                TEXT        NOT NULL,
  created_at            timestamptz NOT NULL DEFAULT now(),
  updated_at            timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT employee_pay_components_dates_ck CHECK (effective_to IS NULL OR effective_to > effective_from),
  -- Its gist index also serves the employee_id foreign key.
  CONSTRAINT employee_pay_components_no_overlap EXCLUDE USING gist
    (employee_id WITH =, component_id WITH =, daterange(effective_from, effective_to, '[)') WITH &&)
);
CREATE INDEX employee_pay_components_component_id_idx ON hr.employee_pay_components (component_id);
SELECT hr.attach_standard_triggers('hr.employee_pay_components');

-- Components of many employees on one date (set-based; used by the run calculation and
-- by hr.employee_components_on). The arrays describe each employee: payroll, grade,
-- class, office level, gender and designation code. Group components of every active
-- group of the employee's payroll with a rule valid on p_date whose set conditions all
-- match (source 'group'), plus the employee's own rows valid on p_date (source
-- 'employee'); only active components with a version valid on p_date; an employee
-- override wins over a group override. No access check (internal; no grant).
CREATE FUNCTION hr.resolve_pay_components(p_date date, p_employee_ids uuid[], p_payroll_ids uuid[],
                                          p_grades smallint[], p_classes text[], p_levels text[],
                                          p_genders text[], p_desigs text[])
RETURNS TABLE (employee_id uuid, component_id uuid, source text,
               override_fixed_poisha bigint, override_rate_bps integer)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  WITH e AS (
    SELECT * FROM unnest(p_employee_ids, p_payroll_ids, p_grades, p_classes, p_levels, p_genders, p_desigs)
             AS u (employee_id, payroll_id, grade_no, class_code, office_level, gender, desig_code)
  ),
  live AS (
    SELECT c.id
      FROM hr.pay_components c
     WHERE c.is_active
       AND EXISTS (SELECT 1 FROM hr.pay_component_versions v
                    WHERE v.component_id = c.id AND v.effective_from <= p_date
                      AND (v.effective_to IS NULL OR p_date < v.effective_to))
  ),
  grp AS (
    SELECT DISTINCT ON (e.employee_id, gc.component_id)
           e.employee_id, gc.component_id, gc.override_fixed_poisha, gc.override_rate_bps
      FROM e
      JOIN hr.pay_groups g ON g.payroll_id = e.payroll_id AND g.is_active
      JOIN hr.pay_group_components gc ON gc.group_id = g.id
      JOIN live l ON l.id = gc.component_id
     WHERE EXISTS (SELECT 1 FROM hr.pay_group_rules r
                    WHERE r.group_id = g.id
                      AND r.effective_from <= p_date AND (r.effective_to IS NULL OR p_date < r.effective_to)
                      AND (r.grade_from IS NULL OR e.grade_no >= r.grade_from)
                      AND (r.grade_to IS NULL OR e.grade_no <= r.grade_to)
                      AND (r.class_codes IS NULL OR e.class_code = ANY (r.class_codes))
                      AND (r.office_levels IS NULL OR e.office_level = ANY (r.office_levels))
                      AND (r.gender IS NULL OR e.gender = r.gender)
                      AND (r.designation_codes IS NULL OR e.desig_code = ANY (r.designation_codes)))
     ORDER BY e.employee_id, gc.component_id, g.group_code
  ),
  own AS (
    SELECT ep.employee_id, ep.component_id, ep.override_fixed_poisha, ep.override_rate_bps
      FROM hr.employee_pay_components ep
      JOIN e ON e.employee_id = ep.employee_id
      JOIN live l ON l.id = ep.component_id
     WHERE ep.effective_from <= p_date AND (ep.effective_to IS NULL OR p_date < ep.effective_to)
  )
  SELECT coalesce(o.employee_id, g.employee_id),
         coalesce(o.component_id, g.component_id),
         CASE WHEN o.component_id IS NOT NULL THEN 'employee' ELSE 'group' END,
         coalesce(o.override_fixed_poisha, g.override_fixed_poisha),
         coalesce(o.override_rate_bps, g.override_rate_bps)
    FROM grp g
    FULL JOIN own o ON o.employee_id = g.employee_id AND o.component_id = g.component_id
$$;

-- One employee's components on p_date, with source 'group' or 'employee'. The caller
-- must be the employee or have payroll_runs view with the employee's office in scope.
CREATE FUNCTION hr.employee_components_on(p_employee_id uuid, p_date date)
RETURNS TABLE (component_id uuid, source text, override_fixed_poisha bigint, override_rate_bps integer)
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_emp     hr.employees%ROWTYPE;
  v_payroll uuid;
  v_grade   smallint;
  v_class   text;
  v_level   text;
  v_desig   text;
BEGIN
  SELECT * INTO v_emp FROM hr.employees WHERE id = p_employee_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Employee % does not exist', p_employee_id
      USING ERRCODE = 'no_data_found';
  END IF;
  IF p_employee_id IS DISTINCT FROM hr.current_employee_id()
     AND NOT (hr.has_permission('payroll_runs', 'view')
              AND hr.can_see_office(coalesce(v_emp.current_office_id, v_emp.appointed_office_id))) THEN
    RAISE EXCEPTION 'Reading pay components needs payroll_runs view and the employee''s office in scope'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  v_payroll := hr.payroll_for(p_employee_id, p_date);
  SELECT g.grade_no INTO v_grade
    FROM hr.pay_fixations f JOIN hr.pay_grades g ON g.id = f.pay_grade_id
   WHERE f.employee_id = p_employee_id AND f.status = 'issued' AND f.effective_from <= p_date
     AND (f.effective_to IS NULL OR p_date < f.effective_to)
   LIMIT 1;
  SELECT c.class_code INTO v_class
    FROM hr.employee_class_history h JOIN hr.employee_classes c ON c.id = h.class_id
   WHERE h.employee_id = p_employee_id AND h.effective_from <= p_date
     AND (h.effective_to IS NULL OR p_date < h.effective_to)
   ORDER BY h.effective_from DESC LIMIT 1;
  SELECT o.office_level, d.desig_code INTO v_level, v_desig
    FROM hr.employee_postings p
    JOIN hr.offices o ON o.id = p.office_id
    JOIN hr.designations d ON d.id = p.designation_id
   WHERE p.employee_id = p_employee_id AND p.effective_from <= p_date
     AND (p.effective_to IS NULL OR p_date < p.effective_to)
   ORDER BY p.effective_from DESC LIMIT 1;
  RETURN QUERY
    SELECT r.component_id, r.source, r.override_fixed_poisha, r.override_rate_bps
      FROM hr.resolve_pay_components(p_date, ARRAY[p_employee_id], ARRAY[v_payroll], ARRAY[v_grade],
                                     ARRAY[v_class], ARRAY[v_level], ARRAY[v_emp.gender], ARRAY[v_desig]) r;
END
$$;

-- Group overrides only where the component's current version allows them.
CREATE FUNCTION hr.check_pay_group_component() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_level text;
BEGIN
  IF NEW.override_fixed_poisha IS NOT NULL OR NEW.override_rate_bps IS NOT NULL THEN
    SELECT v.override_level INTO v_level
      FROM hr.pay_component_versions v
     WHERE v.component_id = NEW.component_id
     ORDER BY (v.effective_from <= current_date AND (v.effective_to IS NULL OR current_date < v.effective_to)) DESC,
              v.effective_from DESC
     LIMIT 1;
    IF v_level IS NULL OR v_level = 'none' THEN
      RAISE EXCEPTION 'A group override is not allowed: the component''s override_level is %', coalesce(v_level, 'none')
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_pay_group_component BEFORE INSERT OR UPDATE ON hr.pay_group_components
  FOR EACH ROW EXECUTE FUNCTION hr.check_pay_group_component();

-- Employee rows: allowed when the component's version on effective_from has
-- override_level 'employee', or when the component is in none of the employee's groups
-- on that date (an addition).
CREATE FUNCTION hr.check_employee_pay_component() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_level   text;
  v_emp     hr.employees%ROWTYPE;
  v_payroll uuid;
  v_grade   smallint;
  v_class   text;
  v_lvl     text;
  v_desig   text;
  v_in_grp  boolean;
BEGIN
  IF TG_OP = 'UPDATE' AND (NEW.employee_id IS DISTINCT FROM OLD.employee_id
                           OR NEW.component_id IS DISTINCT FROM OLD.component_id) THEN
    RAISE EXCEPTION 'The employee and component of an assignment cannot change'
      USING ERRCODE = 'check_violation';
  END IF;
  SELECT v.override_level INTO v_level
    FROM hr.pay_component_versions v
   WHERE v.component_id = NEW.component_id AND v.effective_from <= NEW.effective_from
     AND (v.effective_to IS NULL OR NEW.effective_from < v.effective_to);
  IF v_level IS NULL THEN
    RAISE EXCEPTION 'The component has no version valid on %', NEW.effective_from
      USING ERRCODE = 'check_violation';
  END IF;
  IF v_level = 'employee' THEN
    RETURN NEW;
  END IF;
  SELECT * INTO v_emp FROM hr.employees WHERE id = NEW.employee_id;
  BEGIN
    v_payroll := hr.payroll_for(NEW.employee_id, NEW.effective_from);
  EXCEPTION WHEN cardinality_violation THEN
    v_payroll := NULL;
  END;
  SELECT g.grade_no INTO v_grade
    FROM hr.pay_fixations f JOIN hr.pay_grades g ON g.id = f.pay_grade_id
   WHERE f.employee_id = NEW.employee_id AND f.status = 'issued' AND f.effective_from <= NEW.effective_from
     AND (f.effective_to IS NULL OR NEW.effective_from < f.effective_to)
   LIMIT 1;
  SELECT c.class_code INTO v_class
    FROM hr.employee_class_history h JOIN hr.employee_classes c ON c.id = h.class_id
   WHERE h.employee_id = NEW.employee_id AND h.effective_from <= NEW.effective_from
     AND (h.effective_to IS NULL OR NEW.effective_from < h.effective_to)
   ORDER BY h.effective_from DESC LIMIT 1;
  SELECT o.office_level, d.desig_code INTO v_lvl, v_desig
    FROM hr.employee_postings p
    JOIN hr.offices o ON o.id = p.office_id
    JOIN hr.designations d ON d.id = p.designation_id
   WHERE p.employee_id = NEW.employee_id AND p.effective_from <= NEW.effective_from
     AND (p.effective_to IS NULL OR NEW.effective_from < p.effective_to)
   ORDER BY p.effective_from DESC LIMIT 1;
  SELECT EXISTS (
    SELECT 1 FROM hr.resolve_pay_components(NEW.effective_from, ARRAY[NEW.employee_id], ARRAY[v_payroll],
                                            ARRAY[v_grade], ARRAY[v_class], ARRAY[v_lvl], ARRAY[v_emp.gender],
                                            ARRAY[v_desig]) r
     WHERE r.component_id = NEW.component_id AND r.source = 'group') INTO v_in_grp;
  IF v_in_grp THEN
    RAISE EXCEPTION 'An employee row for this component is not allowed: it is in the employee''s pay group and its override_level is %',
      v_level
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_employee_pay_component BEFORE INSERT OR UPDATE ON hr.employee_pay_components
  FOR EACH ROW EXECUTE FUNCTION hr.check_employee_pay_component();

-- =====================================================================================
-- E. Cycles, calendars and runs
-- =====================================================================================

CREATE TABLE hr.pay_cycles (
  id         uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  cycle_code TEXT        NOT NULL UNIQUE,
  cycle_kind TEXT        NOT NULL CHECK (cycle_kind IN ('normal', 'off_cycle', 'bonus')),
  name_en    TEXT        NOT NULL,
  is_active  BOOLEAN     NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
SELECT hr.attach_standard_triggers('hr.pay_cycles');

CREATE TABLE hr.pay_calendars (
  id           uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  cycle_id     uuid        NOT NULL REFERENCES hr.pay_cycles (id) ON DELETE RESTRICT,
  period_key   TEXT        NOT NULL,
  period_start DATE        NOT NULL,
  period_end   DATE        NOT NULL,
  pay_date     DATE        NOT NULL,
  is_closed    BOOLEAN     NOT NULL DEFAULT false,
  created_at   timestamptz NOT NULL DEFAULT now(),
  updated_at   timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT pay_calendars_dates_ck CHECK (period_end >= period_start),
  -- Also serves the cycle_id foreign key.
  CONSTRAINT pay_calendars_cycle_period_uq UNIQUE (cycle_id, period_key)
);
SELECT hr.attach_standard_triggers('hr.pay_calendars');

-- Normal-cycle periods of one cycle never overlap; a closed calendar never reopens.
CREATE FUNCTION hr.check_pay_calendar() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
BEGIN
  IF TG_OP = 'UPDATE' AND OLD.is_closed AND NOT NEW.is_closed THEN
    RAISE EXCEPTION 'Calendar % is closed; it cannot reopen', OLD.period_key
      USING ERRCODE = 'check_violation';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('pay_calendar:' || NEW.cycle_id, 0));
  IF EXISTS (SELECT 1 FROM hr.pay_cycles cy WHERE cy.id = NEW.cycle_id AND cy.cycle_kind = 'normal')
     AND EXISTS (SELECT 1 FROM hr.pay_calendars c
                  WHERE c.cycle_id = NEW.cycle_id AND c.id <> NEW.id
                    AND daterange(c.period_start, c.period_end, '[]') && daterange(NEW.period_start, NEW.period_end, '[]')) THEN
    RAISE EXCEPTION 'Calendar % overlaps another period of the same normal cycle', NEW.period_key
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_pay_calendar BEFORE INSERT OR UPDATE ON hr.pay_calendars
  FOR EACH ROW EXECUTE FUNCTION hr.check_pay_calendar();

CREATE TABLE hr.pay_runs (
  id              uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  run_no          TEXT        NOT NULL UNIQUE,
  payroll_id      uuid        NOT NULL REFERENCES hr.payrolls (id) ON DELETE RESTRICT,
  calendar_id     uuid        NOT NULL REFERENCES hr.pay_calendars (id) ON DELETE RESTRICT,
  office_scope_id uuid        NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  component_codes TEXT[]      NULL,
  status          TEXT        NOT NULL DEFAULT 'draft'
                    CHECK (status IN ('draft', 'calculated', 'approved', 'finalised', 'cancelled')),
  attempt_no      SMALLINT    NOT NULL DEFAULT 0 CHECK (attempt_no >= 0),
  created_by      uuid        NOT NULL DEFAULT hr.current_user_id()
                    REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  calculated_at   timestamptz NULL,
  approved_by     uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  approved_at     timestamptz NULL,
  finalised_by    uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  finalised_at    timestamptz NULL,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX pay_runs_payroll_calendar_idx  ON hr.pay_runs (payroll_id, calendar_id);
CREATE INDEX pay_runs_calendar_id_idx       ON hr.pay_runs (calendar_id);
CREATE INDEX pay_runs_office_scope_id_idx   ON hr.pay_runs (office_scope_id);
CREATE INDEX pay_runs_created_by_idx        ON hr.pay_runs (created_by);
CREATE INDEX pay_runs_approved_by_idx       ON hr.pay_runs (approved_by);
CREATE INDEX pay_runs_finalised_by_idx      ON hr.pay_runs (finalised_by);
SELECT hr.attach_standard_triggers('hr.pay_runs');

-- True when the run is finalised (SECURITY DEFINER: used by the result policies).
CREATE FUNCTION hr.pay_run_is_finalised(p_run_id uuid) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  SELECT EXISTS (SELECT 1 FROM hr.pay_runs r WHERE r.id = p_run_id AND r.status = 'finalised')
$$;

-- Runs. Insert: draft, attempt 0, created_by = current user, create or edit on
-- payroll_runs; run_no from the sequence when empty; no other non-cancelled run of the
-- same payroll and calendar may have an overlapping office scope (NULL = all offices).
-- Update: finalised and cancelled never change. Users may: calculated -> approved and
-- approved -> finalised (approve, not the creator), draft -> cancelled (edit). Every
-- other step (draft <-> calculated, approved -> draft) is taken by the system functions.
CREATE FUNCTION hr.check_pay_run() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system  boolean := current_user = 'rakub_owner';
  v_me      uuid    := hr.current_user_id();
  v_move    text;
  v_changed text[];
  v_other   text;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'draft' OR NEW.attempt_no <> 0 OR NEW.calculated_at IS NOT NULL
       OR NEW.approved_by IS NOT NULL OR NEW.approved_at IS NOT NULL
       OR NEW.finalised_by IS NOT NULL OR NEW.finalised_at IS NOT NULL THEN
      RAISE EXCEPTION 'A new pay run must start as draft, attempt 0, without results'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system THEN
      IF NEW.created_by IS DISTINCT FROM v_me THEN
        RAISE EXCEPTION 'created_by must be the current user'
          USING ERRCODE = 'check_violation';
      END IF;
      IF NOT (hr.has_permission('payroll_runs', 'create') OR hr.has_permission('payroll_runs', 'edit')) THEN
        RAISE EXCEPTION 'Creating a pay run needs create on payroll_runs'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
    END IF;
    IF nullif(btrim(NEW.run_no), '') IS NULL THEN
      NEW.run_no := hr.next_number('pay_run_no');
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended('pay_run:' || NEW.payroll_id || ':' || NEW.calendar_id, 0));
    SELECT r.run_no INTO v_other
      FROM hr.pay_runs r
     WHERE r.payroll_id = NEW.payroll_id AND r.calendar_id = NEW.calendar_id AND r.status <> 'cancelled'
       AND (r.office_scope_id IS NULL OR NEW.office_scope_id IS NULL
            OR r.office_scope_id = NEW.office_scope_id
            OR r.office_scope_id IN (SELECT hr.office_descendants(NEW.office_scope_id))
            OR NEW.office_scope_id IN (SELECT hr.office_descendants(r.office_scope_id)))
     LIMIT 1;
    IF v_other IS NOT NULL THEN
      RAISE EXCEPTION 'The office scope of this run would overlap run % of the same payroll and calendar', v_other
        USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
  END IF;

  IF OLD.status IN ('finalised', 'cancelled') THEN
    RAISE EXCEPTION 'Pay run % is %; it can no longer change', OLD.run_no, OLD.status
      USING ERRCODE = 'check_violation';
  END IF;
  IF NEW.run_no IS DISTINCT FROM OLD.run_no OR NEW.payroll_id IS DISTINCT FROM OLD.payroll_id
     OR NEW.calendar_id IS DISTINCT FROM OLD.calendar_id OR NEW.office_scope_id IS DISTINCT FROM OLD.office_scope_id
     OR NEW.component_codes IS DISTINCT FROM OLD.component_codes OR NEW.created_by IS DISTINCT FROM OLD.created_by THEN
    RAISE EXCEPTION 'The payroll, calendar, scope, components, number and creator of pay run % cannot change', OLD.run_no
      USING ERRCODE = 'check_violation';
  END IF;

  v_move := OLD.status || '>' || NEW.status;
  IF NEW.status = OLD.status THEN
    IF NOT v_system THEN
      RAISE EXCEPTION 'Pay run % changes only through its steps', OLD.run_no
        USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
  END IF;

  IF v_move IN ('draft>calculated', 'calculated>draft', 'approved>draft') THEN
    IF NOT v_system THEN
      RAISE EXCEPTION 'Pay run % is calculated with hr.calculate_pay_run and reset with hr.reset_pay_run', OLD.run_no
        USING ERRCODE = 'check_violation';
    END IF;
  ELSIF v_move IN ('calculated>approved', 'approved>finalised') THEN
    IF NOT v_system THEN
      IF NOT hr.has_permission('payroll_runs', 'approve') THEN
        RAISE EXCEPTION 'Approving or finalising a pay run needs approve on payroll_runs'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      IF v_me IS NOT DISTINCT FROM OLD.created_by THEN
        RAISE EXCEPTION 'The creator cannot approve or finalise their own pay run (%)', OLD.run_no
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
    IF NEW.status = 'approved' THEN
      NEW.approved_by := v_me;
      NEW.approved_at := now();
    ELSE
      NEW.finalised_by := v_me;
      NEW.finalised_at := now();
    END IF;
  ELSIF v_move = 'draft>cancelled' THEN
    IF NOT v_system AND NOT hr.has_permission('payroll_runs', 'edit') THEN
      RAISE EXCEPTION 'Cancelling a pay run needs edit on payroll_runs'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
  ELSE
    RAISE EXCEPTION 'A pay run cannot go from % to %', OLD.status, NEW.status
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_pay_run BEFORE INSERT OR UPDATE ON hr.pay_runs
  FOR EACH ROW EXECUTE FUNCTION hr.check_pay_run();

CREATE TABLE hr.pay_run_inputs (
  id            uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  run_id        uuid        NOT NULL REFERENCES hr.pay_runs (id) ON DELETE RESTRICT,
  employee_id   uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  component_id  uuid        NOT NULL REFERENCES hr.pay_components (id) ON DELETE RESTRICT,
  amount_poisha BIGINT      NOT NULL CHECK (amount_poisha >= 0),
  currency_code CHAR(3)     NOT NULL DEFAULT 'BDT',
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now(),
  -- Also serves the run_id foreign key.
  CONSTRAINT pay_run_inputs_run_employee_component_uq UNIQUE (run_id, employee_id, component_id)
);
CREATE INDEX pay_run_inputs_employee_id_idx  ON hr.pay_run_inputs (employee_id);
CREATE INDEX pay_run_inputs_component_id_idx ON hr.pay_run_inputs (component_id);
SELECT hr.attach_standard_triggers('hr.pay_run_inputs');

-- Inputs only for 'input' components, only while the run is draft or calculated.
CREATE FUNCTION hr.check_pay_run_input() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_status text;
BEGIN
  IF TG_OP = 'UPDATE' AND (NEW.run_id IS DISTINCT FROM OLD.run_id OR NEW.employee_id IS DISTINCT FROM OLD.employee_id
                           OR NEW.component_id IS DISTINCT FROM OLD.component_id) THEN
    RAISE EXCEPTION 'Only the amount of a run input can change'
      USING ERRCODE = 'check_violation';
  END IF;
  SELECT status INTO v_status FROM hr.pay_runs WHERE id = NEW.run_id;
  IF v_status NOT IN ('draft', 'calculated') THEN
    RAISE EXCEPTION 'Inputs can change only while the run is draft or calculated (it is %)', v_status
      USING ERRCODE = 'check_violation';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.pay_component_versions v WHERE v.component_id = NEW.component_id
                                                              AND v.calc_type = 'input') THEN
    RAISE EXCEPTION 'Component % is not an input component', NEW.component_id
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_pay_run_input BEFORE INSERT OR UPDATE ON hr.pay_run_inputs
  FOR EACH ROW EXECUTE FUNCTION hr.check_pay_run_input();

-- =====================================================================================
-- F. Results
-- =====================================================================================

CREATE TABLE hr.pay_run_employees (
  id                uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  run_id            uuid        NOT NULL REFERENCES hr.pay_runs (id) ON DELETE RESTRICT,
  employee_id       uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  office_id         uuid        NOT NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  designation_id    uuid        NOT NULL REFERENCES hr.designations (id) ON DELETE RESTRICT,
  grade_no          SMALLINT    NULL,
  basic_poisha      BIGINT      NOT NULL DEFAULT 0,
  paid_days_x100    INTEGER     NOT NULL DEFAULT 0,
  days_in_period    SMALLINT    NOT NULL,
  held              BOOLEAN     NOT NULL DEFAULT false,
  hold_reason       TEXT        NULL,
  gross_poisha      BIGINT      NOT NULL DEFAULT 0,
  deductions_poisha BIGINT      NOT NULL DEFAULT 0,
  net_poisha        BIGINT      NOT NULL DEFAULT 0,
  employer_poisha   BIGINT      NOT NULL DEFAULT 0,
  bank_last4        CHAR(4)     NULL,
  currency_code     CHAR(3)     NOT NULL DEFAULT 'BDT',
  created_at        timestamptz NOT NULL DEFAULT now(),
  updated_at        timestamptz NOT NULL DEFAULT now(),
  -- Also serves the run_id foreign key.
  CONSTRAINT pay_run_employees_run_employee_uq UNIQUE (run_id, employee_id),
  CONSTRAINT pay_run_employees_held_ck CHECK (NOT held OR hold_reason IS NOT NULL)
);
CREATE INDEX pay_run_employees_employee_id_idx    ON hr.pay_run_employees (employee_id);
CREATE INDEX pay_run_employees_office_id_idx      ON hr.pay_run_employees (office_id);
CREATE INDEX pay_run_employees_designation_id_idx ON hr.pay_run_employees (designation_id);
SELECT hr.attach_standard_triggers('hr.pay_run_employees');

-- High volume: updated_at trigger only, no audit trigger (the runs are audited).
CREATE TABLE hr.pay_run_lines (
  id                   uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  run_employee_id      uuid        NOT NULL REFERENCES hr.pay_run_employees (id) ON DELETE RESTRICT,
  component_id         uuid        NOT NULL REFERENCES hr.pay_components (id) ON DELETE RESTRICT,
  component_version_id uuid        NULL REFERENCES hr.pay_component_versions (id) ON DELETE RESTRICT,
  amount_poisha        BIGINT      NOT NULL CHECK (amount_poisha >= 0),
  calc_note            TEXT        NULL,
  source_ref           TEXT        NULL,
  currency_code        CHAR(3)     NOT NULL DEFAULT 'BDT',
  created_at           timestamptz NOT NULL DEFAULT now(),
  updated_at           timestamptz NOT NULL DEFAULT now(),
  -- Also serves the run_employee_id foreign key.
  CONSTRAINT pay_run_lines_employee_component_uq UNIQUE (run_employee_id, component_id)
);
CREATE INDEX pay_run_lines_component_id_idx         ON hr.pay_run_lines (component_id);
CREATE INDEX pay_run_lines_component_version_id_idx ON hr.pay_run_lines (component_version_id);
CREATE TRIGGER trg_set_updated_at BEFORE UPDATE ON hr.pay_run_lines
  FOR EACH ROW EXECUTE FUNCTION hr.set_updated_at();

-- Results of a finalised run never change (also for the system).
CREATE FUNCTION hr.check_pay_run_result() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_run uuid;
BEGIN
  IF TG_TABLE_NAME = 'pay_run_employees' THEN
    v_run := CASE WHEN TG_OP = 'DELETE' THEN OLD.run_id ELSE NEW.run_id END;
  ELSE
    SELECT re.run_id INTO v_run FROM hr.pay_run_employees re
     WHERE re.id = CASE WHEN TG_OP = 'DELETE' THEN OLD.run_employee_id ELSE NEW.run_employee_id END;
  END IF;
  IF hr.pay_run_is_finalised(v_run) THEN
    RAISE EXCEPTION 'Results of a finalised pay run cannot change'
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END
$$;

CREATE TRIGGER trg_20_pay_run_employee_result BEFORE INSERT OR UPDATE OR DELETE ON hr.pay_run_employees
  FOR EACH ROW EXECUTE FUNCTION hr.check_pay_run_result();
CREATE TRIGGER trg_20_pay_run_line_result BEFORE INSERT OR UPDATE OR DELETE ON hr.pay_run_lines
  FOR EACH ROW EXECUTE FUNCTION hr.check_pay_run_result();

-- =====================================================================================
-- G. Receivables and payables
-- =====================================================================================

CREATE TABLE hr.employee_receivables (
  id                 uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id        uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  receivable_kind    TEXT        NOT NULL
                       CHECK (receivable_kind IN ('advance_salary', 'advance_ta', 'advance_misc',
                                                  'audit_objection_claim', 'disciplinary_claim', 'income_tax_claim')),
  amount_poisha      BIGINT      NOT NULL CHECK (amount_poisha > 0),
  recovered_poisha   BIGINT      NOT NULL DEFAULT 0 CHECK (recovered_poisha >= 0),
  installment_poisha BIGINT      NOT NULL CHECK (installment_poisha > 0),
  start_month        DATE        NOT NULL,
  source_ref         TEXT        NULL,
  reason             TEXT        NOT NULL,
  status             TEXT        NOT NULL DEFAULT 'draft'
                       CHECK (status IN ('draft', 'approved', 'recovered', 'cancelled')),
  created_by         uuid        NOT NULL DEFAULT hr.current_user_id()
                       REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  approved_by        uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  approved_at        timestamptz NULL,
  currency_code      CHAR(3)     NOT NULL DEFAULT 'BDT',
  created_at         timestamptz NOT NULL DEFAULT now(),
  updated_at         timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT employee_receivables_recovered_ck CHECK (recovered_poisha <= amount_poisha),
  CONSTRAINT employee_receivables_start_month_ck CHECK (start_month = date_trunc('month', start_month)::date)
);
CREATE INDEX employee_receivables_employee_id_idx ON hr.employee_receivables (employee_id, status);
CREATE INDEX employee_receivables_created_by_idx  ON hr.employee_receivables (created_by);
CREATE INDEX employee_receivables_approved_by_idx ON hr.employee_receivables (approved_by);
SELECT hr.attach_standard_triggers('hr.employee_receivables');

CREATE TABLE hr.employee_payables (
  id            uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id   uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  payable_kind  TEXT        NOT NULL
                  CHECK (payable_kind IN ('salary', 'ta_bill', 'misc', 'audit_objection_disposal', 'income_tax')),
  amount_poisha BIGINT      NOT NULL CHECK (amount_poisha > 0),
  pay_via       TEXT        NOT NULL CHECK (pay_via IN ('payroll', 'bank', 'cash')),
  source_ref    TEXT        NULL,
  reason        TEXT        NOT NULL,
  status        TEXT        NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'approved', 'paid', 'cancelled')),
  created_by    uuid        NOT NULL DEFAULT hr.current_user_id()
                  REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  approved_by   uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  approved_at   timestamptz NULL,
  paid_on       DATE        NULL,
  paid_run_id   uuid        NULL REFERENCES hr.pay_runs (id) ON DELETE RESTRICT,
  currency_code CHAR(3)     NOT NULL DEFAULT 'BDT',
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT employee_payables_paid_ck CHECK (status <> 'paid' OR paid_on IS NOT NULL)
);
CREATE INDEX employee_payables_employee_id_idx ON hr.employee_payables (employee_id, status);
CREATE INDEX employee_payables_created_by_idx  ON hr.employee_payables (created_by);
CREATE INDEX employee_payables_approved_by_idx ON hr.employee_payables (approved_by);
CREATE INDEX employee_payables_paid_run_id_idx ON hr.employee_payables (paid_run_id);
SELECT hr.attach_standard_triggers('hr.employee_payables');

-- Receivables and payables. Insert: draft, created_by = current user, create or edit on
-- payroll_runs. draft -> approved: approve, not the creator. draft / approved ->
-- cancelled: edit. Receivables: recovered_poisha and 'recovered' only by the system (a
-- finalised run). Payables: approved -> paid by the system (payroll), or by a user with
-- approve for pay_via bank or cash (paid_on required). Final rows never change.
CREATE FUNCTION hr.check_receivable_payable() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system boolean := current_user = 'rakub_owner';
  v_me     uuid    := hr.current_user_id();
  v_new    jsonb   := to_jsonb(NEW);
  v_old    jsonb;
  v_move   text;
  v_what   text    := CASE TG_TABLE_NAME WHEN 'employee_receivables' THEN 'receivable' ELSE 'payable' END;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'draft' OR NEW.approved_by IS NOT NULL OR NEW.approved_at IS NOT NULL
       OR (TG_TABLE_NAME = 'employee_receivables' AND (v_new ->> 'recovered_poisha')::bigint <> 0)
       OR (TG_TABLE_NAME = 'employee_payables' AND (v_new ->> 'paid_on' IS NOT NULL OR v_new ->> 'paid_run_id' IS NOT NULL)) THEN
      RAISE EXCEPTION 'A new % must start as draft without approval or settlement data', v_what
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system THEN
      IF NEW.created_by IS DISTINCT FROM v_me THEN
        RAISE EXCEPTION 'created_by must be the current user'
          USING ERRCODE = 'check_violation';
      END IF;
      IF NOT (hr.has_permission('payroll_runs', 'create') OR hr.has_permission('payroll_runs', 'edit')) THEN
        RAISE EXCEPTION 'Recording a % needs create on payroll_runs', v_what
          USING ERRCODE = 'insufficient_privilege';
      END IF;
    END IF;
    RETURN NEW;
  END IF;

  v_old := to_jsonb(OLD);
  IF OLD.status IN ('recovered', 'paid', 'cancelled') THEN
    RAISE EXCEPTION 'This % is %; it can no longer change', v_what, OLD.status
      USING ERRCODE = 'check_violation';
  END IF;
  IF NEW.created_by IS DISTINCT FROM OLD.created_by OR NEW.employee_id IS DISTINCT FROM OLD.employee_id THEN
    RAISE EXCEPTION 'The employee and creator of a % cannot change', v_what
      USING ERRCODE = 'check_violation';
  END IF;
  IF TG_TABLE_NAME = 'employee_receivables'
     AND (v_new -> 'recovered_poisha') IS DISTINCT FROM (v_old -> 'recovered_poisha') AND NOT v_system THEN
    RAISE EXCEPTION 'recovered_poisha is updated only by a finalised pay run'
      USING ERRCODE = 'check_violation';
  END IF;
  v_move := OLD.status || '>' || NEW.status;

  IF NEW.status = OLD.status THEN
    IF OLD.status = 'approved' AND NOT v_system THEN
      RAISE EXCEPTION 'An approved % changes only by its steps', v_what
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system AND NOT (hr.has_permission('payroll_runs', 'create') OR hr.has_permission('payroll_runs', 'edit')) THEN
      RAISE EXCEPTION 'Changing a draft % needs create or edit on payroll_runs', v_what
        USING ERRCODE = 'insufficient_privilege';
    END IF;
  ELSIF v_move = 'draft>approved' THEN
    IF NOT v_system THEN
      IF NOT hr.has_permission('payroll_runs', 'approve') THEN
        RAISE EXCEPTION 'Approving a % needs approve on payroll_runs', v_what
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      IF v_me IS NOT DISTINCT FROM OLD.created_by THEN
        RAISE EXCEPTION 'The creator cannot approve their own % (%)', v_what, OLD.id
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
    NEW.approved_by := v_me;
    NEW.approved_at := now();
  ELSIF v_move IN ('draft>cancelled', 'approved>cancelled') THEN
    IF NOT v_system AND NOT hr.has_permission('payroll_runs', 'edit') THEN
      RAISE EXCEPTION 'Cancelling a % needs edit on payroll_runs', v_what
        USING ERRCODE = 'insufficient_privilege';
    END IF;
  ELSIF v_move = 'approved>recovered' AND TG_TABLE_NAME = 'employee_receivables' THEN
    IF NOT v_system THEN
      RAISE EXCEPTION 'A receivable becomes recovered only through a finalised pay run'
        USING ERRCODE = 'check_violation';
    END IF;
  ELSIF v_move = 'approved>paid' AND TG_TABLE_NAME = 'employee_payables' THEN
    IF NOT v_system THEN
      IF v_new ->> 'pay_via' = 'payroll' THEN
        RAISE EXCEPTION 'A payable with pay_via payroll is paid only through a finalised pay run'
          USING ERRCODE = 'check_violation';
      END IF;
      IF NOT hr.has_permission('payroll_runs', 'approve') THEN
        RAISE EXCEPTION 'Marking a payable paid needs approve on payroll_runs'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
    END IF;
  ELSE
    RAISE EXCEPTION 'A % cannot go from % to %', v_what, OLD.status, NEW.status
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_employee_receivable BEFORE INSERT OR UPDATE ON hr.employee_receivables
  FOR EACH ROW EXECUTE FUNCTION hr.check_receivable_payable();
CREATE TRIGGER trg_20_employee_payable BEFORE INSERT OR UPDATE ON hr.employee_payables
  FOR EACH ROW EXECUTE FUNCTION hr.check_receivable_payable();

-- Rewards paid through payroll (a reward is never paid twice).
CREATE TABLE hr.reward_payments (
  id             uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  achievement_id uuid        NOT NULL UNIQUE REFERENCES hr.achievements (id) ON DELETE RESTRICT,
  run_id         uuid        NOT NULL REFERENCES hr.pay_runs (id) ON DELETE RESTRICT,
  paid_on        DATE        NOT NULL,
  amount_poisha  BIGINT      NOT NULL CHECK (amount_poisha > 0),
  currency_code  CHAR(3)     NOT NULL DEFAULT 'BDT',
  created_at     timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX reward_payments_run_id_idx ON hr.reward_payments (run_id);
SELECT hr.attach_standard_triggers('hr.reward_payments');

-- =====================================================================================
-- F. Calculation
-- =====================================================================================

-- The core of hr.calculate_pay_run (p_only_codes NULL: every component, new result
-- rows) and hr.recalculate_components (p_only_codes: those components and their
-- dependents, existing result rows). Returns the number of employees processed. No
-- access check (the callers check); no grant.
CREATE FUNCTION hr.pay_run_compute(p_run_id uuid, p_only_codes text[]) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_run    hr.pay_runs%ROWTYPE;
  v_cal    hr.pay_calendars%ROWTYPE;
  v_full   boolean := p_only_codes IS NULL;
  v_codes  text[];
  v_bad    record;
  v_n      integer;
  c        record;
  v_expr   text;
  v_month  integer;
BEGIN
  SELECT * INTO v_run FROM hr.pay_runs WHERE id = p_run_id;
  SELECT * INTO v_cal FROM hr.pay_calendars WHERE id = v_run.calendar_id;
  v_month := extract(month FROM v_cal.period_end)::integer;

  -- Temporary tables of an earlier call in the same transaction.
  IF to_regclass('pg_temp._pr') IS NOT NULL THEN DROP TABLE pg_temp._pr; END IF;
  IF to_regclass('pg_temp._pc') IS NOT NULL THEN DROP TABLE pg_temp._pc; END IF;
  IF to_regclass('pg_temp._res') IS NOT NULL THEN DROP TABLE pg_temp._res; END IF;

  -- Employees and their variables ----------------------------------------------------
  CREATE TEMP TABLE _pr ON COMMIT DROP AS
  WITH cand AS (
    SELECT e.id AS employee_id, e.employee_no, e.gender, e.joining_date, e.date_of_birth, e.prl_start_date,
           pst.office_id, pst.designation_id, d.desig_code, d.staff_category, o.office_level,
           cls.class_code
      FROM hr.employees e
      JOIN LATERAL (SELECT p.office_id, p.designation_id
                      FROM hr.employee_postings p
                     WHERE p.employee_id = e.id AND p.effective_from <= v_cal.period_end
                       AND (p.effective_to IS NULL OR p.effective_to > v_cal.period_start)
                     ORDER BY p.effective_from DESC LIMIT 1) pst ON true
      JOIN hr.designations d ON d.id = pst.designation_id
      JOIN hr.offices o      ON o.id = pst.office_id
      LEFT JOIN LATERAL (SELECT ec.class_code
                           FROM hr.employee_class_history h JOIN hr.employee_classes ec ON ec.id = h.class_id
                          WHERE h.employee_id = e.id AND h.effective_from <= v_cal.period_end
                            AND (h.effective_to IS NULL OR v_cal.period_end < h.effective_to)
                          ORDER BY h.effective_from DESC LIMIT 1) cls ON true
     WHERE (v_full OR e.id IN (SELECT re.employee_id FROM hr.pay_run_employees re WHERE re.run_id = p_run_id))
       AND (v_run.office_scope_id IS NULL OR pst.office_id IN (SELECT hr.office_descendants(v_run.office_scope_id)))
       AND EXISTS (SELECT 1 FROM hr.employee_status_history sh JOIN hr.employment_statuses st ON st.id = sh.status_id
                    WHERE sh.employee_id = e.id AND st.status_kind IN ('active', 'suspended', 'prl')
                      AND sh.effective_from <= v_cal.period_end
                      AND (sh.effective_to IS NULL OR sh.effective_to > v_cal.period_start))
  ),
  pm AS (
    SELECT cand.*,
           (SELECT array_agg(p.id) FROM hr.payrolls p
             WHERE p.is_active AND cand.staff_category = ANY (p.staff_categories)
               AND (p.class_codes IS NULL OR cand.class_code = ANY (p.class_codes))) AS payroll_ids
      FROM cand
  ),
  svc AS (
    SELECT pm.*,
           greatest(v_cal.period_start, pm.joining_date) AS service_from,
           least(v_cal.period_end,
                 coalesce((SELECT min(sh.effective_from) - 1
                             FROM hr.employee_status_history sh JOIN hr.employment_statuses st ON st.id = sh.status_id
                            WHERE sh.employee_id = pm.employee_id AND st.status_kind = 'separated'
                              AND sh.effective_from BETWEEN v_cal.period_start AND v_cal.period_end),
                          v_cal.period_end)) AS service_to,
           EXISTS (SELECT 1 FROM hr.employee_status_history sh JOIN hr.employment_statuses st ON st.id = sh.status_id
                    WHERE sh.employee_id = pm.employee_id AND st.status_kind = 'prl'
                      AND sh.effective_from <= v_cal.period_end
                      AND (sh.effective_to IS NULL OR sh.effective_to > v_cal.period_start)) AS on_prl
      FROM pm
     WHERE v_run.payroll_id = ANY (pm.payroll_ids)
  )
  SELECT CASE WHEN v_full THEN gen_random_uuid()
              ELSE (SELECT re.id FROM hr.pay_run_employees re WHERE re.run_id = p_run_id AND re.employee_id = s.employee_id)
         END AS re_id,
         s.employee_id, s.employee_no, s.office_id, s.designation_id, s.desig_code, s.office_level, s.class_code,
         s.gender, s.payroll_ids,
         fx.grade_no, fx.basic_poisha, fx.personal_pay_poisha,
         (v_cal.period_end - v_cal.period_start + 1)                     AS days_in_period,
         greatest(s.service_to - s.service_from + 1, 0)                   AS service_days,
         coalesce(ul.unpaid_days_x100, 0)                                 AS unpaid_x100,
         coalesce(ul.half_pay_days_x100, 0)                               AS half_x100,
         greatest(greatest(s.service_to - s.service_from + 1, 0) * 100
                  - coalesce(ul.unpaid_days_x100, 0) - coalesce(ul.half_pay_days_x100, 0) / 2, 0) AS paid_x100,
         coalesce(su.subsistence_bps, 10000)                              AS subsistence_bps,
         (su.subsistence_bps IS NOT NULL)                                 AS suspended,
         CASE WHEN s.on_prl OR s.prl_start_date <= v_cal.period_end THEN 0 ELSE coalesce(pf.rate_bps, 0) END AS pf_rate_bps,
         coalesce(ma.working_days, 0)                                     AS working_days,
         coalesce(ma.days_attended, 0)                                    AS attended_days,
         s.joining_date, s.date_of_birth,
         ba.account_last4                                                 AS bank_last4,
         '{}'::jsonb                                                      AS vars,
         '{}'::jsonb                                                      AS lines
    FROM svc s
    JOIN LATERAL (SELECT g.grade_no, f.basic_poisha, f.personal_pay_poisha
                    FROM hr.pay_fixations f JOIN hr.pay_grades g ON g.id = f.pay_grade_id
                   WHERE f.employee_id = s.employee_id AND f.status = 'issued'
                     AND f.effective_from <= CASE WHEN s.on_prl AND s.prl_start_date <= v_cal.period_end
                                                  THEN s.prl_start_date ELSE s.service_to END
                     AND (f.effective_to IS NULL
                          OR CASE WHEN s.on_prl AND s.prl_start_date <= v_cal.period_end
                                  THEN s.prl_start_date ELSE s.service_to END < f.effective_to)
                   ORDER BY f.effective_from DESC LIMIT 1) fx ON true
    LEFT JOIN hr.v_monthly_unpaid_leave ul
           ON ul.employee_id = s.employee_id
          AND ul.year = extract(year FROM v_cal.period_end)::integer
          AND ul.month = extract(month FROM v_cal.period_end)::integer
    LEFT JOIN LATERAL (SELECT x.subsistence_bps FROM hr.suspensions x
                        WHERE x.employee_id = s.employee_id AND x.status IN ('issued', 'revoked')
                          AND x.effective_from <= v_cal.period_end
                          AND (x.revoked_on IS NULL OR x.revoked_on > v_cal.period_end)
                        ORDER BY x.effective_from DESC LIMIT 1) su ON true
    LEFT JOIN LATERAL (SELECT r.rate_bps FROM hr.pf_accounts a JOIN hr.pf_contribution_rates r ON r.account_id = a.id
                        WHERE a.employee_id = s.employee_id AND a.status = 'active'
                          AND r.effective_from <= v_cal.period_end
                          AND (r.effective_to IS NULL OR v_cal.period_end < r.effective_to)
                        ORDER BY r.effective_from DESC LIMIT 1) pf ON true
    LEFT JOIN hr.v_monthly_attendance ma
           ON ma.employee_id = s.employee_id
          AND ma.year = extract(year FROM v_cal.period_end)::integer
          AND ma.month = extract(month FROM v_cal.period_end)::integer
    LEFT JOIN LATERAL (SELECT b.account_last4 FROM hr.employee_bank_accounts b
                        WHERE b.employee_id = s.employee_id AND b.effective_from <= v_cal.period_end
                          AND (b.effective_to IS NULL OR v_cal.period_end < b.effective_to)
                        LIMIT 1) ba ON true
   WHERE s.service_to >= s.service_from OR NOT v_full;

  -- An employee who matches more than one payroll stops the run.
  SELECT employee_no, cardinality(payroll_ids) AS n INTO v_bad FROM _pr WHERE cardinality(payroll_ids) > 1 LIMIT 1;
  IF FOUND THEN
    RAISE EXCEPTION 'employee matches % payrolls (employee %)', v_bad.n, v_bad.employee_no
      USING ERRCODE = 'cardinality_violation';
  END IF;

  UPDATE _pr SET vars = jsonb_build_object(
      'BASIC',           basic_poisha,
      'BASIC_EARN',      (basic_poisha::numeric * subsistence_bps / 10000),
      'PERSONAL_PAY',    personal_pay_poisha,
      'GRADE_NO',        coalesce(grade_no, 0),
      'DAYS_IN_PERIOD',  days_in_period,
      'PAID_DAYS',       paid_x100::numeric / 100,
      'LWP_DAYS',        unpaid_x100::numeric / 100,
      'HALF_PAY_DAYS',   half_x100::numeric / 100,
      'WORKING_DAYS',    working_days,
      'ATTENDED_DAYS',   attended_days,
      'SUBSISTENCE_BPS', subsistence_bps,
      'IS_SUSPENDED',    CASE WHEN suspended THEN 1 ELSE 0 END,
      'PF_RATE_BPS',     pf_rate_bps,
      'SERVICE_YEARS',   extract(year FROM age(v_cal.period_end, joining_date))::integer,
      'AGE_YEARS',       extract(year FROM age(v_cal.period_end, date_of_birth))::integer,
      'IS_FEMALE',       CASE WHEN gender = 'female' THEN 1 ELSE 0 END,
      'OFFICE_LEVEL_HO', CASE WHEN office_level = 'head_office' THEN 1 ELSE 0 END,
      'PERIOD_MONTH',    v_month);
  GET DIAGNOSTICS v_n = ROW_COUNT;

  -- Components per employee ----------------------------------------------------------
  CREATE TEMP TABLE _pc ON COMMIT DROP AS
  SELECT t.re_id, r.component_id, pc.component_code AS code, pc.component_kind AS kind,
         v.id AS version_id, v.calc_type, v.fixed_poisha, v.rate_bps, v.base_component_code, v.formula,
         v.processing_order, v.proration, v.rounding_mode, v.rounding_step_poisha, v.min_poisha, v.max_poisha,
         r.override_fixed_poisha AS ovr_fixed, r.override_rate_bps AS ovr_rate
    FROM _pr t
    JOIN hr.resolve_pay_components(v_cal.period_end,
                                   (SELECT array_agg(employee_id ORDER BY employee_id) FROM _pr),
                                   (SELECT array_agg(v_run.payroll_id) FROM _pr),
                                   (SELECT array_agg(grade_no ORDER BY employee_id) FROM _pr),
                                   (SELECT array_agg(class_code ORDER BY employee_id) FROM _pr),
                                   (SELECT array_agg(office_level ORDER BY employee_id) FROM _pr),
                                   (SELECT array_agg(gender ORDER BY employee_id) FROM _pr),
                                   (SELECT array_agg(desig_code ORDER BY employee_id) FROM _pr)) r
      ON r.employee_id = t.employee_id
    JOIN hr.pay_components pc ON pc.id = r.component_id
    JOIN hr.pay_component_versions v
      ON v.component_id = r.component_id AND v.effective_from <= v_cal.period_end
     AND (v.effective_to IS NULL OR v_cal.period_end < v.effective_to)
   WHERE (v.frequency = 'monthly' OR v_month = ANY (v.pay_months))
     AND (v_run.component_codes IS NULL OR pc.component_code = ANY (v_run.component_codes));

  -- Components to compute: all, or the given ones and every component that depends on
  -- them (transitively).
  IF v_full THEN
    v_codes := NULL;
  ELSE
    WITH RECURSIVE dep (code) AS (
      SELECT unnest(p_only_codes)
      UNION
      SELECT c2.component_code
        FROM dep
        JOIN hr.pay_component_dependencies d ON d.depends_on_code = dep.code
        JOIN hr.pay_components c2 ON c2.id = d.component_id
    )
    SELECT array_agg(code) INTO v_codes FROM dep;
    -- Lines not being recomputed are the inputs of those that are.
    UPDATE _pr t SET lines = coalesce((SELECT jsonb_object_agg(pc.component_code, l.amount_poisha)
                                         FROM hr.pay_run_lines l JOIN hr.pay_components pc ON pc.id = l.component_id
                                        WHERE l.run_employee_id = t.re_id AND NOT (pc.component_code = ANY (v_codes))),
                                       '{}'::jsonb);
  END IF;

  CREATE TEMP TABLE _res (re_id uuid, component_id uuid, version_id uuid, amount bigint, note text,
                          source_ref text) ON COMMIT DROP;

  FOR c IN SELECT DISTINCT component_id, code, kind, calc_type, formula, base_component_code, processing_order
             FROM _pc
            WHERE v_codes IS NULL OR code = ANY (v_codes)
            ORDER BY processing_order, code
  LOOP
    v_expr := CASE c.calc_type
      WHEN 'fixed'      THEN 'coalesce(pc.ovr_fixed, pc.fixed_poisha)::numeric'
      WHEN 'percent_of' THEN format('coalesce((t.lines ->> %L)::numeric, (t.vars ->> %L)::numeric, 0) '
                                    || '* coalesce(pc.ovr_rate, pc.rate_bps) / 10000::numeric',
                                    c.base_component_code, c.base_component_code)
      WHEN 'formula'    THEN hr.formula_sql(c.formula, 'rows', NULL, c.kind = 'earning')
      ELSE '(SELECT sum(i.amount_poisha) FROM hr.pay_run_inputs i
              WHERE i.run_id = $2 AND i.employee_id = t.employee_id AND i.component_id = pc.component_id)::numeric'
    END;
    BEGIN
      EXECUTE format(
        'INSERT INTO _res (re_id, component_id, version_id, amount, note)
         SELECT x.re_id, x.component_id, x.version_id,
                greatest(hr.round_to(
                  CASE WHEN x.min_poisha IS NOT NULL AND x.v < x.min_poisha THEN x.min_poisha
                       WHEN x.max_poisha IS NOT NULL AND x.v > x.max_poisha THEN x.max_poisha
                       ELSE x.v END,
                  x.rounding_step_poisha, x.rounding_mode), 0)::bigint,
                x.note
           FROM (SELECT t.re_id, pc.component_id, pc.version_id, pc.min_poisha, pc.max_poisha,
                        pc.rounding_step_poisha, pc.rounding_mode,
                        (%s) * CASE WHEN pc.calc_type = ''input'' OR pc.proration = ''none'' THEN 1::numeric
                                    WHEN pc.proration = ''calendar_days'' THEN t.service_days::numeric / t.days_in_period
                                    ELSE t.paid_x100::numeric / (t.days_in_period * 100) END AS v,
                        pc.calc_type || CASE WHEN pc.calc_type <> ''input'' AND pc.proration <> ''none''
                                             THEN '' prorated '' || pc.proration ELSE '''' END AS note
                   FROM _pr t
                   JOIN _pc pc ON pc.re_id = t.re_id AND pc.component_id = $1) x
          WHERE x.v IS NOT NULL AND $2::uuid IS NOT NULL', v_expr)
      USING c.component_id, p_run_id;
    EXCEPTION WHEN division_by_zero THEN
      RAISE EXCEPTION 'division by zero in formula % (component %)', c.formula, c.code
        USING ERRCODE = 'division_by_zero';
    END;
    UPDATE _pr t SET lines = t.lines || jsonb_build_object(c.code, r.amount)
      FROM _res r WHERE r.re_id = t.re_id AND r.component_id = c.component_id;
  END LOOP;

  -- System lines (full calculation only) -----------------------------------------------
  IF v_full THEN
    -- Loans: the installment, or the balance when smaller; one line per loan type.
    INSERT INTO _res (re_id, component_id, version_id, amount, note, source_ref)
    SELECT t.re_id, pc.id, NULL, sum(x.amt),
           'loan installment', string_agg('loan:' || x.loan_id || ':' || x.amt, ';' ORDER BY x.loan_id)
      FROM _pr t
      JOIN LATERAL (SELECT l.id AS loan_id, lt.loan_type_code,
                           least(l.installment_poisha, hr.loan_balance(l.id, v_cal.period_end)) AS amt
                      FROM hr.loans l JOIN hr.loan_types lt ON lt.id = l.loan_type_id
                     WHERE l.employee_id = t.employee_id AND l.status = 'disbursed'
                       AND l.first_installment_month <= v_cal.period_end) x ON x.amt > 0
      JOIN hr.pay_components pc ON pc.component_code = 'LOAN_' || upper(x.loan_type_code)
     WHERE v_run.component_codes IS NULL OR pc.component_code = ANY (v_run.component_codes)
     GROUP BY t.re_id, pc.id;
    SELECT 'LOAN_' || upper(lt.loan_type_code) AS code INTO v_bad
      FROM _pr t JOIN hr.loans l ON l.employee_id = t.employee_id AND l.status = 'disbursed'
      JOIN hr.loan_types lt ON lt.id = l.loan_type_id
     WHERE NOT EXISTS (SELECT 1 FROM hr.pay_components pc WHERE pc.component_code = 'LOAN_' || upper(lt.loan_type_code))
     LIMIT 1;
    IF FOUND THEN
      RAISE EXCEPTION 'Pay component % for loan installments does not exist; add it before running payroll', v_bad.code
        USING ERRCODE = 'check_violation';
    END IF;

    -- PF advance recovery: refundable advances disbursed before the period.
    INSERT INTO _res (re_id, component_id, version_id, amount, note, source_ref)
    SELECT t.re_id, pc.id, NULL, sum(x.amt), 'PF advance recovery',
           string_agg('pfadv:' || x.adv_id || ':' || x.amt, ';' ORDER BY x.adv_id)
      FROM _pr t
      JOIN LATERAL (SELECT a.id AS adv_id,
                           least(coalesce(a.installment_poisha, a.approved_poisha - a.recovered_poisha),
                                 a.approved_poisha - a.recovered_poisha) AS amt
                      FROM hr.pf_advances a JOIN hr.pf_accounts ac ON ac.id = a.account_id
                     WHERE ac.employee_id = t.employee_id AND a.status = 'disbursed'
                       AND a.advance_kind IN ('refundable', 'refundable_medical_house')
                       AND a.disbursed_on < v_cal.period_start) x ON x.amt > 0
      JOIN hr.pay_components pc ON pc.component_code = 'PF_ADV_REC'
     WHERE v_run.component_codes IS NULL OR 'PF_ADV_REC' = ANY (v_run.component_codes)
     GROUP BY t.re_id, pc.id;

    -- Receivable installments.
    INSERT INTO _res (re_id, component_id, version_id, amount, note, source_ref)
    SELECT t.re_id, pc.id, NULL, sum(x.amt), 'receivable installment',
           string_agg('recv:' || x.id || ':' || x.amt, ';' ORDER BY x.id)
      FROM _pr t
      JOIN LATERAL (SELECT r.id, r.receivable_kind, least(r.installment_poisha, r.amount_poisha - r.recovered_poisha) AS amt
                      FROM hr.employee_receivables r
                     WHERE r.employee_id = t.employee_id AND r.status = 'approved'
                       AND r.start_month <= v_cal.period_end) x ON x.amt > 0
      JOIN hr.pay_components pc ON pc.component_code = 'RECV_' || upper(x.receivable_kind)
     WHERE v_run.component_codes IS NULL OR pc.component_code = ANY (v_run.component_codes)
     GROUP BY t.re_id, pc.id;

    -- Payables paid through payroll.
    INSERT INTO _res (re_id, component_id, version_id, amount, note, source_ref)
    SELECT t.re_id, pc.id, NULL, sum(p.amount_poisha), 'payable',
           string_agg('payb:' || p.id || ':' || p.amount_poisha, ';' ORDER BY p.id)
      FROM _pr t
      JOIN hr.employee_payables p ON p.employee_id = t.employee_id AND p.status = 'approved' AND p.pay_via = 'payroll'
      JOIN hr.pay_components pc ON pc.component_code = 'PAYB_' || upper(p.payable_kind)
     WHERE v_run.component_codes IS NULL OR pc.component_code = ANY (v_run.component_codes)
     GROUP BY t.re_id, pc.id;

    -- Medical claims paid through payroll.
    INSERT INTO _res (re_id, component_id, version_id, amount, note, source_ref)
    SELECT t.re_id, pc.id, NULL, sum(m.passed_amount_poisha), 'medical claim',
           string_agg('claim:' || m.id || ':' || m.passed_amount_poisha, ';' ORDER BY m.id)
      FROM _pr t
      JOIN hr.medical_claims m ON m.employee_id = t.employee_id AND m.status = 'approved' AND m.paid_via = 'payroll'
                              AND m.passed_amount_poisha > 0
      JOIN hr.pay_components pc ON pc.component_code = 'MEDICAL_CLAIM'
     WHERE v_run.component_codes IS NULL OR 'MEDICAL_CLAIM' = ANY (v_run.component_codes)
     GROUP BY t.re_id, pc.id;

    -- Issued rewards with an amount not yet paid.
    INSERT INTO _res (re_id, component_id, version_id, amount, note, source_ref)
    SELECT t.re_id, pc.id, NULL, sum(a.reward_amount_poisha), 'reward',
           string_agg('reward:' || a.id || ':' || a.reward_amount_poisha, ';' ORDER BY a.id)
      FROM _pr t
      JOIN hr.achievements a ON a.employee_id = t.employee_id AND a.status = 'issued'
                            AND a.achievement_kind = 'reward' AND a.reward_amount_poisha IS NOT NULL
                            AND NOT EXISTS (SELECT 1 FROM hr.reward_payments rp WHERE rp.achievement_id = a.id)
      JOIN hr.pay_components pc ON pc.component_code = 'REWARD'
     WHERE v_run.component_codes IS NULL OR 'REWARD' = ANY (v_run.component_codes)
     GROUP BY t.re_id, pc.id;

    -- Write the results.
    INSERT INTO hr.pay_run_employees (id, run_id, employee_id, office_id, designation_id, grade_no, basic_poisha,
                                      paid_days_x100, days_in_period, bank_last4)
    SELECT t.re_id, p_run_id, t.employee_id, t.office_id, t.designation_id, t.grade_no, t.basic_poisha,
           t.paid_x100, t.days_in_period, t.bank_last4
      FROM _pr t;
    INSERT INTO hr.pay_run_lines (run_employee_id, component_id, component_version_id, amount_poisha, calc_note, source_ref)
    SELECT r.re_id, r.component_id, r.version_id, r.amount, r.note, r.source_ref FROM _res r;
  ELSE
    UPDATE hr.pay_run_lines l
       SET amount_poisha = r.amount, component_version_id = r.version_id, calc_note = r.note
      FROM _res r
     WHERE l.run_employee_id = r.re_id AND l.component_id = r.component_id
       AND (l.amount_poisha IS DISTINCT FROM r.amount OR l.component_version_id IS DISTINCT FROM r.version_id
            OR l.calc_note IS DISTINCT FROM r.note);
    INSERT INTO hr.pay_run_lines (run_employee_id, component_id, component_version_id, amount_poisha, calc_note)
    SELECT r.re_id, r.component_id, r.version_id, r.amount, r.note
      FROM _res r
     WHERE NOT EXISTS (SELECT 1 FROM hr.pay_run_lines l WHERE l.run_employee_id = r.re_id AND l.component_id = r.component_id);
    DELETE FROM hr.pay_run_lines l
     USING hr.pay_run_employees re, hr.pay_components pc
     WHERE re.id = l.run_employee_id AND re.run_id = p_run_id AND pc.id = l.component_id
       AND pc.component_code = ANY (v_codes) AND l.source_ref IS NULL
       AND NOT EXISTS (SELECT 1 FROM _res r WHERE r.re_id = l.run_employee_id AND r.component_id = l.component_id);
  END IF;

  -- Totals and holds.
  UPDATE hr.pay_run_employees re
     SET gross_poisha      = x.gross,
         deductions_poisha = x.ded,
         employer_poisha   = x.emp,
         net_poisha        = x.gross - x.ded,
         held              = (re.bank_last4 IS NULL OR x.gross - x.ded < 0),
         hold_reason       = nullif(concat_ws('; ',
                                      CASE WHEN re.bank_last4 IS NULL THEN 'no bank account' END,
                                      CASE WHEN x.gross - x.ded < 0 THEN 'negative net' END), '')
    FROM (SELECT re2.id,
                 coalesce(sum(l.amount_poisha) FILTER (WHERE pc.component_kind = 'earning'), 0)   AS gross,
                 coalesce(sum(l.amount_poisha) FILTER (WHERE pc.component_kind = 'deduction'), 0) AS ded,
                 coalesce(sum(l.amount_poisha) FILTER (WHERE pc.component_kind = 'employer'), 0)  AS emp
            FROM hr.pay_run_employees re2
            LEFT JOIN hr.pay_run_lines l ON l.run_employee_id = re2.id
            LEFT JOIN hr.pay_components pc ON pc.id = l.component_id
           WHERE re2.run_id = p_run_id
           GROUP BY re2.id) x
   WHERE re.id = x.id;

  RETURN v_n;
END
$$;

-- Calculates a draft run: needs edit on payroll_runs and the run's office scope (or all
-- offices) in the caller's scope. Returns the number of employees processed.
CREATE FUNCTION hr.calculate_pay_run(p_run_id uuid) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_run hr.pay_runs%ROWTYPE;
  v_n   integer;
BEGIN
  IF NOT hr.has_permission('payroll_runs', 'edit') THEN
    RAISE EXCEPTION 'Calculating a pay run needs edit on payroll_runs'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT * INTO v_run FROM hr.pay_runs WHERE id = p_run_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Pay run % does not exist', p_run_id
      USING ERRCODE = 'no_data_found';
  END IF;
  IF NOT (hr.has_all_offices() OR (v_run.office_scope_id IS NOT NULL AND hr.can_see_office(v_run.office_scope_id))) THEN
    RAISE EXCEPTION 'Calculating pay run % needs its office scope in yours', v_run.run_no
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF v_run.status <> 'draft' THEN
    RAISE EXCEPTION 'Pay run % is %; only a draft run is calculated (reset it first)', v_run.run_no, v_run.status
      USING ERRCODE = 'check_violation';
  END IF;
  v_n := hr.pay_run_compute(p_run_id, NULL);
  UPDATE hr.pay_runs SET status = 'calculated', calculated_at = now() WHERE id = p_run_id;
  RETURN v_n;
END
$$;

-- Recomputes the given components and their dependents for every employee of a draft or
-- calculated run, leaving all other lines untouched; then the totals. Same access as
-- hr.calculate_pay_run.
CREATE FUNCTION hr.recalculate_components(p_run_id uuid, p_component_codes text[]) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_run hr.pay_runs%ROWTYPE;
BEGIN
  IF NOT hr.has_permission('payroll_runs', 'edit') THEN
    RAISE EXCEPTION 'Recalculating a pay run needs edit on payroll_runs'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT * INTO v_run FROM hr.pay_runs WHERE id = p_run_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Pay run % does not exist', p_run_id
      USING ERRCODE = 'no_data_found';
  END IF;
  IF NOT (hr.has_all_offices() OR (v_run.office_scope_id IS NOT NULL AND hr.can_see_office(v_run.office_scope_id))) THEN
    RAISE EXCEPTION 'Recalculating pay run % needs its office scope in yours', v_run.run_no
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF v_run.status NOT IN ('draft', 'calculated') THEN
    RAISE EXCEPTION 'Pay run % is %; components are recalculated only in a draft or calculated run', v_run.run_no, v_run.status
      USING ERRCODE = 'check_violation';
  END IF;
  IF p_component_codes IS NULL OR cardinality(p_component_codes) = 0 THEN
    RAISE EXCEPTION 'recalculate_components needs at least one component code'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF v_run.status = 'draft' THEN
    RETURN 0;
  END IF;
  RETURN hr.pay_run_compute(p_run_id, p_component_codes);
END
$$;

-- Back to draft: deletes the run's result rows (the only DELETE in the engine), keeps
-- the inputs, attempt_no + 1. Only calculated or approved runs; same access as above.
CREATE FUNCTION hr.reset_pay_run(p_run_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_run hr.pay_runs%ROWTYPE;
BEGIN
  IF NOT hr.has_permission('payroll_runs', 'edit') THEN
    RAISE EXCEPTION 'Resetting a pay run needs edit on payroll_runs'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT * INTO v_run FROM hr.pay_runs WHERE id = p_run_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Pay run % does not exist', p_run_id
      USING ERRCODE = 'no_data_found';
  END IF;
  IF NOT (hr.has_all_offices() OR (v_run.office_scope_id IS NOT NULL AND hr.can_see_office(v_run.office_scope_id))) THEN
    RAISE EXCEPTION 'Resetting pay run % needs its office scope in yours', v_run.run_no
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF v_run.status NOT IN ('calculated', 'approved') THEN
    RAISE EXCEPTION 'Pay run % is %; only a calculated or approved run can be reset (a finalised run never changes)',
      v_run.run_no, v_run.status
      USING ERRCODE = 'check_violation';
  END IF;
  DELETE FROM hr.pay_run_lines l USING hr.pay_run_employees re
   WHERE re.id = l.run_employee_id AND re.run_id = p_run_id;
  DELETE FROM hr.pay_run_employees WHERE run_id = p_run_id;
  UPDATE hr.pay_runs
     SET status = 'draft', attempt_no = attempt_no + 1, calculated_at = NULL, approved_by = NULL, approved_at = NULL
   WHERE id = p_run_id;
END
$$;

-- =====================================================================================
-- H. Finalisation postings (approved -> finalised), for employees not held
-- =====================================================================================

CREATE FUNCTION hr.pay_run_finalise_effects() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_cal hr.pay_calendars%ROWTYPE;
  r     record;
BEGIN
  IF NOT (OLD.status = 'approved' AND NEW.status = 'finalised') THEN
    RETURN NULL;
  END IF;
  SELECT * INTO v_cal FROM hr.pay_calendars WHERE id = NEW.calendar_id;

  -- PF contributions.
  INSERT INTO hr.pf_ledger (account_id, entry_date, entry_kind, entry_side, amount_poisha, office_id, remarks)
  SELECT a.id, v_cal.period_end, 'contribution', 'credit', l.amount_poisha, re.office_id, 'Payroll ' || NEW.run_no
    FROM hr.pay_run_employees re
    JOIN hr.pay_run_lines l    ON l.run_employee_id = re.id AND l.amount_poisha > 0
    JOIN hr.pay_components pc  ON pc.id = l.component_id AND pc.component_code = 'PF_EMP'
    JOIN LATERAL (SELECT x.id FROM hr.pf_accounts x WHERE x.employee_id = re.employee_id AND x.status = 'active'
                   ORDER BY x.opened_on DESC LIMIT 1) a ON true
   WHERE re.run_id = NEW.id AND NOT re.held;

  -- Itemised system lines: kind:id:amount;...
  FOR r IN
    SELECT re.employee_id, re.office_id, split_part(item, ':', 1) AS kind,
           split_part(item, ':', 2)::uuid AS ref_id, split_part(item, ':', 3)::bigint AS amt
      FROM hr.pay_run_employees re
      JOIN hr.pay_run_lines l ON l.run_employee_id = re.id AND l.source_ref IS NOT NULL
     CROSS JOIN LATERAL regexp_split_to_table(l.source_ref, ';') AS item
     WHERE re.run_id = NEW.id AND NOT re.held
  LOOP
    IF r.amt <= 0 THEN
      CONTINUE;
    END IF;
    IF r.kind = 'loan' THEN
      INSERT INTO hr.loan_ledger (loan_id, entry_date, details, entry_kind, entry_side, amount_poisha, source, reference)
      VALUES (r.ref_id, v_cal.period_end, 'Repayment (payroll)', 'repayment', 'credit', r.amt, 'payroll', NEW.run_no);
    ELSIF r.kind = 'pfadv' THEN
      INSERT INTO hr.pf_ledger (account_id, entry_date, entry_kind, entry_side, amount_poisha, office_id, advance_id, remarks)
      SELECT a.account_id, v_cal.period_end, 'advance_recovery', 'credit', r.amt, r.office_id, a.id, 'Payroll ' || NEW.run_no
        FROM hr.pf_advances a WHERE a.id = r.ref_id;
      UPDATE hr.pf_advances SET recovered_poisha = recovered_poisha + r.amt WHERE id = r.ref_id;
    ELSIF r.kind = 'recv' THEN
      UPDATE hr.employee_receivables
         SET recovered_poisha = recovered_poisha + r.amt,
             status = CASE WHEN recovered_poisha + r.amt >= amount_poisha THEN 'recovered' ELSE status END
       WHERE id = r.ref_id;
    ELSIF r.kind = 'payb' THEN
      UPDATE hr.employee_payables SET status = 'paid', paid_on = v_cal.pay_date, paid_run_id = NEW.id
       WHERE id = r.ref_id;
    ELSIF r.kind = 'claim' THEN
      UPDATE hr.medical_claims SET status = 'paid', paid_via = 'payroll', paid_on = v_cal.pay_date, payment_ref = NEW.run_no
       WHERE id = r.ref_id;
    ELSIF r.kind = 'reward' THEN
      INSERT INTO hr.reward_payments (achievement_id, run_id, paid_on, amount_poisha)
      VALUES (r.ref_id, NEW.id, v_cal.pay_date, r.amt);
    END IF;
  END LOOP;

  -- Welfare contributions.
  INSERT INTO hr.welfare_fund_ledger (entry_date, entry_kind, entry_side, amount_poisha, remarks)
  SELECT v_cal.period_end, 'contribution', 'credit', l.amount_poisha,
         'Payroll ' || NEW.run_no || ' ' || e.employee_no
    FROM hr.pay_run_employees re
    JOIN hr.employees e       ON e.id = re.employee_id
    JOIN hr.pay_run_lines l   ON l.run_employee_id = re.id AND l.amount_poisha > 0
    JOIN hr.pay_components pc ON pc.id = l.component_id AND pc.component_code = 'WELFARE'
   WHERE re.run_id = NEW.id AND NOT re.held;

  -- The calendar closes when every run for it is finalised.
  UPDATE hr.pay_calendars c SET is_closed = true
   WHERE c.id = NEW.calendar_id AND NOT c.is_closed
     AND NOT EXISTS (SELECT 1 FROM hr.pay_runs x
                      WHERE x.calendar_id = c.id AND x.status NOT IN ('finalised', 'cancelled'));
  RETURN NULL;
END
$$;

CREATE TRIGGER trg_40_pay_run_finalise AFTER UPDATE ON hr.pay_runs
  FOR EACH ROW EXECUTE FUNCTION hr.pay_run_finalise_effects();

-- =====================================================================================
-- Step 16 claims: an approved claim may be marked for payment through payroll.
-- Same as in 017, except the same-status branch for an approved claim.
-- =====================================================================================

CREATE OR REPLACE FUNCTION hr.check_medical_claim() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system  boolean := current_user = 'rakub_owner';
  v_me      uuid    := hr.current_user_id();
  v_own     boolean;
  v_allowed text[];
  v_changed text[];
  v_amt     bigint;
  v_note    text;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'submitted'
       OR NEW.checked_by IS NOT NULL OR NEW.checked_at IS NOT NULL
       OR NEW.approved_by IS NOT NULL OR NEW.approved_at IS NOT NULL
       OR NEW.eligible_amount_poisha IS NOT NULL OR NEW.calc_note IS NOT NULL
       OR NEW.passed_amount_poisha IS NOT NULL OR NEW.deduction_reason IS NOT NULL
       OR NEW.reject_reason IS NOT NULL OR NEW.paid_on IS NOT NULL
       OR NEW.paid_via IS NOT NULL OR NEW.payment_ref IS NOT NULL THEN
      RAISE EXCEPTION 'A new medical claim must start as submitted without check, approval or payment data'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system THEN
      IF NEW.submitted_by IS DISTINCT FROM v_me THEN
        RAISE EXCEPTION 'submitted_by must be the current user'
          USING ERRCODE = 'check_violation';
      END IF;
      IF NEW.employee_id IS DISTINCT FROM hr.current_employee_id()
         AND NOT hr.has_permission('medical_claims', 'create') THEN
        RAISE EXCEPTION 'Submitting a medical claim for another employee needs create on medical_claims'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
    END IF;
    IF EXISTS (SELECT 1 FROM hr.medical_claim_types t
                WHERE t.id = NEW.claim_type_id AND t.needs_hospital)
       AND nullif(btrim(NEW.hospital_name), '') IS NULL THEN
      RAISE EXCEPTION 'This claim type needs a hospital: hospital_name is required'
        USING ERRCODE = 'check_violation';
    END IF;
    IF nullif(btrim(NEW.claim_no), '') IS NULL THEN
      NEW.claim_no := hr.next_number('medical_claim_no');
    END IF;
    NEW.fiscal_year := hr.fiscal_year_of(NEW.treatment_from);
    RETURN NEW;
  END IF;

  IF OLD.status IN ('rejected', 'paid', 'withdrawn') THEN
    RAISE EXCEPTION 'Medical claim % is %; it can no longer change', OLD.claim_no, OLD.status
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.status = OLD.status THEN
    v_allowed := CASE WHEN v_system AND OLD.status = 'submitted' THEN ARRAY['eligible_amount_poisha', 'calc_note']
                      WHEN OLD.status = 'approved' THEN ARRAY['paid_via']
                      ELSE ARRAY[]::text[] END;
  ELSIF (OLD.status || '>' || NEW.status) = 'submitted>checked' THEN
    v_allowed := ARRAY['status', 'checked_by', 'checked_at', 'eligible_amount_poisha', 'calc_note'];
  ELSIF (OLD.status || '>' || NEW.status) IN ('submitted>rejected', 'checked>rejected') THEN
    v_allowed := ARRAY['status', 'reject_reason'];
  ELSIF (OLD.status || '>' || NEW.status) = 'checked>approved' THEN
    v_allowed := ARRAY['status', 'approved_by', 'approved_at', 'passed_amount_poisha', 'deduction_reason'];
  ELSIF (OLD.status || '>' || NEW.status) = 'approved>paid' THEN
    v_allowed := ARRAY['status', 'paid_on', 'paid_via', 'payment_ref'];
  ELSIF (OLD.status || '>' || NEW.status) = 'submitted>withdrawn' THEN
    v_allowed := ARRAY['status'];
  ELSE
    RAISE EXCEPTION 'A medical claim cannot go from % to %', OLD.status, NEW.status
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT array_agg(n.key ORDER BY n.key) INTO v_changed
    FROM jsonb_each(to_jsonb(NEW)) AS n (key, value)
   WHERE (to_jsonb(OLD) -> n.key) IS DISTINCT FROM n.value
     AND n.key <> 'updated_at'
     AND n.key <> ALL (v_allowed);
  IF v_changed IS NOT NULL THEN
    RAISE EXCEPTION 'Medical claim % (% -> %): % cannot be changed',
      OLD.claim_no, OLD.status, NEW.status, array_to_string(v_changed, ', ')
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.status = OLD.status THEN
    -- Marking an approved claim for payment through payroll (or removing the mark).
    IF OLD.status = 'approved' AND NEW.paid_via IS DISTINCT FROM OLD.paid_via THEN
      IF NEW.paid_via IS NOT NULL AND NEW.paid_via <> 'payroll' THEN
        RAISE EXCEPTION 'An approved claim can only be marked for payment through payroll; record other payments as paid'
          USING ERRCODE = 'check_violation';
      END IF;
      IF NOT v_system AND NOT hr.has_permission('medical_claims', 'approve') THEN
        RAISE EXCEPTION 'Marking a medical claim for payroll payment needs approve on medical_claims'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
    END IF;
    RETURN NEW;
  END IF;

  IF NEW.status = 'checked' THEN
    IF NOT v_system THEN
      IF NOT hr.has_permission('medical_claims', 'edit') THEN
        RAISE EXCEPTION 'Checking a medical claim needs edit on medical_claims'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      IF v_me IS NOT DISTINCT FROM OLD.submitted_by THEN
        RAISE EXCEPTION 'The submitter cannot check their own medical claim (%)', OLD.claim_no
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
    SELECT m.eligible_poisha, m.calc_note INTO v_amt, v_note FROM hr.medical_claim_eligibility(OLD.id) m;
    NEW.eligible_amount_poisha := v_amt;
    NEW.calc_note  := v_note;
    NEW.checked_by := v_me;
    NEW.checked_at := now();

  ELSIF NEW.status = 'rejected' THEN
    IF NOT v_system THEN
      IF OLD.status = 'submitted' THEN
        IF NOT hr.has_permission('medical_claims', 'edit') THEN
          RAISE EXCEPTION 'Rejecting a submitted medical claim needs edit on medical_claims'
            USING ERRCODE = 'insufficient_privilege';
        END IF;
        IF v_me IS NOT DISTINCT FROM OLD.submitted_by THEN
          RAISE EXCEPTION 'The submitter cannot reject their own medical claim (%); withdraw it instead', OLD.claim_no
            USING ERRCODE = 'check_violation';
        END IF;
      ELSE
        IF NOT hr.has_permission('medical_claims', 'approve') THEN
          RAISE EXCEPTION 'Rejecting a checked medical claim needs approve on medical_claims'
            USING ERRCODE = 'insufficient_privilege';
        END IF;
        IF v_me IS NOT DISTINCT FROM OLD.submitted_by OR v_me IS NOT DISTINCT FROM OLD.checked_by THEN
          RAISE EXCEPTION 'The submitter or checker cannot reject a checked medical claim (%)', OLD.claim_no
            USING ERRCODE = 'check_violation';
        END IF;
      END IF;
    END IF;

  ELSIF NEW.status = 'approved' THEN
    IF NOT v_system THEN
      IF NOT hr.has_permission('medical_claims', 'approve') THEN
        RAISE EXCEPTION 'Approving a medical claim needs approve on medical_claims'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      IF v_me IS NOT DISTINCT FROM OLD.submitted_by OR v_me IS NOT DISTINCT FROM OLD.checked_by THEN
        RAISE EXCEPTION 'The submitter or checker cannot approve medical claim %; a third user must approve', OLD.claim_no
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
    NEW.passed_amount_poisha := coalesce(NEW.passed_amount_poisha, OLD.eligible_amount_poisha);
    NEW.approved_by := v_me;
    NEW.approved_at := now();

  ELSIF NEW.status = 'paid' THEN
    IF NOT v_system AND NOT hr.has_permission('medical_claims', 'approve') THEN
      RAISE EXCEPTION 'Recording payment of a medical claim needs approve on medical_claims'
        USING ERRCODE = 'insufficient_privilege';
    END IF;

  ELSIF NEW.status = 'withdrawn' THEN
    v_own := OLD.employee_id IS NOT DISTINCT FROM hr.current_employee_id();
    IF NOT v_system AND NOT v_own AND v_me IS DISTINCT FROM OLD.submitted_by THEN
      RAISE EXCEPTION 'Only the employee or the submitter can withdraw medical claim %', OLD.claim_no
        USING ERRCODE = 'insufficient_privilege';
    END IF;
  END IF;
  RETURN NEW;
END
$$;

-- =====================================================================================
-- I. Views (security_invoker)
-- =====================================================================================

-- One row per payslip line, in payslip order, with the employee's totals.
CREATE VIEW hr.v_payslip WITH (security_invoker = true) AS
SELECT r.id                    AS run_id,
       r.run_no,
       c.period_key,
       c.period_start,
       c.period_end,
       c.pay_date,
       re.id                   AS run_employee_id,
       re.employee_id,
       e.employee_no,
       nm.name_en              AS employee_name_en,
       d.name_en               AS designation_name_en,
       o.name_en               AS office_name_en,
       re.bank_last4,
       re.held,
       re.hold_reason,
       pc.component_code,
       pc.name_en              AS component_name_en,
       pc.component_kind,
       pc.payslip_order,
       l.amount_poisha,
       'Tk ' || to_char(l.amount_poisha / 100, 'FM999,999,999,999,990')
         || CASE WHEN l.amount_poisha % 100 = 0 THEN ''
                 ELSE '.' || lpad((l.amount_poisha % 100)::text, 2, '0') END AS amount_taka,
       re.gross_poisha,
       re.deductions_poisha,
       re.net_poisha,
       'Tk ' || to_char(re.net_poisha / 100, 'FM999,999,999,999,990')
         || CASE WHEN re.net_poisha % 100 = 0 THEN ''
                 ELSE '.' || lpad((abs(re.net_poisha) % 100)::text, 2, '0') END AS net_taka
  FROM hr.pay_run_employees re
  JOIN hr.pay_runs r         ON r.id = re.run_id
  JOIN hr.pay_calendars c    ON c.id = r.calendar_id
  JOIN hr.pay_run_lines l    ON l.run_employee_id = re.id
  JOIN hr.pay_components pc  ON pc.id = l.component_id
  JOIN hr.employees e        ON e.id = re.employee_id
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = e.id
        AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to)
  LEFT JOIN hr.designations d ON d.id = re.designation_id
  LEFT JOIN hr.offices o      ON o.id = re.office_id;

-- Per run: employees, held, totals and per-component totals.
CREATE VIEW hr.v_pay_run_summary WITH (security_invoker = true) AS
SELECT r.id                AS run_id,
       r.run_no,
       r.payroll_id,
       p.payroll_code,
       r.calendar_id,
       c.period_key,
       r.office_scope_id,
       r.status,
       r.attempt_no,
       coalesce(t.employees, 0)          AS employees,
       coalesce(t.held, 0)               AS held,
       coalesce(t.gross, 0)::bigint      AS gross_poisha,
       coalesce(t.deductions, 0)::bigint AS deductions_poisha,
       coalesce(t.net, 0)::bigint        AS net_poisha,
       coalesce(t.employer, 0)::bigint   AS employer_poisha,
       coalesce(ct.totals, '{}'::jsonb)  AS component_totals
  FROM hr.pay_runs r
  JOIN hr.payrolls p      ON p.id = r.payroll_id
  JOIN hr.pay_calendars c ON c.id = r.calendar_id
  LEFT JOIN LATERAL (SELECT count(*)::integer AS employees, count(*) FILTER (WHERE re.held)::integer AS held,
                            sum(re.gross_poisha) AS gross, sum(re.deductions_poisha) AS deductions,
                            sum(re.net_poisha) AS net, sum(re.employer_poisha) AS employer
                       FROM hr.pay_run_employees re WHERE re.run_id = r.id) t ON true
  LEFT JOIN LATERAL (SELECT jsonb_object_agg(x.component_code, x.total) AS totals
                       FROM (SELECT pc.component_code, sum(l.amount_poisha)::bigint AS total
                               FROM hr.pay_run_employees re
                               JOIN hr.pay_run_lines l ON l.run_employee_id = re.id
                               JOIN hr.pay_components pc ON pc.id = l.component_id
                              WHERE re.run_id = r.id
                              GROUP BY pc.component_code) x) ct ON true;

-- Exceptions: held employees, joiners and leavers in the period, and pay changes since
-- the previous finalised run of the same payroll.
CREATE VIEW hr.v_pay_run_exceptions WITH (security_invoker = true) AS
SELECT re.run_id, re.employee_id, e.employee_no, 'held'::text AS exception_kind, re.hold_reason AS detail
  FROM hr.pay_run_employees re JOIN hr.employees e ON e.id = re.employee_id
 WHERE re.held
UNION ALL
SELECT re.run_id, re.employee_id, e.employee_no, 'new_joiner', 'Joined on ' || e.joining_date
  FROM hr.pay_run_employees re
  JOIN hr.pay_runs r      ON r.id = re.run_id
  JOIN hr.pay_calendars c ON c.id = r.calendar_id
  JOIN hr.employees e     ON e.id = re.employee_id
 WHERE e.joining_date BETWEEN c.period_start AND c.period_end
UNION ALL
SELECT re.run_id, re.employee_id, e.employee_no, 'leaver', 'Separated from ' || sh.effective_from
  FROM hr.pay_run_employees re
  JOIN hr.pay_runs r      ON r.id = re.run_id
  JOIN hr.pay_calendars c ON c.id = r.calendar_id
  JOIN hr.employees e     ON e.id = re.employee_id
  JOIN hr.employee_status_history sh ON sh.employee_id = re.employee_id
  JOIN hr.employment_statuses st     ON st.id = sh.status_id AND st.status_kind = 'separated'
 WHERE sh.effective_from BETWEEN c.period_start AND c.period_end
UNION ALL
SELECT re.run_id, re.employee_id, e.employee_no, 'pay_change',
       'Basic ' || prev.basic_poisha || ' -> ' || re.basic_poisha
  FROM hr.pay_run_employees re
  JOIN hr.pay_runs r      ON r.id = re.run_id
  JOIN hr.pay_calendars c ON c.id = r.calendar_id
  JOIN hr.employees e     ON e.id = re.employee_id
  JOIN LATERAL (SELECT re2.basic_poisha
                  FROM hr.pay_run_employees re2
                  JOIN hr.pay_runs r2      ON r2.id = re2.run_id AND r2.status = 'finalised' AND r2.payroll_id = r.payroll_id
                  JOIN hr.pay_calendars c2 ON c2.id = r2.calendar_id AND c2.period_end < c.period_start
                 WHERE re2.employee_id = re.employee_id
                 ORDER BY c2.period_end DESC LIMIT 1) prev ON prev.basic_poisha <> re.basic_poisha;

-- Components with their version valid today (or the latest), formula and dependencies.
CREATE VIEW hr.v_pay_component_catalogue WITH (security_invoker = true) AS
SELECT pc.id AS component_id,
       pc.component_code,
       pc.name_en,
       pc.name_bn,
       pc.component_kind,
       pc.is_taxable,
       pc.payslip_order,
       pc.is_active,
       v.id AS version_id,
       v.effective_from,
       v.effective_to,
       v.calc_type,
       v.fixed_poisha,
       v.rate_bps,
       v.base_component_code,
       v.formula,
       v.processing_order,
       v.frequency,
       v.pay_months,
       v.rounding_mode,
       v.rounding_step_poisha,
       v.proration,
       v.override_level,
       v.min_poisha,
       v.max_poisha,
       v.depends_on
  FROM hr.pay_components pc
  LEFT JOIN LATERAL (SELECT x.* FROM hr.pay_component_versions x
                      WHERE x.component_id = pc.id
                      ORDER BY (x.effective_from <= current_date
                                AND (x.effective_to IS NULL OR current_date < x.effective_to)) DESC,
                               x.effective_from DESC
                      LIMIT 1) v ON true;

-- =====================================================================================
-- J. Row-level security
-- =====================================================================================

ALTER TABLE hr.payrolls                ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.payrolls                FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.pay_entities            ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.pay_entities            FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_pay_entities   ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_pay_entities   FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_bank_accounts  ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_bank_accounts  FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.formula_variables       ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.formula_variables       FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.pay_components          ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.pay_components          FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.pay_component_versions  ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.pay_component_versions  FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.pay_groups              ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.pay_groups              FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.pay_group_rules         ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.pay_group_rules         FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.pay_group_components    ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.pay_group_components    FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_pay_components ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_pay_components FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.pay_cycles              ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.pay_cycles              FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.pay_calendars           ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.pay_calendars           FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.pay_runs                ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.pay_runs                FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.pay_run_inputs          ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.pay_run_inputs          FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.pay_run_employees       ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.pay_run_employees       FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.pay_run_lines           ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.pay_run_lines           FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_receivables    ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_receivables    FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_payables       ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_payables       FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.reward_payments         ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.reward_payments         FORCE ROW LEVEL SECURITY;

CREATE POLICY owner_all ON hr.payrolls                FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.pay_entities            FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.employee_pay_entities   FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.employee_bank_accounts  FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.formula_variables       FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.pay_components          FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.pay_component_versions  FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.pay_groups              FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.pay_group_rules         FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.pay_group_components    FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.employee_pay_components FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.pay_cycles              FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.pay_calendars           FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.pay_runs                FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.pay_run_inputs          FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.pay_run_employees       FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.pay_run_lines           FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.employee_receivables    FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.employee_payables       FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.reward_payments         FOR ALL TO rakub_owner USING (true) WITH CHECK (true);

-- Definitions: payroll_runs view to read (components, payrolls, cycles and calendars
-- also for a user linked to an employee, so the own payslip shows their names); edit to
-- write (the version trigger also checks approve when a run period is covered).
CREATE POLICY payrolls_select ON hr.payrolls FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('payroll_runs', 'view')) OR (SELECT hr.current_employee_id()) IS NOT NULL);
CREATE POLICY payrolls_insert ON hr.payrolls FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('payroll_runs', 'edit')));
CREATE POLICY payrolls_update ON hr.payrolls FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('payroll_runs', 'edit'))) WITH CHECK ((SELECT hr.has_permission('payroll_runs', 'edit')));

CREATE POLICY pay_entities_select ON hr.pay_entities FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('payroll_runs', 'view')));
CREATE POLICY pay_entities_insert ON hr.pay_entities FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('payroll_runs', 'edit')));
CREATE POLICY pay_entities_update ON hr.pay_entities FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('payroll_runs', 'edit'))) WITH CHECK ((SELECT hr.has_permission('payroll_runs', 'edit')));

CREATE POLICY formula_variables_select ON hr.formula_variables FOR SELECT TO rakub_app, rakub_report USING (true);

CREATE POLICY pay_components_select ON hr.pay_components FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('payroll_runs', 'view')) OR (SELECT hr.current_employee_id()) IS NOT NULL);
CREATE POLICY pay_components_insert ON hr.pay_components FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('payroll_runs', 'edit')));
CREATE POLICY pay_components_update ON hr.pay_components FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('payroll_runs', 'edit'))) WITH CHECK ((SELECT hr.has_permission('payroll_runs', 'edit')));

CREATE POLICY pay_component_versions_select ON hr.pay_component_versions FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('payroll_runs', 'view')));
CREATE POLICY pay_component_versions_insert ON hr.pay_component_versions FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('payroll_runs', 'edit')));
CREATE POLICY pay_component_versions_update ON hr.pay_component_versions FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('payroll_runs', 'edit'))) WITH CHECK ((SELECT hr.has_permission('payroll_runs', 'edit')));

CREATE POLICY pay_groups_select ON hr.pay_groups FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('payroll_runs', 'view')));
CREATE POLICY pay_groups_insert ON hr.pay_groups FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('payroll_runs', 'edit')));
CREATE POLICY pay_groups_update ON hr.pay_groups FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('payroll_runs', 'edit'))) WITH CHECK ((SELECT hr.has_permission('payroll_runs', 'edit')));

CREATE POLICY pay_group_rules_select ON hr.pay_group_rules FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('payroll_runs', 'view')));
CREATE POLICY pay_group_rules_insert ON hr.pay_group_rules FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('payroll_runs', 'edit')));
CREATE POLICY pay_group_rules_update ON hr.pay_group_rules FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('payroll_runs', 'edit'))) WITH CHECK ((SELECT hr.has_permission('payroll_runs', 'edit')));

CREATE POLICY pay_group_components_select ON hr.pay_group_components FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('payroll_runs', 'view')));
CREATE POLICY pay_group_components_insert ON hr.pay_group_components FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('payroll_runs', 'edit')));
CREATE POLICY pay_group_components_update ON hr.pay_group_components FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('payroll_runs', 'edit'))) WITH CHECK ((SELECT hr.has_permission('payroll_runs', 'edit')));

CREATE POLICY pay_cycles_select ON hr.pay_cycles FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('payroll_runs', 'view')) OR (SELECT hr.current_employee_id()) IS NOT NULL);
CREATE POLICY pay_cycles_insert ON hr.pay_cycles FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('payroll_runs', 'edit')));
CREATE POLICY pay_cycles_update ON hr.pay_cycles FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('payroll_runs', 'edit'))) WITH CHECK ((SELECT hr.has_permission('payroll_runs', 'edit')));

CREATE POLICY pay_calendars_select ON hr.pay_calendars FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('payroll_runs', 'view')) OR (SELECT hr.current_employee_id()) IS NOT NULL);
CREATE POLICY pay_calendars_insert ON hr.pay_calendars FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('payroll_runs', 'edit')));
CREATE POLICY pay_calendars_update ON hr.pay_calendars FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('payroll_runs', 'edit'))) WITH CHECK ((SELECT hr.has_permission('payroll_runs', 'edit')));

-- Employee-level definitions: view (edit to write) with the employee visible.
CREATE POLICY employee_pay_entities_select ON hr.employee_pay_entities FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('payroll_runs', 'view')) AND hr.can_see_employee(employee_id));
CREATE POLICY employee_pay_entities_insert ON hr.employee_pay_entities FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('payroll_runs', 'edit')) AND hr.can_see_employee(employee_id));
CREATE POLICY employee_pay_entities_update ON hr.employee_pay_entities FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('payroll_runs', 'edit')) AND hr.can_see_employee(employee_id))
  WITH CHECK ((SELECT hr.has_permission('payroll_runs', 'edit')) AND hr.can_see_employee(employee_id));

CREATE POLICY employee_pay_components_select ON hr.employee_pay_components FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('payroll_runs', 'view')) AND hr.can_see_employee(employee_id));
CREATE POLICY employee_pay_components_insert ON hr.employee_pay_components FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('payroll_runs', 'edit')) AND hr.can_see_employee(employee_id));
CREATE POLICY employee_pay_components_update ON hr.employee_pay_components FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('payroll_runs', 'edit')) AND hr.can_see_employee(employee_id))
  WITH CHECK ((SELECT hr.has_permission('payroll_runs', 'edit')) AND hr.can_see_employee(employee_id));

-- Bank accounts: read with view and the employee visible, or own; written only by
-- hr.set_bank_account (no insert or update policy).
CREATE POLICY employee_bank_accounts_select ON hr.employee_bank_accounts FOR SELECT TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('payroll_runs', 'view')) AND hr.can_see_employee(employee_id))
         OR employee_id = (SELECT hr.current_employee_id()));

-- Runs: view with all offices or the run's scope office in scope, or (for an employee)
-- a finalised run that contains their own row.
CREATE POLICY pay_runs_select ON hr.pay_runs FOR SELECT TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('payroll_runs', 'view'))
          AND ((SELECT hr.has_all_offices())
               OR (office_scope_id IS NOT NULL AND hr.can_see_office(office_scope_id))
               OR EXISTS (SELECT 1 FROM hr.pay_run_employees re WHERE re.run_id = pay_runs.id)))
         OR (status = 'finalised' AND (SELECT hr.current_employee_id()) IS NOT NULL
             AND EXISTS (SELECT 1 FROM hr.pay_run_employees re
                          WHERE re.run_id = pay_runs.id AND re.employee_id = (SELECT hr.current_employee_id()))));
CREATE POLICY pay_runs_insert ON hr.pay_runs FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (((SELECT hr.has_permission('payroll_runs', 'create')) OR (SELECT hr.has_permission('payroll_runs', 'edit')))
              AND ((SELECT hr.has_all_offices()) OR (office_scope_id IS NOT NULL AND hr.can_see_office(office_scope_id))));
CREATE POLICY pay_runs_update ON hr.pay_runs FOR UPDATE TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('payroll_runs', 'edit')) OR (SELECT hr.has_permission('payroll_runs', 'approve')))
         AND ((SELECT hr.has_all_offices()) OR (office_scope_id IS NOT NULL AND hr.can_see_office(office_scope_id))))
  WITH CHECK (((SELECT hr.has_permission('payroll_runs', 'edit')) OR (SELECT hr.has_permission('payroll_runs', 'approve')))
              AND ((SELECT hr.has_all_offices()) OR (office_scope_id IS NOT NULL AND hr.can_see_office(office_scope_id))));

-- Inputs: view (edit to write) with the employee visible.
CREATE POLICY pay_run_inputs_select ON hr.pay_run_inputs FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('payroll_runs', 'view')) AND hr.can_see_employee(employee_id));
CREATE POLICY pay_run_inputs_insert ON hr.pay_run_inputs FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('payroll_runs', 'edit')) AND hr.can_see_employee(employee_id));
CREATE POLICY pay_run_inputs_update ON hr.pay_run_inputs FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('payroll_runs', 'edit')) AND hr.can_see_employee(employee_id))
  WITH CHECK ((SELECT hr.has_permission('payroll_runs', 'edit')) AND hr.can_see_employee(employee_id));

-- Results: read only. View with all offices or the run employee's office in scope, or
-- the employee's own rows once the run is finalised. No insert or update policy.
CREATE POLICY pay_run_employees_select ON hr.pay_run_employees FOR SELECT TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('payroll_runs', 'view'))
          AND ((SELECT hr.has_all_offices()) OR hr.can_see_office(office_id)))
         OR (employee_id = (SELECT hr.current_employee_id()) AND hr.pay_run_is_finalised(run_id)));
CREATE POLICY pay_run_lines_select ON hr.pay_run_lines FOR SELECT TO rakub_app, rakub_report
  USING (EXISTS (SELECT 1 FROM hr.pay_run_employees re WHERE re.id = pay_run_lines.run_employee_id));

-- Receivables and payables: view with the employee visible, or own; create or edit to
-- add; edit or approve to update (the trigger decides which step each may take).
CREATE POLICY employee_receivables_select ON hr.employee_receivables FOR SELECT TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('payroll_runs', 'view')) AND hr.can_see_employee(employee_id))
         OR employee_id = (SELECT hr.current_employee_id()));
CREATE POLICY employee_receivables_insert ON hr.employee_receivables FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (((SELECT hr.has_permission('payroll_runs', 'create')) OR (SELECT hr.has_permission('payroll_runs', 'edit')))
              AND hr.can_see_employee(employee_id));
CREATE POLICY employee_receivables_update ON hr.employee_receivables FOR UPDATE TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('payroll_runs', 'edit')) OR (SELECT hr.has_permission('payroll_runs', 'approve'))
          OR (SELECT hr.has_permission('payroll_runs', 'create')))
         AND hr.can_see_employee(employee_id))
  WITH CHECK (((SELECT hr.has_permission('payroll_runs', 'edit')) OR (SELECT hr.has_permission('payroll_runs', 'approve'))
               OR (SELECT hr.has_permission('payroll_runs', 'create')))
              AND hr.can_see_employee(employee_id));

CREATE POLICY employee_payables_select ON hr.employee_payables FOR SELECT TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('payroll_runs', 'view')) AND hr.can_see_employee(employee_id))
         OR employee_id = (SELECT hr.current_employee_id()));
CREATE POLICY employee_payables_insert ON hr.employee_payables FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (((SELECT hr.has_permission('payroll_runs', 'create')) OR (SELECT hr.has_permission('payroll_runs', 'edit')))
              AND hr.can_see_employee(employee_id));
CREATE POLICY employee_payables_update ON hr.employee_payables FOR UPDATE TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('payroll_runs', 'edit')) OR (SELECT hr.has_permission('payroll_runs', 'approve'))
          OR (SELECT hr.has_permission('payroll_runs', 'create')))
         AND hr.can_see_employee(employee_id))
  WITH CHECK (((SELECT hr.has_permission('payroll_runs', 'edit')) OR (SELECT hr.has_permission('payroll_runs', 'approve'))
               OR (SELECT hr.has_permission('payroll_runs', 'create')))
              AND hr.can_see_employee(employee_id));

-- Reward payments: payroll_runs or rewards view. Written only by the finalisation.
CREATE POLICY reward_payments_select ON hr.reward_payments FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('payroll_runs', 'view')) OR (SELECT hr.has_permission('rewards', 'view')));

-- =====================================================================================
-- Grants
-- =====================================================================================

-- Default privileges gave rakub_app INSERT and UPDATE on the views too; they are read-only.
REVOKE INSERT, UPDATE ON hr.pay_component_dependencies, hr.v_payslip, hr.v_pay_run_summary,
                         hr.v_pay_run_exceptions, hr.v_pay_component_catalogue FROM rakub_app;
GRANT SELECT ON hr.pay_component_dependencies, hr.v_payslip, hr.v_pay_run_summary,
                hr.v_pay_run_exceptions, hr.v_pay_component_catalogue TO rakub_app, rakub_report;
-- Results, reward payments and bank accounts keep the default grants but have no
-- insert or update policy for rakub_app: they are written only by the functions (an
-- UPDATE by the application changes no row; DELETE is not granted).

GRANT EXECUTE ON FUNCTION hr.round_to(numeric, numeric, text)                        TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.formula_round(numeric, numeric)                         TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.formula_floor(numeric, numeric)                         TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.formula_ceil(numeric, numeric)                          TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.formula_if(boolean, numeric, numeric)                   TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.formula_tokens(text)                                    TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.validate_formula(text)                                  TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.formula_sql(text, text, jsonb, boolean)                 TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.eval_formula(text, jsonb)                               TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.set_bank_account(uuid, text, text, text, text, date)    TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.payroll_for(uuid, date)                                 TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.resolve_pay_components(date, uuid[], uuid[], smallint[], text[], text[], text[], text[])
  TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.employee_components_on(uuid, date)                      TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.pay_run_is_finalised(uuid)                              TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.calculate_pay_run(uuid)                                 TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.recalculate_components(uuid, text[])                    TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.reset_pay_run(uuid)                                     TO rakub_app;
-- hr.pay_run_compute: no grant (called by the three functions above). Trigger and
-- effect functions: no grants.

SELECT hr.assert_rls_conventions();

COMMIT;
