-- 013_pay_fixation.sql  (specs/12_db_pay_fixation.md; numbered 013 because 012 is
-- 012_nominees)
-- Run as rakub_owner (via db/tools/migrate.ps1).
-- Pay fixation (M09): dated, approved pay history per employee (grade, step, basic and
-- personal pay); batches for annual increments and national pay scale changes; proposal
-- functions that create drafts; current pay on hr.employees; pay in the service book.
-- Parameters: db/seed/012_pay_parameters.sql.
--
-- History periods are '[)' (CLAUDE.md): when a newer fixation is issued, the previous
-- open issued row gets effective_to = new effective_from, so its last day is the day
-- before (the spec's "effective_from - 1" as an inclusive last day).
--
-- Actors are recognised by identity:
--   maker   - pay_fixation 'create' (insert) or 'create'/'edit'/'approve' (draft changes)
--             and the employee visible;
--   checker - pay_fixation 'approve', the employee visible, and not created_by;
--   system  - current_user = rakub_owner, i.e. inside the SECURITY DEFINER functions of
--             this migration (proposal functions, batch issue/cancel, closing the
--             previous row). Those functions check the caller's permission themselves.
-- Fixations in a batch are issued with their batch (system path only).
-- Trigger order on hr.pay_fixations (BEFORE triggers fire in name order):
--   trg_20_pay_fixation (rules and workflow, as the caller) -> trg_30_pay_fixation_close
--   (SECURITY DEFINER, closes the previous issued row on issue); AFTER:
--   trg_40_pay_fixation_current (refreshes the employee's current pay).
--
-- RLS recursion: pay_fixations -> hr.can_see_employee / hr.current_employee_id ->
-- employees and app_users. Batches and mappings policies call only hr.has_permission.
-- Nothing reads back into the pay tables.

BEGIN;

-- =====================================================================================
-- A. Batches
-- =====================================================================================

CREATE TABLE hr.pay_fixation_batches (
  id          uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  batch_code  TEXT        NOT NULL UNIQUE,
  batch_kind  TEXT        NOT NULL
                CHECK (batch_kind IN ('annual_increment', 'national_pay_scale', 'other')),
  run_date    DATE        NOT NULL,
  description TEXT        NULL,
  status      TEXT        NOT NULL DEFAULT 'draft'
                CHECK (status IN ('draft', 'issued', 'cancelled')),
  created_by  uuid        NOT NULL DEFAULT hr.current_user_id()
                REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  issued_by   uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  issued_at   timestamptz NULL,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX pay_fixation_batches_created_by_idx ON hr.pay_fixation_batches (created_by);
CREATE INDEX pay_fixation_batches_issued_by_idx  ON hr.pay_fixation_batches (issued_by);
SELECT hr.attach_standard_triggers('hr.pay_fixation_batches');

-- =====================================================================================
-- B. Fixations
-- =====================================================================================

CREATE TABLE hr.pay_fixations (
  id                        uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id               uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  batch_id                  uuid        NULL REFERENCES hr.pay_fixation_batches (id) ON DELETE RESTRICT,
  pay_grade_id              uuid        NOT NULL REFERENCES hr.pay_grades (id) ON DELETE RESTRICT,
  step_no                   SMALLINT    NOT NULL,
  basic_poisha              BIGINT      NOT NULL,
  personal_pay_poisha       BIGINT      NOT NULL DEFAULT 0 CHECK (personal_pay_poisha >= 0),
  currency_code             CHAR(3)     NOT NULL DEFAULT 'BDT',
  fixation_kind             TEXT        NOT NULL
                              CHECK (fixation_kind IN ('initial', 'annual_increment', 'promotion',
                                     'national_pay_scale', 'selection_grade', 'time_scale',
                                     'punishment_reduction', 'punishment_restoration',
                                     'correction', 'other')),
  source_promotion_order_id uuid        NULL REFERENCES hr.promotion_orders (id) ON DELETE RESTRICT,
  source_punishment_id      uuid        NULL REFERENCES hr.punishments (id) ON DELETE RESTRICT,
  source_appointment_id     uuid        NULL REFERENCES hr.appointments (id) ON DELETE RESTRICT,
  order_no                  TEXT        NULL,
  order_date                DATE        NULL,
  effective_from            DATE        NOT NULL,
  effective_to              DATE        NULL,
  remarks                   TEXT        NULL,
  status                    TEXT        NOT NULL DEFAULT 'draft'
                              CHECK (status IN ('draft', 'issued', 'cancelled')),
  created_by                uuid        NOT NULL DEFAULT hr.current_user_id()
                              REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  issued_by                 uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  issued_at                 timestamptz NULL,
  created_at                timestamptz NOT NULL DEFAULT now(),
  updated_at                timestamptz NOT NULL DEFAULT now(),
  -- Issued periods of one employee never overlap.
  CONSTRAINT pay_fixations_no_overlap EXCLUDE USING gist
    (employee_id WITH =, daterange(effective_from, effective_to, '[)') WITH &&)
    WHERE (status = 'issued')
);
-- Also serves the employee_id foreign key; used by every "pay on date" lookup.
CREATE INDEX pay_fixations_employee_from_idx ON hr.pay_fixations (employee_id, effective_from);
-- At most one draft per employee per effective_from.
CREATE UNIQUE INDEX pay_fixations_one_draft_uq ON hr.pay_fixations (employee_id, effective_from)
  WHERE status = 'draft';
CREATE INDEX pay_fixations_batch_id_idx                  ON hr.pay_fixations (batch_id);
CREATE INDEX pay_fixations_pay_grade_id_idx              ON hr.pay_fixations (pay_grade_id);
CREATE INDEX pay_fixations_source_promotion_order_id_idx ON hr.pay_fixations (source_promotion_order_id);
CREATE INDEX pay_fixations_source_punishment_id_idx      ON hr.pay_fixations (source_punishment_id);
CREATE INDEX pay_fixations_source_appointment_id_idx     ON hr.pay_fixations (source_appointment_id);
CREATE INDEX pay_fixations_created_by_idx                ON hr.pay_fixations (created_by);
CREATE INDEX pay_fixations_issued_by_idx                 ON hr.pay_fixations (issued_by);
SELECT hr.attach_standard_triggers('hr.pay_fixations');

-- =====================================================================================
-- D (table). Pay scale mappings
-- =====================================================================================

CREATE TABLE hr.pay_scale_mappings (
  id            uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  from_scale_id uuid        NOT NULL REFERENCES hr.pay_scales (id) ON DELETE RESTRICT,
  from_grade_no SMALLINT    NOT NULL,
  from_step_no  SMALLINT    NOT NULL,
  to_scale_id   uuid        NOT NULL REFERENCES hr.pay_scales (id) ON DELETE RESTRICT,
  to_grade_no   SMALLINT    NOT NULL,
  to_step_no    SMALLINT    NOT NULL,
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now(),
  -- Also serves the from_scale_id foreign key.
  CONSTRAINT pay_scale_mappings_from_uq UNIQUE (from_scale_id, from_grade_no, from_step_no, to_scale_id)
);
CREATE INDEX pay_scale_mappings_to_scale_id_idx ON hr.pay_scale_mappings (to_scale_id);
SELECT hr.attach_standard_triggers('hr.pay_scale_mappings');

-- =====================================================================================
-- C (columns). Current pay on the employee
-- =====================================================================================

ALTER TABLE hr.employees
  ADD COLUMN current_pay_grade_id        uuid     NULL REFERENCES hr.pay_grades (id) ON DELETE RESTRICT,
  ADD COLUMN current_step_no             SMALLINT NULL,
  ADD COLUMN current_basic_poisha        BIGINT   NULL,
  ADD COLUMN current_personal_pay_poisha BIGINT   NULL;
CREATE INDEX employees_current_pay_grade_id_idx ON hr.employees (current_pay_grade_id);

-- =====================================================================================
-- Batch workflow (runs as the caller)
-- =====================================================================================

CREATE FUNCTION hr.check_pay_fixation_batch() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system  boolean := current_user = 'rakub_owner';
  v_me      uuid    := hr.current_user_id();
  v_changed text[];
  v_allowed text[];
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'draft' THEN
      RAISE EXCEPTION 'A new pay fixation batch must start as draft (got %)', NEW.status
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.issued_by IS NOT NULL OR NEW.issued_at IS NOT NULL THEN
      RAISE EXCEPTION 'issued_by and issued_at are set only when the batch is issued'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system AND NEW.created_by IS DISTINCT FROM v_me THEN
      RAISE EXCEPTION 'created_by must be the current user'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT hr.has_permission('pay_fixation', 'create') THEN
      RAISE EXCEPTION 'Creating a pay fixation batch needs create on pay_fixation'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    RETURN NEW;
  END IF;

  IF OLD.status <> 'draft' THEN
    RAISE EXCEPTION 'Pay fixation batch % is %; it can no longer change', OLD.batch_code, OLD.status
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.status = 'draft' THEN
    v_allowed := ARRAY['batch_code', 'run_date', 'description'];
  ELSIF NEW.status IN ('issued', 'cancelled') THEN
    v_allowed := ARRAY['status'];
  ELSE
    RAISE EXCEPTION 'A pay fixation batch cannot go from % to %', OLD.status, NEW.status
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT array_agg(n.key ORDER BY n.key) INTO v_changed
    FROM jsonb_each(to_jsonb(NEW)) AS n (key, value)
   WHERE (to_jsonb(OLD) -> n.key) IS DISTINCT FROM n.value
     AND n.key <> 'updated_at'
     AND n.key <> ALL (v_allowed);
  IF v_changed IS NOT NULL THEN
    RAISE EXCEPTION 'Pay fixation batch % (% -> %): % cannot be changed',
      OLD.batch_code, OLD.status, NEW.status, array_to_string(v_changed, ', ')
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.status = 'issued' THEN
    IF NOT hr.has_permission('pay_fixation', 'approve') THEN
      RAISE EXCEPTION 'Issuing a pay fixation batch needs approve on pay_fixation'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF v_me IS NOT DISTINCT FROM OLD.created_by THEN
      RAISE EXCEPTION 'The maker cannot issue their own pay fixation batch (%)', OLD.batch_code
        USING ERRCODE = 'check_violation';
    END IF;
    NEW.issued_by := v_me;
    NEW.issued_at := now();
  ELSIF NOT (hr.has_permission('pay_fixation', 'create') OR hr.has_permission('pay_fixation', 'edit')
             OR hr.has_permission('pay_fixation', 'approve')) THEN
    RAISE EXCEPTION 'Changing a pay fixation batch needs create, edit or approve on pay_fixation'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_pay_fixation_batch BEFORE INSERT OR UPDATE ON hr.pay_fixation_batches
  FOR EACH ROW EXECUTE FUNCTION hr.check_pay_fixation_batch();

-- On draft -> issued: issues every draft fixation of the batch (in employee and date
-- order, so the previous row is closed first); on draft -> cancelled: cancels them.
-- SECURITY DEFINER; the batch trigger above has already checked the caller. Each
-- employee's office must also be in the issuer's scope.
CREATE FUNCTION hr.pay_fixation_batch_effects() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  r record;
BEGIN
  IF NEW.status = 'issued' THEN
    FOR r IN
      SELECT f.id, f.employee_id, COALESCE(e.current_office_id, e.appointed_office_id) AS office_id
        FROM hr.pay_fixations f JOIN hr.employees e ON e.id = f.employee_id
       WHERE f.batch_id = NEW.id AND f.status = 'draft'
       ORDER BY f.employee_id, f.effective_from
    LOOP
      IF NOT hr.can_see_office(r.office_id) THEN
        RAISE EXCEPTION 'Batch % has a fixation for an employee outside your scope (%)', NEW.batch_code, r.employee_id
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      UPDATE hr.pay_fixations SET status = 'issued' WHERE id = r.id;
    END LOOP;
  ELSIF NEW.status = 'cancelled' THEN
    UPDATE hr.pay_fixations SET status = 'cancelled' WHERE batch_id = NEW.id AND status = 'draft';
  END IF;
  RETURN NULL;
END
$$;

CREATE TRIGGER trg_40_pay_fixation_batch_effects AFTER UPDATE ON hr.pay_fixation_batches
  FOR EACH ROW WHEN (OLD.status = 'draft' AND NEW.status IN ('issued', 'cancelled'))
  EXECUTE FUNCTION hr.pay_fixation_batch_effects();

-- =====================================================================================
-- Fixation rules and workflow (runs as the caller)
-- =====================================================================================

CREATE FUNCTION hr.check_pay_fixation() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system  boolean := current_user = 'rakub_owner';
  v_me      uuid    := hr.current_user_id();
  v_step    bigint;
  v_grade   smallint;
  v_changed text[];
  v_allowed text[];
BEGIN
  -- Rules checked on insert and on every draft change.
  IF TG_OP = 'INSERT' OR OLD.status = 'draft' THEN
    SELECT st.basic_poisha, g.grade_no INTO v_step, v_grade
      FROM hr.pay_grade_steps st JOIN hr.pay_grades g ON g.id = st.pay_grade_id
     WHERE st.pay_grade_id = NEW.pay_grade_id AND st.step_no = NEW.step_no;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Step % does not exist in pay grade %', NEW.step_no, NEW.pay_grade_id
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.basic_poisha <> v_step THEN
      RAISE EXCEPTION 'Basic % is not the basic of grade % step % (%); any protected difference is personal pay',
        NEW.basic_poisha, v_grade, NEW.step_no, v_step
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.fixation_kind = 'promotion' AND NEW.source_promotion_order_id IS NULL THEN
      RAISE EXCEPTION 'A promotion fixation needs source_promotion_order_id'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.fixation_kind = 'punishment_reduction' AND NEW.source_punishment_id IS NULL THEN
      RAISE EXCEPTION 'A punishment_reduction fixation needs source_punishment_id'
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  -- Insert ------------------------------------------------------------------------------
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'draft' THEN
      RAISE EXCEPTION 'A new pay fixation must start as draft (got %)', NEW.status
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.issued_by IS NOT NULL OR NEW.issued_at IS NOT NULL OR NEW.effective_to IS NOT NULL THEN
      RAISE EXCEPTION 'A new pay fixation cannot carry issue or end data'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system THEN
      IF NEW.created_by IS DISTINCT FROM v_me THEN
        RAISE EXCEPTION 'created_by must be the current user'
          USING ERRCODE = 'check_violation';
      END IF;
      IF NOT (hr.has_permission('pay_fixation', 'create') AND hr.can_see_employee(NEW.employee_id)) THEN
        RAISE EXCEPTION 'Creating a pay fixation needs create on pay_fixation and the employee visible'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
    END IF;
    RETURN NEW;
  END IF;

  -- Update ------------------------------------------------------------------------------
  IF OLD.status = 'cancelled' THEN
    RAISE EXCEPTION 'Pay fixation % is cancelled; it can no longer change', OLD.id
      USING ERRCODE = 'check_violation';
  END IF;

  IF OLD.status = 'issued' THEN
    -- Only the system closes an issued row, once.
    IF NOT v_system OR NEW.status <> 'issued' OR OLD.effective_to IS NOT NULL THEN
      RAISE EXCEPTION 'Pay fixation % is issued; it can no longer change', OLD.id
        USING ERRCODE = 'check_violation';
    END IF;
    v_allowed := ARRAY['effective_to'];
  ELSIF NEW.status = 'draft' THEN
    v_allowed := ARRAY['pay_grade_id', 'step_no', 'basic_poisha', 'personal_pay_poisha', 'fixation_kind',
                       'source_promotion_order_id', 'source_punishment_id', 'source_appointment_id',
                       'order_no', 'order_date', 'effective_from', 'remarks'];
  ELSIF NEW.status IN ('issued', 'cancelled') THEN
    v_allowed := ARRAY['status', 'order_no', 'order_date', 'remarks'];
  ELSE
    RAISE EXCEPTION 'A pay fixation cannot go from % to %', OLD.status, NEW.status
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT array_agg(n.key ORDER BY n.key) INTO v_changed
    FROM jsonb_each(to_jsonb(NEW)) AS n (key, value)
   WHERE (to_jsonb(OLD) -> n.key) IS DISTINCT FROM n.value
     AND n.key <> 'updated_at'
     AND n.key <> ALL (v_allowed);
  IF v_changed IS NOT NULL THEN
    RAISE EXCEPTION 'Pay fixation % (% -> %): % cannot be changed',
      OLD.id, OLD.status, NEW.status, array_to_string(v_changed, ', ')
      USING ERRCODE = 'check_violation';
  END IF;

  IF OLD.status = 'issued' THEN
    RETURN NEW;                                       -- system closing the row
  END IF;

  -- draft -> draft / cancelled: a maker.
  IF NEW.status IN ('draft', 'cancelled') THEN
    IF NOT v_system
       AND NOT ((hr.has_permission('pay_fixation', 'create') OR hr.has_permission('pay_fixation', 'edit')
                 OR hr.has_permission('pay_fixation', 'approve'))
                AND hr.can_see_employee(NEW.employee_id)) THEN
      RAISE EXCEPTION 'Changing a draft pay fixation needs create, edit or approve on pay_fixation and the employee visible'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    RETURN NEW;
  END IF;

  -- draft -> issued.
  IF NOT v_system THEN
    IF OLD.batch_id IS NOT NULL THEN
      RAISE EXCEPTION 'Pay fixation % belongs to a batch; it is issued only by issuing the batch', OLD.id
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT (hr.has_permission('pay_fixation', 'approve') AND hr.can_see_employee(NEW.employee_id)) THEN
      RAISE EXCEPTION 'Issuing a pay fixation needs approve on pay_fixation and the employee visible'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF v_me IS NOT DISTINCT FROM OLD.created_by THEN
      RAISE EXCEPTION 'The maker cannot issue their own pay fixation (%)', OLD.id
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  -- trg_30_pay_fixation_close then closes the previous issued row.
  NEW.issued_by := v_me;
  NEW.issued_at := now();
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_pay_fixation BEFORE INSERT OR UPDATE ON hr.pay_fixations
  FOR EACH ROW EXECUTE FUNCTION hr.check_pay_fixation();

-- On draft -> issued, after trg_20 has checked the caller: closes the previous open
-- issued fixation of the employee BEFORE this row is written ('[)': effective_to = new
-- effective_from), so the EXCLUDE constraint never sees two overlapping issued periods.
-- The new fixation must start after every issued one. SECURITY DEFINER (it changes an
-- issued row); re-checks approve on pay_fixation first.
CREATE FUNCTION hr.pay_fixation_close_on_issue() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_last date;
BEGIN
  IF NOT hr.has_permission('pay_fixation', 'approve') THEN
    RAISE EXCEPTION 'Issuing a pay fixation needs approve on pay_fixation'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  PERFORM 1 FROM hr.employees WHERE id = NEW.employee_id FOR UPDATE;

  SELECT max(f.effective_from) INTO v_last
    FROM hr.pay_fixations f
   WHERE f.employee_id = NEW.employee_id AND f.status = 'issued' AND f.id <> NEW.id;
  IF v_last IS NOT NULL AND v_last >= NEW.effective_from THEN
    RAISE EXCEPTION 'A new pay fixation must start after the latest issued one (from %), not on %',
      v_last, NEW.effective_from
      USING ERRCODE = 'check_violation';
  END IF;

  UPDATE hr.pay_fixations f
     SET effective_to = NEW.effective_from
   WHERE f.employee_id = NEW.employee_id
     AND f.status = 'issued'
     AND f.effective_to IS NULL
     AND f.id <> NEW.id;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_30_pay_fixation_close BEFORE UPDATE ON hr.pay_fixations
  FOR EACH ROW WHEN (OLD.status = 'draft' AND NEW.status = 'issued')
  EXECUTE FUNCTION hr.pay_fixation_close_on_issue();

CREATE FUNCTION hr.pay_fixation_refresh_current() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
BEGIN
  PERFORM hr.refresh_employee_current(current_date, NEW.employee_id);
  RETURN NULL;
END
$$;

CREATE TRIGGER trg_40_pay_fixation_current AFTER UPDATE ON hr.pay_fixations
  FOR EACH ROW WHEN (OLD.status = 'draft' AND NEW.status = 'issued')
  EXECUTE FUNCTION hr.pay_fixation_refresh_current();

-- =====================================================================================
-- C. Current pay
-- =====================================================================================

-- As in 009, plus current pay from the issued fixation valid on p_as_of (for an employee
-- whose status kind on p_as_of is 'separated': the last issued fixation).
CREATE OR REPLACE FUNCTION hr.refresh_employee_current(p_as_of date DEFAULT current_date,
                                                       p_employee_id uuid DEFAULT NULL) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_rows int;
BEGIN
  WITH src AS (
    SELECT e.id,
           CASE WHEN p.id IS NULL AND st.status_kind = 'separated' THEN lp.office_id      ELSE p.office_id      END AS office_id,
           CASE WHEN p.id IS NULL AND st.status_kind = 'separated' THEN lp.department_id  ELSE p.department_id  END AS department_id,
           CASE WHEN p.id IS NULL AND st.status_kind = 'separated' THEN lp.designation_id ELSE p.designation_id END AS designation_id,
           CASE WHEN p.id IS NULL AND st.status_kind = 'separated' THEN lp.post_id        ELSE p.post_id        END AS post_id,
           s.status_id,
           c.class_id,
           pf.pay_grade_id,
           pf.step_no,
           pf.basic_poisha,
           pf.personal_pay_poisha
      FROM hr.employees e
      LEFT JOIN hr.employee_postings p
             ON p.employee_id = e.id
            AND p.effective_from <= p_as_of
            AND (p.effective_to IS NULL OR p_as_of < p.effective_to)
      LEFT JOIN hr.employee_status_history s
             ON s.employee_id = e.id
            AND s.effective_from <= p_as_of
            AND (s.effective_to IS NULL OR p_as_of < s.effective_to)
      LEFT JOIN hr.employment_statuses st ON st.id = s.status_id
      LEFT JOIN hr.employee_class_history c
             ON c.employee_id = e.id
            AND c.effective_from <= p_as_of
            AND (c.effective_to IS NULL OR p_as_of < c.effective_to)
      LEFT JOIN LATERAL (
             SELECT lp1.office_id, lp1.department_id, lp1.designation_id, lp1.post_id
               FROM hr.employee_postings lp1
              WHERE lp1.employee_id = e.id
              ORDER BY lp1.effective_from DESC
              LIMIT 1) lp ON true
      LEFT JOIN LATERAL (
             SELECT f.pay_grade_id, f.step_no, f.basic_poisha, f.personal_pay_poisha
               FROM hr.pay_fixations f
              WHERE f.employee_id = e.id
                AND f.status = 'issued'
                AND ((f.effective_from <= p_as_of AND (f.effective_to IS NULL OR p_as_of < f.effective_to))
                     OR st.status_kind = 'separated')
              ORDER BY (f.effective_from <= p_as_of AND (f.effective_to IS NULL OR p_as_of < f.effective_to)) DESC,
                       f.effective_from DESC
              LIMIT 1) pf ON true
     WHERE p_employee_id IS NULL OR e.id = p_employee_id
  )
  UPDATE hr.employees e
     SET current_office_id           = src.office_id,
         current_department_id       = src.department_id,
         current_designation_id      = src.designation_id,
         current_post_id             = src.post_id,
         current_status_id           = src.status_id,
         current_class_id            = src.class_id,
         current_pay_grade_id        = src.pay_grade_id,
         current_step_no             = src.step_no,
         current_basic_poisha        = src.basic_poisha,
         current_personal_pay_poisha = src.personal_pay_poisha
    FROM src
   WHERE e.id = src.id
     AND (e.current_office_id           IS DISTINCT FROM src.office_id
       OR e.current_department_id       IS DISTINCT FROM src.department_id
       OR e.current_designation_id      IS DISTINCT FROM src.designation_id
       OR e.current_post_id             IS DISTINCT FROM src.post_id
       OR e.current_status_id           IS DISTINCT FROM src.status_id
       OR e.current_class_id            IS DISTINCT FROM src.class_id
       OR e.current_pay_grade_id        IS DISTINCT FROM src.pay_grade_id
       OR e.current_step_no             IS DISTINCT FROM src.step_no
       OR e.current_basic_poisha        IS DISTINCT FROM src.basic_poisha
       OR e.current_personal_pay_poisha IS DISTINCT FROM src.personal_pay_poisha);
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  RETURN v_rows;
END
$$;

-- Issued fixation valid on p_date (RLS applies).
CREATE FUNCTION hr.pay_on(p_employee_id uuid, p_date date) RETURNS hr.pay_fixations
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
  SELECT f.*
    FROM hr.pay_fixations f
   WHERE f.employee_id = p_employee_id
     AND f.status = 'issued'
     AND f.effective_from <= p_date
     AND (f.effective_to IS NULL OR p_date < f.effective_to)
   LIMIT 1
$$;

-- =====================================================================================
-- D. Proposal functions (create DRAFT fixations only). SECURITY DEFINER: each checks
-- create on pay_fixation and the employee's office in the caller's scope first.
-- =====================================================================================

CREATE FUNCTION hr.propose_initial_fixation(p_employee_id uuid, p_grade_no smallint,
                                            p_step_no smallint DEFAULT 1,
                                            p_effective_from date DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_emp   hr.employees%ROWTYPE;
  v_grade uuid;
  v_basic bigint;
  v_id    uuid;
BEGIN
  IF NOT hr.has_permission('pay_fixation', 'create') THEN
    RAISE EXCEPTION 'Proposing a pay fixation needs create on pay_fixation'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT * INTO v_emp FROM hr.employees WHERE id = p_employee_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Employee % does not exist', p_employee_id
      USING ERRCODE = 'no_data_found';
  END IF;
  IF NOT hr.can_see_office(COALESCE(v_emp.current_office_id, v_emp.appointed_office_id)) THEN
    RAISE EXCEPTION 'Proposing a pay fixation needs the employee''s office in your scope'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF EXISTS (SELECT 1 FROM hr.pay_fixations f
              WHERE f.employee_id = p_employee_id AND f.status = 'issued') THEN
    RAISE EXCEPTION 'Employee % already has an issued pay fixation; an initial fixation is not possible', p_employee_id
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT g.id INTO v_grade
    FROM hr.pay_grades g JOIN hr.pay_scales s ON s.id = g.pay_scale_id
   WHERE s.is_current AND g.grade_no = p_grade_no;
  IF v_grade IS NULL THEN
    RAISE EXCEPTION 'Grade % does not exist in the current pay scale', p_grade_no
      USING ERRCODE = 'check_violation';
  END IF;
  SELECT st.basic_poisha INTO v_basic
    FROM hr.pay_grade_steps st WHERE st.pay_grade_id = v_grade AND st.step_no = p_step_no;
  IF v_basic IS NULL THEN
    RAISE EXCEPTION 'Grade % has no step %', p_grade_no, p_step_no
      USING ERRCODE = 'check_violation';
  END IF;

  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (p_employee_id, v_grade, p_step_no, v_basic, 'initial', COALESCE(p_effective_from, v_emp.joining_date))
  RETURNING id INTO v_id;
  RETURN v_id;
END
$$;

-- Rule 'next_above' (parameter promotion_fixation_rule): the lowest step of the new
-- grade whose basic is above the basic valid on the day before joining (step 1 when the
-- new grade starts higher); when no step is higher: the top step plus personal pay for
-- the difference.
CREATE FUNCTION hr.propose_promotion_fixation(p_promotion_order_id uuid) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_order hr.promotion_orders%ROWTYPE;
  v_desig hr.designations%ROWTYPE;
  v_rule  text;
  v_cur   bigint;
  v_grade uuid;
  v_step  smallint;
  v_basic bigint;
  v_pp    bigint := 0;
  v_id    uuid;
BEGIN
  IF NOT hr.has_permission('pay_fixation', 'create') THEN
    RAISE EXCEPTION 'Proposing a pay fixation needs create on pay_fixation'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT * INTO v_order FROM hr.promotion_orders WHERE id = p_promotion_order_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Promotion order % does not exist', p_promotion_order_id
      USING ERRCODE = 'no_data_found';
  END IF;
  IF NOT hr.can_see_office((SELECT COALESCE(e.current_office_id, e.appointed_office_id)
                              FROM hr.employees e WHERE e.id = v_order.employee_id)) THEN
    RAISE EXCEPTION 'Proposing a pay fixation needs the employee''s office in your scope'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF v_order.status <> 'joined' THEN
    RAISE EXCEPTION 'Promotion order % is %; pay is fixed only after joining', v_order.order_no, v_order.status
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO v_desig FROM hr.designations WHERE id = v_order.to_designation_id;
  IF v_desig.default_grade_no IS NULL THEN
    RAISE EXCEPTION 'Designation % (%) has no default grade; set designations.default_grade_no before fixing pay on promotion',
      v_desig.name_en, v_desig.desig_code
      USING ERRCODE = 'check_violation';
  END IF;

  v_rule := hr.param('promotion_fixation_rule', v_order.joined_on);
  IF v_rule <> 'next_above' THEN
    RAISE EXCEPTION 'Unknown promotion_fixation_rule %', v_rule
      USING ERRCODE = 'invalid_parameter_value';
  END IF;

  SELECT f.basic_poisha INTO v_cur
    FROM hr.pay_fixations f
   WHERE f.employee_id = v_order.employee_id
     AND f.status = 'issued'
     AND f.effective_from <= v_order.joined_on - 1
     AND (f.effective_to IS NULL OR v_order.joined_on - 1 < f.effective_to);
  IF v_cur IS NULL THEN
    RAISE EXCEPTION 'The employee has no issued pay fixation valid on % (the day before joining)', v_order.joined_on - 1
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT g.id INTO v_grade
    FROM hr.pay_grades g JOIN hr.pay_scales s ON s.id = g.pay_scale_id
   WHERE s.is_current AND g.grade_no = v_desig.default_grade_no;
  IF v_grade IS NULL THEN
    RAISE EXCEPTION 'Grade % does not exist in the current pay scale', v_desig.default_grade_no
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT st.step_no, st.basic_poisha INTO v_step, v_basic
    FROM hr.pay_grade_steps st
   WHERE st.pay_grade_id = v_grade AND st.basic_poisha > v_cur
   ORDER BY st.step_no
   LIMIT 1;
  IF v_step IS NULL THEN
    SELECT st.step_no, st.basic_poisha INTO v_step, v_basic
      FROM hr.pay_grade_steps st WHERE st.pay_grade_id = v_grade
     ORDER BY st.step_no DESC LIMIT 1;
    v_pp := v_cur - v_basic;
  END IF;

  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, personal_pay_poisha,
                                fixation_kind, source_promotion_order_id, effective_from)
  VALUES (v_order.employee_id, v_grade, v_step, v_basic, v_pp, 'promotion', p_promotion_order_id,
          v_order.joined_on)
  RETURNING id INTO v_id;
  RETURN v_id;
END
$$;

-- "Current basic" = the basic valid on the day before the punishment's effective_from.
CREATE FUNCTION hr.propose_punishment_fixation(p_punishment_id uuid, p_grade_no smallint,
                                               p_step_no smallint) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_pun   hr.punishments%ROWTYPE;
  v_cur   bigint;
  v_grade uuid;
  v_basic bigint;
  v_id    uuid;
BEGIN
  IF NOT hr.has_permission('pay_fixation', 'create') THEN
    RAISE EXCEPTION 'Proposing a pay fixation needs create on pay_fixation'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT * INTO v_pun FROM hr.punishments WHERE id = p_punishment_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Punishment % does not exist', p_punishment_id
      USING ERRCODE = 'no_data_found';
  END IF;
  IF NOT hr.can_see_office((SELECT COALESCE(e.current_office_id, e.appointed_office_id)
                              FROM hr.employees e WHERE e.id = v_pun.employee_id)) THEN
    RAISE EXCEPTION 'Proposing a pay fixation needs the employee''s office in your scope'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF v_pun.status <> 'issued' THEN
    RAISE EXCEPTION 'Punishment % is %; only an issued punishment can reduce pay', v_pun.order_no, v_pun.status
      USING ERRCODE = 'check_violation';
  END IF;
  IF v_pun.punishment_kind NOT IN ('reduction_lower_scale', 'reduction_lower_grade') THEN
    RAISE EXCEPTION 'Punishment % is %; only reduction_lower_scale or reduction_lower_grade reduces pay',
      v_pun.order_no, v_pun.punishment_kind
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT f.basic_poisha INTO v_cur
    FROM hr.pay_fixations f
   WHERE f.employee_id = v_pun.employee_id
     AND f.status = 'issued'
     AND f.effective_from <= v_pun.effective_from - 1
     AND (f.effective_to IS NULL OR v_pun.effective_from - 1 < f.effective_to);
  IF v_cur IS NULL THEN
    RAISE EXCEPTION 'The employee has no issued pay fixation valid on %', v_pun.effective_from - 1
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT g.id INTO v_grade
    FROM hr.pay_grades g JOIN hr.pay_scales s ON s.id = g.pay_scale_id
   WHERE s.is_current AND g.grade_no = p_grade_no;
  IF v_grade IS NULL THEN
    RAISE EXCEPTION 'Grade % does not exist in the current pay scale', p_grade_no
      USING ERRCODE = 'check_violation';
  END IF;
  SELECT st.basic_poisha INTO v_basic
    FROM hr.pay_grade_steps st WHERE st.pay_grade_id = v_grade AND st.step_no = p_step_no;
  IF v_basic IS NULL THEN
    RAISE EXCEPTION 'Grade % has no step %', p_grade_no, p_step_no
      USING ERRCODE = 'check_violation';
  END IF;
  IF v_basic >= v_cur THEN
    RAISE EXCEPTION 'A punishment reduction must lower the basic (target %, current %)', v_basic, v_cur
      USING ERRCODE = 'check_violation';
  END IF;

  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind,
                                source_punishment_id, effective_from)
  VALUES (v_pun.employee_id, v_grade, p_step_no, v_basic, 'punishment_reduction', p_punishment_id,
          v_pun.effective_from)
  RETURNING id INTO v_id;
  RETURN v_id;
END
$$;

-- Annual increment run. Every employee in the caller's scope with an issued fixation
-- valid the day before p_increment_date gets one outcome, checked in this order:
-- already_done, not_active, short_service, at_max, withheld, increment.
-- withheld: an issued withholding_increment with effective_from <= the date whose
-- increments_withheld is more than the number of increment dates (increment_month /
-- increment_day) on or after its effective_from and before the date.
-- Dry run needs pay_fixation 'view'; a real run needs 'create' and creates draft batch
-- INC-<yyyy> (error if that batch code already exists).
CREATE FUNCTION hr.run_annual_increments(p_increment_date date, p_dry_run boolean DEFAULT true)
RETURNS TABLE (employee_id uuid, from_step smallint, to_step smallint, from_basic_poisha bigint,
               to_basic_poisha bigint, outcome text)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_month  int;
  v_day    int;
  v_months int;
  v_all    boolean;
  v_batch  uuid;
  v_code   text;
  r        record;
BEGIN
  IF p_increment_date IS NULL THEN
    RAISE EXCEPTION 'run_annual_increments: the increment date is required'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF NOT hr.has_permission('pay_fixation', CASE WHEN p_dry_run THEN 'view' ELSE 'create' END) THEN
    RAISE EXCEPTION 'run_annual_increments needs % on pay_fixation', CASE WHEN p_dry_run THEN 'view' ELSE 'create' END
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  v_month  := hr.param('increment_month', p_increment_date)::int;
  v_day    := hr.param('increment_day', p_increment_date)::int;
  v_months := hr.param('increment_min_service_months', p_increment_date)::int;
  IF extract(month FROM p_increment_date) <> v_month OR extract(day FROM p_increment_date) <> v_day THEN
    RAISE EXCEPTION 'run_annual_increments: % is not an increment date (month %, day %)', p_increment_date, v_month, v_day
      USING ERRCODE = 'invalid_parameter_value';
  END IF;

  IF NOT p_dry_run THEN
    v_code := 'INC-' || to_char(p_increment_date, 'YYYY');
    IF EXISTS (SELECT 1 FROM hr.pay_fixation_batches b WHERE b.batch_code = v_code) THEN
      RAISE EXCEPTION 'Annual increment batch % already exists', v_code
        USING ERRCODE = 'unique_violation';
    END IF;
    INSERT INTO hr.pay_fixation_batches (batch_code, batch_kind, run_date, description)
    VALUES (v_code, 'annual_increment', p_increment_date,
            'Annual increment ' || to_char(p_increment_date, 'YYYY-MM-DD'))
    RETURNING id INTO v_batch;
  END IF;

  v_all := hr.has_all_offices();

  FOR r IN
    WITH base AS (
      SELECT f.employee_id, f.pay_grade_id, f.step_no, f.basic_poisha, f.personal_pay_poisha,
             e.joining_date
        FROM hr.pay_fixations f
        JOIN hr.employees e ON e.id = f.employee_id
       WHERE f.status = 'issued'
         AND f.effective_from <= p_increment_date - 1
         AND (f.effective_to IS NULL OR p_increment_date - 1 < f.effective_to)
         AND (v_all OR COALESCE(e.current_office_id, e.appointed_office_id)
                         IN (SELECT s.id FROM hr.user_scope_offices() AS s (id)))
    )
    SELECT b.employee_id, b.pay_grade_id, b.personal_pay_poisha,
           b.step_no AS from_step, b.basic_poisha AS from_basic,
           nx.step_no AS next_step, nx.basic_poisha AS next_basic,
           CASE
             WHEN EXISTS (SELECT 1 FROM hr.pay_fixations x
                           WHERE x.employee_id = b.employee_id AND x.fixation_kind = 'annual_increment'
                             AND x.effective_from = p_increment_date AND x.status IN ('draft', 'issued'))
               THEN 'already_done'
             WHEN st.status_kind IS DISTINCT FROM 'active' THEN 'not_active'
             WHEN b.joining_date + make_interval(months => v_months) > p_increment_date THEN 'short_service'
             WHEN nx.step_no IS NULL THEN 'at_max'
             WHEN EXISTS (
                    SELECT 1
                      FROM hr.punishments p
                     WHERE p.employee_id = b.employee_id
                       AND p.status = 'issued'
                       AND p.punishment_kind = 'withholding_increment'
                       AND p.effective_from <= p_increment_date
                       AND (SELECT count(*)
                              FROM generate_series(extract(year FROM p.effective_from)::int,
                                                   extract(year FROM p_increment_date)::int) AS y (yr)
                             WHERE make_date(y.yr, v_month, v_day) >= p.effective_from
                               AND make_date(y.yr, v_month, v_day) < p_increment_date)
                           < p.increments_withheld) THEN 'withheld'
             ELSE 'increment'
           END AS outcome
      FROM base b
      LEFT JOIN hr.pay_grade_steps nx
             ON nx.pay_grade_id = b.pay_grade_id AND nx.step_no = b.step_no + 1
      LEFT JOIN hr.employee_status_history sh
             ON sh.employee_id = b.employee_id
            AND sh.effective_from <= p_increment_date
            AND (sh.effective_to IS NULL OR p_increment_date < sh.effective_to)
      LEFT JOIN hr.employment_statuses st ON st.id = sh.status_id
     ORDER BY b.employee_id
  LOOP
    employee_id       := r.employee_id;
    from_step         := r.from_step;
    from_basic_poisha := r.from_basic;
    outcome           := r.outcome;
    IF r.outcome = 'increment' THEN
      to_step         := r.next_step;
      to_basic_poisha := r.next_basic;
      IF NOT p_dry_run THEN
        INSERT INTO hr.pay_fixations (employee_id, batch_id, pay_grade_id, step_no, basic_poisha,
                                      personal_pay_poisha, fixation_kind, effective_from)
        VALUES (r.employee_id, v_batch, r.pay_grade_id, r.next_step, r.next_basic,
                r.personal_pay_poisha, 'annual_increment', p_increment_date);
      END IF;
    ELSE
      to_step         := r.from_step;
      to_basic_poisha := r.from_basic;
    END IF;
    RETURN NEXT;
  END LOOP;
END
$$;

-- National pay scale change: one draft batch NPS-<SCALE_CODE>-<yyyymmdd> with a draft
-- fixation for each employee in scope whose current step (hr.employees.current_*) has a
-- mapping to p_to_scale_id ('mapped'); others are reported 'no_mapping'. Personal pay
-- is carried over unchanged.
CREATE FUNCTION hr.propose_pay_scale_change(p_to_scale_id uuid, p_effective_from date)
RETURNS TABLE (employee_id uuid, outcome text)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_scale hr.pay_scales%ROWTYPE;
  v_all   boolean;
  v_batch uuid;
  v_code  text;
  r       record;
BEGIN
  IF NOT hr.has_permission('pay_fixation', 'create') THEN
    RAISE EXCEPTION 'propose_pay_scale_change needs create on pay_fixation'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_effective_from IS NULL THEN
    RAISE EXCEPTION 'propose_pay_scale_change: the effective date is required'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  SELECT * INTO v_scale FROM hr.pay_scales WHERE id = p_to_scale_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Pay scale % does not exist', p_to_scale_id
      USING ERRCODE = 'no_data_found';
  END IF;

  v_code := 'NPS-' || upper(v_scale.scale_code) || '-' || to_char(p_effective_from, 'YYYYMMDD');
  IF EXISTS (SELECT 1 FROM hr.pay_fixation_batches b WHERE b.batch_code = v_code) THEN
    RAISE EXCEPTION 'Pay scale change batch % already exists', v_code
      USING ERRCODE = 'unique_violation';
  END IF;
  INSERT INTO hr.pay_fixation_batches (batch_code, batch_kind, run_date, description)
  VALUES (v_code, 'national_pay_scale', p_effective_from, 'Change to ' || v_scale.name_en)
  RETURNING id INTO v_batch;

  v_all := hr.has_all_offices();

  FOR r IN
    SELECT e.id AS employee_id, e.current_personal_pay_poisha AS personal_pay_poisha,
           tg.id AS to_grade_id, m.to_step_no, tst.basic_poisha AS to_basic, m.id AS mapping_id
      FROM hr.employees e
      JOIN hr.pay_grades g ON g.id = e.current_pay_grade_id
      LEFT JOIN hr.pay_scale_mappings m
             ON m.from_scale_id = g.pay_scale_id AND m.from_grade_no = g.grade_no
            AND m.from_step_no = e.current_step_no AND m.to_scale_id = p_to_scale_id
      LEFT JOIN hr.pay_grades tg
             ON tg.pay_scale_id = m.to_scale_id AND tg.grade_no = m.to_grade_no
      LEFT JOIN hr.pay_grade_steps tst
             ON tst.pay_grade_id = tg.id AND tst.step_no = m.to_step_no
     WHERE v_all OR COALESCE(e.current_office_id, e.appointed_office_id)
                      IN (SELECT s.id FROM hr.user_scope_offices() AS s (id))
     ORDER BY e.id
  LOOP
    employee_id := r.employee_id;
    IF r.mapping_id IS NULL THEN
      outcome := 'no_mapping';
    ELSE
      IF r.to_basic IS NULL THEN
        RAISE EXCEPTION 'Mapping % points to a grade or step that does not exist in %', r.mapping_id, v_scale.scale_code
          USING ERRCODE = 'check_violation';
      END IF;
      INSERT INTO hr.pay_fixations (employee_id, batch_id, pay_grade_id, step_no, basic_poisha,
                                    personal_pay_poisha, fixation_kind, effective_from)
      VALUES (r.employee_id, v_batch, r.to_grade_id, r.to_step_no, r.to_basic,
              COALESCE(r.personal_pay_poisha, 0), 'national_pay_scale', p_effective_from);
      outcome := 'mapped';
    END IF;
    RETURN NEXT;
  END LOOP;
END
$$;

-- =====================================================================================
-- E. Views (RLS applies through security_invoker)
-- =====================================================================================

CREATE VIEW hr.v_pay_fixation_sheet WITH (security_invoker = true) AS
SELECT f.employee_id,
       e.employee_no,
       nm.name_en              AS employee_name_en,
       f.fixation_kind,
       g.grade_no,
       f.step_no,
       f.basic_poisha,
       'Tk ' || to_char(f.basic_poisha / 100, 'FM999,999,999,999,990')
         || CASE WHEN f.basic_poisha % 100 = 0 THEN ''
                 ELSE '.' || lpad((f.basic_poisha % 100)::text, 2, '0') END AS basic_taka,
       pv.basic_poisha         AS previous_basic_poisha,
       f.basic_poisha - pv.basic_poisha AS increase_poisha,
       f.order_no,
       f.effective_from
  FROM hr.pay_fixations f
  JOIN hr.employees e  ON e.id = f.employee_id
  JOIN hr.pay_grades g ON g.id = f.pay_grade_id
  LEFT JOIN hr.pay_fixations pv
         ON pv.employee_id = f.employee_id AND pv.status = 'issued' AND pv.effective_to = f.effective_from
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = e.id
        AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to)
 WHERE f.status = 'issued';

-- Active employees with current pay; the next increment date is the first increment
-- month/day after today. The 'withheld' note reads hr.punishments with the viewer's
-- own access (disciplinary_cases view).
CREATE VIEW hr.v_due_increments WITH (security_invoker = true) AS
SELECT e.id                     AS employee_id,
       e.employee_no,
       nm.name_en               AS employee_name_en,
       g.grade_no,
       e.current_step_no,
       e.current_basic_poisha,
       d.next_date              AS next_increment_date,
       nx.step_no               AS next_step_no,
       nx.basic_poisha          AS next_basic_poisha,
       CASE
         WHEN nx.step_no IS NULL THEN 'at max'
         WHEN e.joining_date + make_interval(months => d.min_months) > d.next_date THEN 'short service'
         WHEN EXISTS (
                SELECT 1
                  FROM hr.punishments p
                 WHERE p.employee_id = e.id
                   AND p.status = 'issued'
                   AND p.punishment_kind = 'withholding_increment'
                   AND p.effective_from <= d.next_date
                   AND (SELECT count(*)
                          FROM generate_series(extract(year FROM p.effective_from)::int,
                                               extract(year FROM d.next_date)::int) AS y (yr)
                         WHERE make_date(y.yr, d.inc_month, d.inc_day) >= p.effective_from
                           AND make_date(y.yr, d.inc_month, d.inc_day) < d.next_date)
                       < p.increments_withheld) THEN 'withheld'
         ELSE 'eligible'
       END                      AS eligibility_note
  FROM hr.employees e
  JOIN hr.employment_statuses st ON st.id = e.current_status_id AND st.status_kind = 'active'
  JOIN hr.pay_grades g ON g.id = e.current_pay_grade_id
  CROSS JOIN LATERAL (
    SELECT x.inc_month, x.inc_day, x.min_months,
           CASE WHEN make_date(extract(year FROM current_date)::int, x.inc_month, x.inc_day) > current_date
                THEN make_date(extract(year FROM current_date)::int, x.inc_month, x.inc_day)
                ELSE make_date(extract(year FROM current_date)::int + 1, x.inc_month, x.inc_day)
           END AS next_date
      FROM (SELECT hr.param('increment_month')::int              AS inc_month,
                   hr.param('increment_day')::int                AS inc_day,
                   hr.param('increment_min_service_months')::int AS min_months) x
  ) d
  LEFT JOIN hr.pay_grade_steps nx
         ON nx.pay_grade_id = e.current_pay_grade_id AND nx.step_no = e.current_step_no + 1
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = e.id
        AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to);

CREATE VIEW hr.v_joined_promotions_without_fixation WITH (security_invoker = true) AS
SELECT po.id                    AS promotion_order_id,
       po.order_no,
       po.employee_id,
       e.employee_no,
       nm.name_en               AS employee_name_en,
       po.joined_on
  FROM hr.promotion_orders po
  JOIN hr.employees e ON e.id = po.employee_id
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = e.id
        AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to)
 WHERE po.status = 'joined'
   AND NOT EXISTS (SELECT 1 FROM hr.pay_fixations f
                    WHERE f.source_promotion_order_id = po.id AND f.status IN ('draft', 'issued'));

-- Service book: as in 009, plus 'pay_fixation' rows for issued fixations and the grade,
-- step and basic valid on each event date (added as the last three columns).
CREATE OR REPLACE VIEW hr.v_service_book WITH (security_invoker = true) AS
SELECT u.employee_id,
       u.event_date,
       u.event_kind,
       u.particulars,
       u.office_name,
       u.post_name,
       u.designation_name,
       u.appointment_nature,
       u.order_no,
       u.remarks,
       u.sort_key,
       pay.grade_no,
       pay.step_no,
       pay.basic_poisha
  FROM (
    -- Legacy entries from the paper book
    SELECT l.employee_id,
           l.event_date,
           'legacy'::text            AS event_kind,
           l.particulars,
           l.office_text             AS office_name,
           l.post_text               AS post_name,
           l.designation_text        AS designation_name,
           l.appointment_nature,
           l.order_no,
           l.remarks,
           0                         AS sort_key
      FROM hr.service_book_legacy l
    UNION ALL
    -- Postings: charge by nature, otherwise by source
    SELECT p.employee_id,
           p.effective_from,
           CASE WHEN p.appointment_nature IN ('current_charge', 'additional_charge') THEN 'charge'
                WHEN p.source = 'appointment' THEN 'appointment'
                WHEN p.source = 'transfer'    THEN 'transfer'
                WHEN p.source = 'promotion'   THEN 'promotion'
                ELSE 'posting_correction' END,
           CASE WHEN p.appointment_nature IN ('current_charge', 'additional_charge')
                     THEN 'Given ' || replace(p.appointment_nature, '_', ' ') || ' of '
                          || coalesce(cp.name_en, 'a post') || ' at ' || o.name_en
                WHEN p.source = 'appointment'
                     THEN 'Appointed as ' || d.name_en || ' (' || po.name_en || ') at ' || o.name_en
                WHEN p.source = 'transfer'
                     THEN 'Transferred to ' || o.name_en || ' as ' || po.name_en
                WHEN p.source = 'promotion'
                     THEN 'Promoted to ' || d.name_en || ' at ' || o.name_en
                ELSE 'Posting corrected: ' || po.name_en || ' at ' || o.name_en END,
           o.name_en,
           po.name_en,
           d.name_en,
           p.appointment_nature,
           p.order_no,
           NULL::text,
           CASE WHEN p.appointment_nature IN ('current_charge', 'additional_charge') THEN 25
                WHEN p.source = 'appointment' THEN 10
                ELSE 20 END
      FROM hr.employee_postings p
      JOIN hr.offices      o  ON o.id  = p.office_id
      JOIN hr.posts        po ON po.id = p.post_id
      JOIN hr.designations d  ON d.id  = p.designation_id
      LEFT JOIN hr.posts   cp ON cp.id = p.charge_of_post_id
    UNION ALL
    -- Suspensions (issued, including later revoked)
    SELECT s.employee_id, s.effective_from, 'suspension',
           'Suspended: ' || s.reason,
           NULL, NULL, NULL, NULL, s.order_no, NULL, 40
      FROM hr.suspensions s
     WHERE s.status IN ('issued', 'revoked')
    UNION ALL
    -- Suspension revocations
    SELECT s.employee_id, s.revoked_on, 'suspension_revoked',
           'Suspension revoked: ' || CASE s.revoke_outcome
                                       WHEN 'reinstated'          THEN 'reinstated'
                                       WHEN 'reinstated_full_pay' THEN 'reinstated with full pay'
                                       ELSE 'separated' END,
           NULL, NULL, NULL, NULL, s.revoke_order_no, NULL, 70
      FROM hr.suspensions s
     WHERE s.status = 'revoked'
    UNION ALL
    -- Charge sheets (issued and later)
    SELECT c.employee_id, c.order_date, 'charge_sheet',
           'Charge sheet issued (' || replace(c.source, '_', ' ') || ')',
           NULL, NULL, NULL, NULL, c.order_no, NULL, 30
      FROM hr.charge_sheets c
     WHERE c.status IN ('issued', 'reply_received', 'under_inquiry', 'decided')
    UNION ALL
    -- Charge sheet decisions
    SELECT c.employee_id, c.decision_on, 'charge_sheet_decision',
           'Charge sheet decided: ' || c.decision,
           NULL, NULL, NULL, NULL, c.decision_order_no, NULL, 50
      FROM hr.charge_sheets c
     WHERE c.status = 'decided'
    UNION ALL
    -- Punishments (issued)
    SELECT pu.employee_id, pu.effective_from, 'punishment',
           'Punishment: ' || replace(pu.punishment_kind, '_', ' ')
             || CASE WHEN pu.increments_withheld IS NOT NULL
                     THEN ' (' || pu.increments_withheld || ' increments)' ELSE '' END,
           NULL, NULL, NULL, NULL, pu.order_no, pu.details, 60
      FROM hr.punishments pu
     WHERE pu.status = 'issued'
    UNION ALL
    -- PRL status rows
    SELECT sh.employee_id, sh.effective_from, 'prl',
           'Went on post-retirement leave',
           NULL, NULL, NULL, NULL, sh.order_no, NULL, 80
      FROM hr.employee_status_history sh
      JOIN hr.employment_statuses st ON st.id = sh.status_id
     WHERE st.status_kind = 'prl'
    UNION ALL
    -- Separations (issued)
    SELECT sp.employee_id, sp.effective_date, 'separation',
           CASE sp.separation_kind
             WHEN 'resigned'         THEN 'Resigned'
             WHEN 'retired'          THEN 'Retired'
             WHEN 'self_retired'     THEN 'Retired voluntarily'
             WHEN 'terminated'       THEN 'Terminated'
             WHEN 'force_terminated' THEN 'Force terminated'
             WHEN 'dismissed'        THEN 'Dismissed'
             WHEN 'removed'          THEN 'Removed from service'
             ELSE 'Died' END,
           NULL, NULL, NULL, NULL, sp.order_no, sp.reason, 90
      FROM hr.separations sp
     WHERE sp.status = 'issued'
    UNION ALL
    -- Pay fixations (issued), after a promotion posting on the same day
    SELECT f.employee_id, f.effective_from, 'pay_fixation',
           CASE f.fixation_kind
             WHEN 'initial'                THEN 'Initial pay fixed at grade ' || g.grade_no || ' step ' || f.step_no
             WHEN 'annual_increment'       THEN 'Annual increment to step ' || f.step_no
             WHEN 'promotion'              THEN 'Pay fixed on promotion at grade ' || g.grade_no || ' step ' || f.step_no
             WHEN 'national_pay_scale'     THEN 'Pay fixed in ' || s.name_en || ' at grade ' || g.grade_no || ' step ' || f.step_no
             WHEN 'selection_grade'        THEN 'Selection grade: grade ' || g.grade_no || ' step ' || f.step_no
             WHEN 'time_scale'             THEN 'Time scale: grade ' || g.grade_no || ' step ' || f.step_no
             WHEN 'punishment_reduction'   THEN 'Pay reduced (punishment) to grade ' || g.grade_no || ' step ' || f.step_no
             WHEN 'punishment_restoration' THEN 'Pay restored to grade ' || g.grade_no || ' step ' || f.step_no
             WHEN 'correction'             THEN 'Pay corrected to grade ' || g.grade_no || ' step ' || f.step_no
             ELSE 'Pay fixed at grade ' || g.grade_no || ' step ' || f.step_no
           END
           || ', Tk ' || to_char(f.basic_poisha / 100, 'FM999,999,999,999,990')
           || CASE WHEN f.basic_poisha % 100 = 0 THEN ''
                   ELSE '.' || lpad((f.basic_poisha % 100)::text, 2, '0') END,
           NULL, NULL, NULL, NULL, f.order_no, f.remarks, 22
      FROM hr.pay_fixations f
      JOIN hr.pay_grades g ON g.id = f.pay_grade_id
      JOIN hr.pay_scales s ON s.id = g.pay_scale_id
     WHERE f.status = 'issued'
  ) u
  LEFT JOIN LATERAL (
    SELECT g2.grade_no, f2.step_no, f2.basic_poisha
      FROM hr.pay_fixations f2
      JOIN hr.pay_grades g2 ON g2.id = f2.pay_grade_id
     WHERE f2.employee_id = u.employee_id
       AND f2.status = 'issued'
       AND f2.effective_from <= u.event_date
       AND (f2.effective_to IS NULL OR u.event_date < f2.effective_to)
     LIMIT 1
  ) pay ON true;

-- Same body as in 009; recreated so it returns the widened row.
CREATE OR REPLACE FUNCTION hr.service_book(p_employee_id uuid) RETURNS SETOF hr.v_service_book
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
  SELECT v.*
    FROM hr.v_service_book v
   WHERE v.employee_id = p_employee_id
   ORDER BY v.event_date, v.sort_key
$$;

-- =====================================================================================
-- F. Row-level security
-- =====================================================================================

ALTER TABLE hr.pay_fixation_batches ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.pay_fixation_batches FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.pay_fixations        ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.pay_fixations        FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.pay_scale_mappings   ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.pay_scale_mappings   FORCE ROW LEVEL SECURITY;

CREATE POLICY owner_all ON hr.pay_fixation_batches FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.pay_fixations        FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.pay_scale_mappings   FOR ALL TO rakub_owner USING (true) WITH CHECK (true);

-- Batches: view to read; create to insert; create or approve to update (the batch
-- trigger decides which step each may take).
CREATE POLICY pay_fixation_batches_select ON hr.pay_fixation_batches FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('pay_fixation', 'view')));
CREATE POLICY pay_fixation_batches_insert ON hr.pay_fixation_batches FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('pay_fixation', 'create')));
CREATE POLICY pay_fixation_batches_update ON hr.pay_fixation_batches FOR UPDATE TO rakub_app, rakub_report
  USING      ((SELECT hr.has_permission('pay_fixation', 'create')) OR (SELECT hr.has_permission('pay_fixation', 'approve')))
  WITH CHECK ((SELECT hr.has_permission('pay_fixation', 'create')) OR (SELECT hr.has_permission('pay_fixation', 'approve')));

-- Fixations: HR with view who can see the employee, or the employee's own issued rows.
CREATE POLICY pay_fixations_select ON hr.pay_fixations FOR SELECT TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('pay_fixation', 'view')) AND hr.can_see_employee(employee_id))
         OR (employee_id = (SELECT hr.current_employee_id()) AND status = 'issued'));
CREATE POLICY pay_fixations_insert ON hr.pay_fixations FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('pay_fixation', 'create')) AND hr.can_see_employee(employee_id));
CREATE POLICY pay_fixations_update ON hr.pay_fixations FOR UPDATE TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('pay_fixation', 'create')) OR (SELECT hr.has_permission('pay_fixation', 'edit'))
          OR (SELECT hr.has_permission('pay_fixation', 'approve')))
         AND hr.can_see_employee(employee_id))
  WITH CHECK (((SELECT hr.has_permission('pay_fixation', 'create')) OR (SELECT hr.has_permission('pay_fixation', 'edit'))
               OR (SELECT hr.has_permission('pay_fixation', 'approve')))
              AND hr.can_see_employee(employee_id));

-- Mappings: view to read; create to insert; edit to update.
CREATE POLICY pay_scale_mappings_select ON hr.pay_scale_mappings FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('pay_fixation', 'view')));
CREATE POLICY pay_scale_mappings_insert ON hr.pay_scale_mappings FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('pay_fixation', 'create')));
CREATE POLICY pay_scale_mappings_update ON hr.pay_scale_mappings FOR UPDATE TO rakub_app, rakub_report
  USING      ((SELECT hr.has_permission('pay_fixation', 'edit')))
  WITH CHECK ((SELECT hr.has_permission('pay_fixation', 'edit')));

-- =====================================================================================
-- Grants
-- =====================================================================================

-- Default privileges gave rakub_app INSERT and UPDATE on the views too; they are read-only.
REVOKE INSERT, UPDATE ON hr.v_pay_fixation_sheet, hr.v_due_increments,
                         hr.v_joined_promotions_without_fixation FROM rakub_app;
GRANT SELECT ON hr.v_pay_fixation_sheet, hr.v_due_increments,
                hr.v_joined_promotions_without_fixation TO rakub_app, rakub_report;

GRANT EXECUTE ON FUNCTION hr.pay_on(uuid, date)                                       TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.propose_initial_fixation(uuid, smallint, smallint, date) TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.propose_promotion_fixation(uuid)                         TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.propose_punishment_fixation(uuid, smallint, smallint)    TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.run_annual_increments(date, boolean)                     TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.propose_pay_scale_change(uuid, date)                     TO rakub_app;
-- Trigger functions: no grants.

SELECT hr.assert_rls_conventions();

COMMIT;
