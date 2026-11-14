-- 015_leave.sql  (spec 14 - Leave account management (M14); numbered 015 because 014
-- is 014_attendance)
-- Run as rakub_owner (via db/tools/migrate.ps1).
-- Leave (M14): leave accounts as an append-only ledger; day counting by calendar or
-- working days; monthly earned-leave accrual by duty days; casual leave year-end lapse
-- and credit, and casual credit on joining; leave applications with recommend / approve
-- / reject / withdraw / cancel / curtail and their ledger rows; leave encashment;
-- approved leave shown as 'leave' in attendance; registers and the monthly unpaid-leave
-- feed for payroll.
-- Parameters and leave-type flags: db/seed/014_leave.sql.
--
-- Days are whole numbers x100 in columns ending _x100 (1 day = 100). Rounding half up
-- for positive a / b is (2a + b) / (2b) in integer division.
--
-- Leave periods (from_date .. to_date) are inclusive, so overlaps use
-- daterange(from_date, to_date, '[]'). CLAUDE.md's '[)' rule is for effective_from /
-- effective_to history.
--
-- Actors are recognised by identity:
--   own     - the employee linked to the current user (hr.current_employee_id());
--   system  - current_user = rakub_owner, i.e. inside the SECURITY DEFINER functions of
--             this migration; they check the caller's permission themselves. Business
--             rules (balances, transitions, submit rules) apply to the system too.
-- Ledger rows of kind accrual, taken, encashed, lapsed and reversal are written only by
-- the system; the app may add opening and adjustment rows (leave 'approve').
--
-- Replaces two earlier functions (as the spec requires):
--   hr.process_attendance (014): its rules move unchanged into
--     hr.process_attendance_core, which adds rule 0 (approved leave -> 'leave') and an
--     employee filter; hr.process_attendance keeps its checks and calls the core.
--   hr.appointment_join (008): body unchanged, plus a call to
--     hr.credit_casual_on_joining.
--
-- RLS recursion: policies call hr.can_see_employee / hr.current_employee_id (read
-- employees, app_users) and hr.has_permission (SECURITY DEFINER). Nothing reads back
-- into the leave tables.

BEGIN;

-- =====================================================================================
-- A. Leave type changes and day counting
-- =====================================================================================

ALTER TABLE hr.leave_types
  ADD COLUMN day_count_rule TEXT    NOT NULL DEFAULT 'calendar' CHECK (day_count_rule IN ('calendar', 'working')),
  ADD COLUMN has_balance    BOOLEAN NOT NULL DEFAULT false;

-- Calendar days x100, or for 'working' the days that are neither weekly off nor a
-- holiday for the office of the employee's posting valid on that day (a day with no
-- posting is not counted). SECURITY DEFINER so the count does not depend on the
-- caller's view of postings; it returns only a number.
CREATE FUNCTION hr.leave_days_x100(p_employee_id uuid, p_leave_type_id uuid, p_from date, p_to date)
RETURNS integer
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  SELECT CASE
           WHEN p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN 0
           WHEN t.day_count_rule = 'calendar' THEN (p_to - p_from + 1) * 100
           ELSE 100 * (SELECT count(*)::integer
                         FROM generate_series(p_from, p_to, interval '1 day') AS g (d)
                         JOIN hr.employee_postings p
                           ON p.employee_id = p_employee_id
                          AND p.effective_from <= g.d::date
                          AND (p.effective_to IS NULL OR g.d::date < p.effective_to)
                        WHERE NOT hr.is_weekly_off(g.d::date)
                          AND NOT hr.is_holiday(p.office_id, g.d::date))
         END
    FROM hr.leave_types t
   WHERE t.id = p_leave_type_id
$$;

-- =====================================================================================
-- B. Ledger
-- =====================================================================================

-- Append-only: no updated_at (rows never change).
CREATE TABLE hr.leave_ledger (
  id             uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id    uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  leave_type_id  uuid        NOT NULL REFERENCES hr.leave_types (id) ON DELETE RESTRICT,
  entry_date     DATE        NOT NULL,
  entry_kind     TEXT        NOT NULL
                   CHECK (entry_kind IN ('opening', 'accrual', 'taken', 'encashed', 'lapsed',
                                         'adjustment', 'reversal')),
  entry_side     TEXT        NOT NULL CHECK (entry_side IN ('credit', 'debit')),
  days_x100      INTEGER     NOT NULL CHECK (days_x100 > 0),
  period_key     TEXT        NULL,
  application_id uuid        NULL,                 -- FK added after hr.leave_applications
  encashment_id  uuid        NULL,                 -- FK added after hr.leave_encashments
  remarks        TEXT        NULL,
  created_by     uuid        NOT NULL DEFAULT hr.current_user_id()
                   REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  created_at     timestamptz NOT NULL DEFAULT now()
);
-- Also serves the employee_id foreign key; used by every balance.
CREATE INDEX leave_ledger_employee_type_date_idx ON hr.leave_ledger (employee_id, leave_type_id, entry_date);
CREATE INDEX leave_ledger_leave_type_id_idx      ON hr.leave_ledger (leave_type_id);
CREATE INDEX leave_ledger_created_by_idx         ON hr.leave_ledger (created_by);
-- One accrual / lapse per employee, type, kind and period.
CREATE UNIQUE INDEX leave_ledger_period_uq ON hr.leave_ledger (employee_id, leave_type_id, entry_kind, period_key)
  WHERE period_key IS NOT NULL;
SELECT hr.attach_standard_triggers('hr.leave_ledger');

-- UPDATE is always rejected. Insert: the type must have a balance; opening and
-- adjustment need approve on leave, the employee visible and remarks (an opening is a
-- credit); every other kind is written only by the system.
CREATE FUNCTION hr.check_leave_ledger() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system  boolean := current_user = 'rakub_owner';
  v_balance boolean;
BEGIN
  IF TG_OP = 'UPDATE' THEN
    RAISE EXCEPTION 'The leave ledger is append-only; add an adjustment or reversal row instead'
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT t.has_balance INTO v_balance FROM hr.leave_types t WHERE t.id = NEW.leave_type_id;
  IF v_balance IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'Leave type % has no balance; it cannot have ledger rows', NEW.leave_type_id
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.entry_kind IN ('opening', 'adjustment') THEN
    IF coalesce(btrim(NEW.remarks), '') = '' THEN
      RAISE EXCEPTION 'An % ledger row needs remarks', NEW.entry_kind
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.entry_kind = 'opening' AND NEW.entry_side <> 'credit' THEN
      RAISE EXCEPTION 'An opening ledger row must be a credit'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system THEN
      IF NEW.created_by IS DISTINCT FROM hr.current_user_id() THEN
        RAISE EXCEPTION 'created_by must be the current user'
          USING ERRCODE = 'check_violation';
      END IF;
      IF NOT (hr.has_permission('leave', 'approve') AND hr.can_see_employee(NEW.employee_id)) THEN
        RAISE EXCEPTION 'An % ledger row needs approve on leave and the employee visible', NEW.entry_kind
          USING ERRCODE = 'insufficient_privilege';
      END IF;
    END IF;
  ELSIF NOT v_system THEN
    RAISE EXCEPTION 'Ledger rows of kind % are written only by the leave functions', NEW.entry_kind
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_leave_ledger BEFORE INSERT OR UPDATE ON hr.leave_ledger
  FOR EACH ROW EXECUTE FUNCTION hr.check_leave_ledger();

-- Credits minus debits with entry_date <= p_as_of (RLS applies).
CREATE FUNCTION hr.leave_balance_x100(p_employee_id uuid, p_leave_type_id uuid,
                                      p_as_of date DEFAULT current_date) RETURNS integer
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
  SELECT coalesce(sum(CASE l.entry_side WHEN 'credit' THEN l.days_x100 ELSE -l.days_x100 END), 0)::integer
    FROM hr.leave_ledger l
   WHERE l.employee_id = p_employee_id
     AND l.leave_type_id = p_leave_type_id
     AND l.entry_date <= p_as_of
$$;

-- =====================================================================================
-- D. Applications
-- =====================================================================================

CREATE TABLE hr.leave_applications (
  id                      uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id             uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  leave_type_id           uuid        NOT NULL REFERENCES hr.leave_types (id) ON DELETE RESTRICT,
  from_date               DATE        NOT NULL,
  to_date                 DATE        NOT NULL,
  days_x100               INTEGER     NOT NULL,          -- set by trigger (hr.leave_days_x100)
  reason                  TEXT        NOT NULL,
  leave_address           TEXT        NULL,
  charge_given_to         uuid        NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  certificate_document_id uuid        NULL REFERENCES hr.documents (id) ON DELETE RESTRICT,
  status                  TEXT        NOT NULL DEFAULT 'submitted'
                            CHECK (status IN ('submitted', 'recommended', 'approved', 'rejected',
                                              'cancelled', 'withdrawn', 'curtailed')),
  submitted_by            uuid        NOT NULL DEFAULT hr.current_user_id()
                            REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  recommended_by          uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  approved_by             uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  decided_at              timestamptz NULL,
  decision_note           TEXT        NULL,
  rejoined_on             DATE        NULL,
  created_at              timestamptz NOT NULL DEFAULT now(),
  updated_at              timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT leave_applications_dates_ck CHECK (to_date >= from_date),
  -- Open and approved applications of one employee never overlap. Its gist index also
  -- serves the employee_id foreign key.
  CONSTRAINT leave_applications_no_overlap EXCLUDE USING gist
    (employee_id WITH =, daterange(from_date, to_date, '[]') WITH &&)
    WHERE (status IN ('submitted', 'recommended', 'approved'))
);
CREATE INDEX leave_applications_employee_from_idx           ON hr.leave_applications (employee_id, from_date);
CREATE INDEX leave_applications_leave_type_id_idx           ON hr.leave_applications (leave_type_id);
CREATE INDEX leave_applications_charge_given_to_idx         ON hr.leave_applications (charge_given_to);
CREATE INDEX leave_applications_certificate_document_id_idx ON hr.leave_applications (certificate_document_id);
CREATE INDEX leave_applications_submitted_by_idx            ON hr.leave_applications (submitted_by);
CREATE INDEX leave_applications_recommended_by_idx          ON hr.leave_applications (recommended_by);
CREATE INDEX leave_applications_approved_by_idx             ON hr.leave_applications (approved_by);
SELECT hr.attach_standard_triggers('hr.leave_applications');

ALTER TABLE hr.leave_ledger
  ADD CONSTRAINT leave_ledger_application_id_fkey
  FOREIGN KEY (application_id) REFERENCES hr.leave_applications (id) ON DELETE RESTRICT;
CREATE INDEX leave_ledger_application_id_idx ON hr.leave_ledger (application_id);

-- Workflow and rules (runs as the caller; see the header for actors).
--   insert: status submitted; the employee themself, or create on leave and the
--           employee visible; days_x100 from hr.leave_days_x100; submit rules.
--   submitted / recommended (same status): the employee or the submitter may change the
--           dates and details; days and submit rules are checked again.
--   submitted -> recommended: edit on leave, employee visible.
--   submitted / recommended -> approved: approve on leave, employee visible, not the
--           submitter; balance on from_date >= days for balance types; PRL type must
--           start on prl_start_date.
--   submitted / recommended -> rejected: approve on leave, employee visible, not the submitter.
--   submitted / recommended -> withdrawn: the employee's own user or the submitter.
--   approved -> cancelled: approve on leave, employee visible, only before from_date.
--   approved -> curtailed: approve on leave, employee visible, rejoined_on between
--           from_date + 1 and to_date.
-- Rejected, cancelled, withdrawn and curtailed never change.
CREATE FUNCTION hr.check_leave_application() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system  boolean := current_user = 'rakub_owner';
  v_me      uuid    := hr.current_user_id();
  v_own     boolean;
  v_type    hr.leave_types%ROWTYPE;
  v_gender  text;
  v_prl     date;
  v_count   integer;
  v_changed text[];
  v_allowed text[];
  v_rules   boolean := false;
BEGIN
  SELECT * INTO v_type FROM hr.leave_types WHERE id = NEW.leave_type_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Leave type % does not exist', NEW.leave_type_id
      USING ERRCODE = 'foreign_key_violation';
  END IF;
  SELECT e.gender, e.prl_start_date INTO v_gender, v_prl FROM hr.employees e WHERE e.id = NEW.employee_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Employee % does not exist or is not visible', NEW.employee_id
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  v_own := coalesce(hr.current_employee_id() = NEW.employee_id, false);

  -- Insert ------------------------------------------------------------------------------
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'submitted' THEN
      RAISE EXCEPTION 'A new leave application must start as submitted (got %)', NEW.status
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.recommended_by IS NOT NULL OR NEW.approved_by IS NOT NULL OR NEW.decided_at IS NOT NULL
       OR NEW.rejoined_on IS NOT NULL THEN
      RAISE EXCEPTION 'A new leave application cannot carry a decision'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system THEN
      IF NEW.submitted_by IS DISTINCT FROM v_me THEN
        RAISE EXCEPTION 'submitted_by must be the current user'
          USING ERRCODE = 'check_violation';
      END IF;
      IF NOT (v_own OR (hr.has_permission('leave', 'create') AND hr.can_see_employee(NEW.employee_id))) THEN
        RAISE EXCEPTION 'Applying for leave needs your own record, or create on leave and the employee visible'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
    END IF;
    v_rules := true;
  ELSE
    -- Update ----------------------------------------------------------------------------
    IF NEW.employee_id IS DISTINCT FROM OLD.employee_id OR NEW.leave_type_id IS DISTINCT FROM OLD.leave_type_id
       OR NEW.submitted_by IS DISTINCT FROM OLD.submitted_by THEN
      RAISE EXCEPTION 'employee_id, leave_type_id and submitted_by of a leave application cannot change'
        USING ERRCODE = 'check_violation';
    END IF;
    IF OLD.status IN ('rejected', 'cancelled', 'withdrawn', 'curtailed') THEN
      RAISE EXCEPTION 'Leave application % is %; it can no longer change', OLD.id, OLD.status
        USING ERRCODE = 'check_violation';
    END IF;

    IF NEW.status = OLD.status THEN
      IF OLD.status = 'approved' THEN
        v_allowed := '{}';
      ELSE
        v_allowed := ARRAY['from_date', 'to_date', 'days_x100', 'reason', 'leave_address',
                           'charge_given_to', 'certificate_document_id'];
      END IF;
    ELSIF OLD.status = 'submitted' AND NEW.status = 'recommended' THEN
      v_allowed := ARRAY['status', 'decision_note'];
    ELSIF OLD.status IN ('submitted', 'recommended') AND NEW.status IN ('approved', 'rejected') THEN
      v_allowed := ARRAY['status', 'decision_note'];
    ELSIF OLD.status IN ('submitted', 'recommended') AND NEW.status = 'withdrawn' THEN
      v_allowed := ARRAY['status'];
    ELSIF OLD.status = 'approved' AND NEW.status = 'cancelled' THEN
      v_allowed := ARRAY['status', 'decision_note'];
    ELSIF OLD.status = 'approved' AND NEW.status = 'curtailed' THEN
      v_allowed := ARRAY['status', 'rejoined_on', 'decision_note'];
    ELSE
      RAISE EXCEPTION 'A leave application cannot go from % to %', OLD.status, NEW.status
        USING ERRCODE = 'check_violation';
    END IF;

    SELECT array_agg(n.key ORDER BY n.key) INTO v_changed
      FROM jsonb_each(to_jsonb(NEW)) AS n (key, value)
     WHERE (to_jsonb(OLD) -> n.key) IS DISTINCT FROM n.value
       AND n.key <> 'updated_at'
       AND n.key <> ALL (v_allowed);
    IF v_changed IS NOT NULL THEN
      RAISE EXCEPTION 'Leave application % (% -> %): % cannot be changed',
        OLD.id, OLD.status, NEW.status, array_to_string(v_changed, ', ')
        USING ERRCODE = 'check_violation';
    END IF;

    IF NEW.status = OLD.status THEN
      IF NOT v_system AND NOT (v_own OR v_me IS NOT DISTINCT FROM OLD.submitted_by) THEN
        RAISE EXCEPTION 'Only the employee or the submitter can change an open leave application'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      v_rules := true;

    ELSIF NEW.status = 'recommended' THEN
      IF NOT v_system AND NOT (hr.has_permission('leave', 'edit') AND hr.can_see_employee(NEW.employee_id)) THEN
        RAISE EXCEPTION 'Recommending leave needs edit on leave and the employee visible'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      NEW.recommended_by := v_me;

    ELSIF NEW.status IN ('approved', 'rejected') THEN
      IF NOT v_system THEN
        IF NOT hr.has_permission('leave', 'approve') THEN
          RAISE EXCEPTION 'Deciding leave needs approve on leave'
            USING ERRCODE = 'insufficient_privilege';
        END IF;
        IF NOT hr.can_see_employee(NEW.employee_id) THEN
          RAISE EXCEPTION 'Deciding leave needs the employee visible'
            USING ERRCODE = 'insufficient_privilege';
        END IF;
        IF v_me IS NOT DISTINCT FROM OLD.submitted_by THEN
          RAISE EXCEPTION 'The submitter cannot decide their own leave application'
            USING ERRCODE = 'check_violation';
        END IF;
      END IF;
      IF NEW.status = 'approved' THEN
        IF v_type.has_balance AND hr.leave_balance_x100(NEW.employee_id, NEW.leave_type_id, NEW.from_date) < NEW.days_x100 THEN
          RAISE EXCEPTION 'Not enough % balance on % (has %, needs %)', v_type.leave_code, NEW.from_date,
            hr.leave_balance_x100(NEW.employee_id, NEW.leave_type_id, NEW.from_date), NEW.days_x100
            USING ERRCODE = 'check_violation';
        END IF;
        IF v_type.is_prl AND NEW.from_date IS DISTINCT FROM v_prl THEN
          RAISE EXCEPTION 'PRL leave must start on the PRL start date %', v_prl
            USING ERRCODE = 'check_violation';
        END IF;
        NEW.approved_by := v_me;
      END IF;
      NEW.decided_at := now();

    ELSIF NEW.status = 'withdrawn' THEN
      IF NOT v_system AND NOT (v_own OR v_me IS NOT DISTINCT FROM OLD.submitted_by) THEN
        RAISE EXCEPTION 'Only the employee or the submitter can withdraw a leave application'
          USING ERRCODE = 'insufficient_privilege';
      END IF;

    ELSE
      -- approved -> cancelled / curtailed
      IF NOT v_system AND NOT (hr.has_permission('leave', 'approve') AND hr.can_see_employee(NEW.employee_id)) THEN
        RAISE EXCEPTION 'Cancelling or curtailing leave needs approve on leave and the employee visible'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      IF NEW.status = 'cancelled' AND current_date >= OLD.from_date THEN
        RAISE EXCEPTION 'Leave application % has started (%); use curtail instead of cancel', OLD.id, OLD.from_date
          USING ERRCODE = 'check_violation';
      END IF;
      IF NEW.status = 'curtailed'
         AND (NEW.rejoined_on IS NULL OR NEW.rejoined_on < OLD.from_date + 1 OR NEW.rejoined_on > OLD.to_date) THEN
        RAISE EXCEPTION 'rejoined_on must be between % and %', OLD.from_date + 1, OLD.to_date
          USING ERRCODE = 'check_violation';
      END IF;
      NEW.decided_at := now();
    END IF;
  END IF;

  -- Days and submit rules (insert, and changes while open).
  IF v_rules THEN
    NEW.days_x100 := hr.leave_days_x100(NEW.employee_id, NEW.leave_type_id, NEW.from_date, NEW.to_date);
    IF v_type.gender_rule <> 'any' AND v_gender IS DISTINCT FROM v_type.gender_rule THEN
      RAISE EXCEPTION 'Leave type % is for % employees only (gender rule)', v_type.leave_code, v_type.gender_rule
        USING ERRCODE = 'check_violation';
    END IF;
    IF v_type.needs_certificate AND NEW.certificate_document_id IS NULL THEN
      RAISE EXCEPTION 'Leave type % needs a certificate document', v_type.leave_code
        USING ERRCODE = 'check_violation';
    END IF;
    IF v_type.max_days_per_spell IS NOT NULL AND NEW.days_x100 > v_type.max_days_per_spell * 100 THEN
      RAISE EXCEPTION 'Leave type % allows at most % days in one spell', v_type.leave_code, v_type.max_days_per_spell
        USING ERRCODE = 'check_violation';
    END IF;
    IF v_type.max_times_in_service IS NOT NULL THEN
      SELECT count(*) INTO v_count
        FROM hr.leave_applications a
       WHERE a.employee_id = NEW.employee_id AND a.leave_type_id = NEW.leave_type_id
         AND a.status IN ('approved', 'curtailed') AND a.id <> NEW.id;
      IF v_count >= v_type.max_times_in_service THEN
        RAISE EXCEPTION 'Leave type % can be taken at most % times in service', v_type.leave_code,
          v_type.max_times_in_service
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
    IF NEW.charge_given_to IS NOT DISTINCT FROM NEW.employee_id THEN
      RAISE EXCEPTION 'Charge cannot be given to the employee on leave'
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_leave_application BEFORE INSERT OR UPDATE ON hr.leave_applications
  FOR EACH ROW EXECUTE FUNCTION hr.check_leave_application();

-- =====================================================================================
-- E. Encashment
-- =====================================================================================

CREATE TABLE hr.leave_encashments (
  id                  uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id         uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  leave_type_id       uuid        NOT NULL REFERENCES hr.leave_types (id) ON DELETE RESTRICT,
  encash_date         DATE        NOT NULL,
  balance_before_x100 INTEGER     NOT NULL,
  days_x100           INTEGER     NOT NULL CHECK (days_x100 > 0),
  basic_poisha        BIGINT      NOT NULL,
  amount_poisha       BIGINT      NOT NULL,
  currency_code       CHAR(3)     NOT NULL DEFAULT 'BDT',
  status              TEXT        NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'approved', 'cancelled')),
  created_by          uuid        NOT NULL DEFAULT hr.current_user_id()
                        REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  approved_by         uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  approved_at         timestamptz NULL,
  created_at          timestamptz NOT NULL DEFAULT now(),
  updated_at          timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX leave_encashments_employee_id_idx   ON hr.leave_encashments (employee_id);
CREATE INDEX leave_encashments_leave_type_id_idx ON hr.leave_encashments (leave_type_id);
CREATE INDEX leave_encashments_created_by_idx    ON hr.leave_encashments (created_by);
CREATE INDEX leave_encashments_approved_by_idx   ON hr.leave_encashments (approved_by);
-- Only one approved encashment per employee and leave type.
CREATE UNIQUE INDEX leave_encashments_one_approved_uq ON hr.leave_encashments (employee_id, leave_type_id)
  WHERE status = 'approved';
SELECT hr.attach_standard_triggers('hr.leave_encashments');

ALTER TABLE hr.leave_ledger
  ADD CONSTRAINT leave_ledger_encashment_id_fkey
  FOREIGN KEY (encashment_id) REFERENCES hr.leave_encashments (id) ON DELETE RESTRICT;
CREATE INDEX leave_ledger_encashment_id_idx ON hr.leave_ledger (encashment_id);

-- Insert: encashable type, draft, created_by = current user, create on leave and the
-- employee visible. draft -> approved: approve on leave, employee visible, not the
-- creator, balance on encash_date still >= days. draft -> cancelled: create or approve.
-- Approved and cancelled never change.
CREATE FUNCTION hr.check_leave_encashment() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system  boolean := current_user = 'rakub_owner';
  v_me      uuid    := hr.current_user_id();
  v_enc     boolean;
  v_changed text[];
BEGIN
  IF TG_OP = 'INSERT' THEN
    SELECT t.is_encashable INTO v_enc FROM hr.leave_types t WHERE t.id = NEW.leave_type_id;
    IF v_enc IS DISTINCT FROM true THEN
      RAISE EXCEPTION 'Leave type % is not encashable', NEW.leave_type_id
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.status <> 'draft' OR NEW.approved_by IS NOT NULL OR NEW.approved_at IS NOT NULL THEN
      RAISE EXCEPTION 'A new encashment must start as draft without approval data'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system THEN
      IF NEW.created_by IS DISTINCT FROM v_me THEN
        RAISE EXCEPTION 'created_by must be the current user'
          USING ERRCODE = 'check_violation';
      END IF;
      IF NOT (hr.has_permission('leave', 'create') AND hr.can_see_employee(NEW.employee_id)) THEN
        RAISE EXCEPTION 'Creating an encashment needs create on leave and the employee visible'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
    END IF;
    RETURN NEW;
  END IF;

  IF OLD.status <> 'draft' THEN
    RAISE EXCEPTION 'Encashment % is %; it can no longer change', OLD.id, OLD.status
      USING ERRCODE = 'check_violation';
  END IF;
  IF NEW.status NOT IN ('approved', 'cancelled') THEN
    RAISE EXCEPTION 'An encashment can only go from draft to approved or cancelled'
      USING ERRCODE = 'check_violation';
  END IF;
  SELECT array_agg(n.key ORDER BY n.key) INTO v_changed
    FROM jsonb_each(to_jsonb(NEW)) AS n (key, value)
   WHERE (to_jsonb(OLD) -> n.key) IS DISTINCT FROM n.value
     AND n.key NOT IN ('updated_at', 'status', 'approved_by', 'approved_at');
  IF v_changed IS NOT NULL THEN
    RAISE EXCEPTION 'Encashment %: % cannot be changed', OLD.id, array_to_string(v_changed, ', ')
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.status = 'approved' THEN
    IF NOT v_system THEN
      IF NOT hr.has_permission('leave', 'approve') THEN
        RAISE EXCEPTION 'Approving an encashment needs approve on leave'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      IF NOT hr.can_see_employee(NEW.employee_id) THEN
        RAISE EXCEPTION 'Approving an encashment needs the employee visible'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      IF v_me IS NOT DISTINCT FROM OLD.created_by THEN
        RAISE EXCEPTION 'The creator cannot approve their own encashment'
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
    IF hr.leave_balance_x100(NEW.employee_id, NEW.leave_type_id, NEW.encash_date) < NEW.days_x100 THEN
      RAISE EXCEPTION 'Not enough balance on % to encash % (has %)', NEW.encash_date, NEW.days_x100,
        hr.leave_balance_x100(NEW.employee_id, NEW.leave_type_id, NEW.encash_date)
        USING ERRCODE = 'check_violation';
    END IF;
    NEW.approved_by := v_me;
    NEW.approved_at := now();
  ELSIF NOT v_system
        AND NOT ((hr.has_permission('leave', 'create') OR hr.has_permission('leave', 'approve'))
                 AND hr.can_see_employee(NEW.employee_id)) THEN
    RAISE EXCEPTION 'Cancelling an encashment needs create or approve on leave and the employee visible'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_leave_encashment BEFORE INSERT OR UPDATE ON hr.leave_encashments
  FOR EACH ROW EXECUTE FUNCTION hr.check_leave_encashment();

-- On approve: the 'encashed' debit. SECURITY DEFINER (ledger rows of this kind are
-- written only by the system); trg_20 has checked the approver.
CREATE FUNCTION hr.leave_encashment_effects() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
BEGIN
  INSERT INTO hr.leave_ledger (employee_id, leave_type_id, entry_date, entry_kind, entry_side, days_x100,
                               encashment_id, remarks)
  VALUES (NEW.employee_id, NEW.leave_type_id, NEW.encash_date, 'encashed', 'debit', NEW.days_x100,
          NEW.id, 'Leave encashment');
  RETURN NULL;
END
$$;

CREATE TRIGGER trg_40_leave_encashment_effects AFTER UPDATE ON hr.leave_encashments
  FOR EACH ROW WHEN (OLD.status = 'draft' AND NEW.status = 'approved')
  EXECUTE FUNCTION hr.leave_encashment_effects();

-- earned_full balance on the date; days = least(balance, leave_encashment_max_days x 100);
-- basic from hr.pay_on; amount = basic x days / (100 x leave_encashment_divisor_days),
-- rounded half up to whole poisha. Creates a draft. SECURITY DEFINER: checks create on
-- leave and the employee's office in scope first.
CREATE FUNCTION hr.propose_leave_encashment(p_employee_id uuid, p_encash_date date) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_office uuid;
  v_type   uuid;
  v_bal    integer;
  v_days   integer;
  v_basic  bigint;
  v_div    bigint;
  v_id     uuid;
BEGIN
  IF NOT hr.has_permission('leave', 'create') THEN
    RAISE EXCEPTION 'Proposing an encashment needs create on leave'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT COALESCE(e.current_office_id, e.appointed_office_id) INTO v_office
    FROM hr.employees e WHERE e.id = p_employee_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Employee % does not exist', p_employee_id
      USING ERRCODE = 'no_data_found';
  END IF;
  IF NOT hr.can_see_office(v_office) THEN
    RAISE EXCEPTION 'Proposing an encashment needs the employee''s office in your scope'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_encash_date IS NULL THEN
    RAISE EXCEPTION 'propose_leave_encashment: the encashment date is required'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;

  SELECT id INTO v_type FROM hr.leave_types WHERE leave_code = 'earned_full';
  IF v_type IS NULL THEN
    RAISE EXCEPTION 'Leave type earned_full does not exist'
      USING ERRCODE = 'no_data_found';
  END IF;
  v_bal := hr.leave_balance_x100(p_employee_id, v_type, p_encash_date);
  IF v_bal <= 0 THEN
    RAISE EXCEPTION 'No earned leave balance to encash on % (balance %)', p_encash_date, v_bal
      USING ERRCODE = 'check_violation';
  END IF;
  v_days := least(v_bal, hr.param('leave_encashment_max_days', p_encash_date)::integer * 100);

  v_basic := (hr.pay_on(p_employee_id, p_encash_date)).basic_poisha;
  IF v_basic IS NULL THEN
    RAISE EXCEPTION 'The employee has no issued pay fixation valid on %', p_encash_date
      USING ERRCODE = 'check_violation';
  END IF;
  v_div := 100 * hr.param('leave_encashment_divisor_days', p_encash_date)::bigint;

  INSERT INTO hr.leave_encashments (employee_id, leave_type_id, encash_date, balance_before_x100, days_x100,
                                    basic_poisha, amount_poisha)
  VALUES (p_employee_id, v_type, p_encash_date, v_bal, v_days, v_basic,
          (v_basic * v_days * 2 + v_div) / (2 * v_div))
  RETURNING id INTO v_id;
  RETURN v_id;
END
$$;

-- =====================================================================================
-- F. Attendance integration
-- =====================================================================================

-- The rules of 014's hr.process_attendance, unchanged, plus:
--   rule 0 (before rule 1): an approved leave covering the date (approved, or curtailed
--     with the date before rejoined_on) -> 'leave', no times, all minutes 0;
--   p_employee_id: when given, only that employee is processed.
-- No permission check and no grant: called by hr.process_attendance (which checks) and
-- hr.process_attendance_employee (internal).
CREATE FUNCTION hr.process_attendance_core(p_date date, p_office_id uuid, p_employee_id uuid)
RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_day_start timestamptz;
  v_day_end   timestamptz;
  v_off       boolean;
  v_ot        integer;
  v_half      integer;
  v_general   uuid;
  v_rows      integer;
BEGIN
  v_day_start := (p_date::timestamp) AT TIME ZONE 'Asia/Dhaka';
  v_day_end   := ((p_date + 1)::timestamp) AT TIME ZONE 'Asia/Dhaka';
  v_off       := hr.is_weekly_off(p_date);
  v_ot        := hr.param('overtime_after_minutes', p_date)::integer;
  v_half      := hr.param('attendance_min_minutes_half_day', p_date)::integer;
  SELECT id INTO v_general FROM hr.shifts WHERE shift_code = 'general';
  IF v_general IS NULL THEN
    RAISE EXCEPTION 'Shift ''general'' does not exist (run the attendance seed)'
      USING ERRCODE = 'no_data_found';
  END IF;

  WITH pop AS (
    SELECT p.employee_id, p.office_id
      FROM hr.employee_postings p
      JOIN hr.employee_status_history sh
        ON sh.employee_id = p.employee_id
       AND sh.effective_from <= p_date AND (sh.effective_to IS NULL OR p_date < sh.effective_to)
      JOIN hr.employment_statuses st ON st.id = sh.status_id AND st.status_kind IN ('active', 'suspended')
     WHERE p.effective_from <= p_date AND (p.effective_to IS NULL OR p_date < p.effective_to)
       AND (p_employee_id IS NULL OR p.employee_id = p_employee_id)
       AND (p_office_id IS NULL
            OR p.office_id IN (SELECT d.id FROM hr.office_descendants(p_office_id) AS d (id)))
  ),
  hol AS (
    SELECT o.office_id, hr.is_holiday(o.office_id, p_date) AS is_hol
      FROM (SELECT DISTINCT office_id FROM pop) o
  ),
  base AS (
    SELECT b.employee_id, b.office_id, s.id AS shift_id,
           (p_date + s.start_time) AT TIME ZONE 'Asia/Dhaka' AS s_start,
           (p_date + s.end_time)   AT TIME ZONE 'Asia/Dhaka' AS s_end,
           s.late_grace_minutes AS late_grace, s.early_grace_minutes AS early_grace,
           (h.is_hol OR v_off) AS off_day, h.is_hol,
           lv.on_leave IS NOT NULL AS on_leave,
           ex.ex_status,
           coalesce(pu.n, 0) AS n, pu.fi,
           CASE WHEN pu.lo > pu.fi THEN pu.lo END AS lo,
           coalesce(pu.src, '{}') AS src
      FROM pop b
      JOIN hol h ON h.office_id = b.office_id
      LEFT JOIN LATERAL (
        SELECT o.shift_id FROM hr.employee_shift_overrides o
         WHERE o.employee_id = b.employee_id
           AND o.effective_from <= p_date AND (o.effective_to IS NULL OR p_date < o.effective_to)) ov ON true
      LEFT JOIN LATERAL (
        SELECT a.shift_id FROM hr.office_shift_assignments a
         WHERE a.office_id = b.office_id
           AND a.effective_from <= p_date AND (a.effective_to IS NULL OR p_date < a.effective_to)) oa ON true
      JOIN hr.shifts s ON s.id = coalesce(ov.shift_id, oa.shift_id, v_general)
      LEFT JOIN LATERAL (
        SELECT true AS on_leave
          FROM hr.leave_applications la
         WHERE la.employee_id = b.employee_id
           AND ((la.status = 'approved' AND la.from_date <= p_date AND la.to_date >= p_date)
                OR (la.status = 'curtailed' AND la.from_date <= p_date AND p_date < la.rejoined_on))
         LIMIT 1) lv ON true
      LEFT JOIN LATERAL (
        SELECT CASE x.exemption_kind WHEN 'tour' THEN 'tour' WHEN 'training' THEN 'training'
                                     ELSE 'official_duty' END AS ex_status
          FROM hr.attendance_exemptions x
         WHERE x.employee_id = b.employee_id AND x.approved_at IS NOT NULL
           AND x.from_date <= p_date AND x.to_date >= p_date
         ORDER BY CASE x.exemption_kind WHEN 'tour' THEN 1 WHEN 'training' THEN 2
                                        WHEN 'official_duty' THEN 3 ELSE 4 END
         LIMIT 1) ex ON true
      LEFT JOIN LATERAL (
        SELECT count(*) AS n, min(ap.punched_at) AS fi, max(ap.punched_at) AS lo,
               array_agg(DISTINCT ap.device_kind ORDER BY ap.device_kind) AS src
          FROM hr.attendance_punches ap
         WHERE ap.employee_id = b.employee_id AND ap.is_valid
           AND ap.punched_at >= v_day_start AND ap.punched_at < v_day_end) pu ON true
  ),
  mins AS (
    SELECT b.*,
           (b.on_leave OR b.ex_status IS NOT NULL) AS blocked,
           CASE WHEN b.n > 0 AND b.lo IS NOT NULL
                THEN floor(extract(epoch FROM (b.lo - b.fi)) / 60)::integer ELSE 0 END AS worked,
           CASE WHEN b.n > 0 AND b.fi > b.s_start + make_interval(mins => b.late_grace)
                THEN floor(extract(epoch FROM (b.fi - b.s_start)) / 60)::integer ELSE 0 END AS late_raw,
           CASE WHEN b.n > 0 AND b.lo IS NOT NULL AND b.lo < b.s_end - make_interval(mins => b.early_grace)
                THEN floor(extract(epoch FROM (b.s_end - b.lo)) / 60)::integer ELSE 0 END AS early_raw,
           CASE WHEN b.n > 0 AND b.lo IS NOT NULL
                     AND floor(extract(epoch FROM (b.lo - b.s_end)) / 60) >= v_ot
                THEN floor(extract(epoch FROM (b.lo - b.s_end)) / 60)::integer ELSE 0 END AS ot_raw
      FROM base b
  ),
  rows_out AS (
    SELECT m.employee_id, m.office_id, m.shift_id,
           CASE WHEN NOT m.blocked AND m.n > 0 THEN m.fi END                             AS first_in,
           CASE WHEN NOT m.blocked AND m.n > 0 THEN m.lo END                             AS last_out,
           CASE WHEN NOT m.blocked THEN m.worked ELSE 0 END                              AS worked_minutes,
           CASE WHEN NOT m.blocked AND NOT m.off_day THEN m.late_raw ELSE 0 END          AS late_minutes,
           CASE WHEN NOT m.blocked AND NOT m.off_day THEN m.early_raw ELSE 0 END         AS early_exit_minutes,
           CASE WHEN m.blocked THEN 0
                WHEN m.off_day THEN m.worked
                ELSE m.ot_raw END                                                        AS overtime_minutes,
           (NOT m.blocked AND m.n > 0 AND m.lo IS NULL)                                  AS missing_out,
           (NOT m.blocked AND m.n > 0 AND m.off_day)                                     AS holiday_work,
           CASE WHEN m.on_leave THEN 'leave'
                WHEN m.ex_status IS NOT NULL THEN m.ex_status
                WHEN m.off_day AND m.n = 0 THEN CASE WHEN m.is_hol THEN 'holiday' ELSE 'weekly_off' END
                WHEN m.off_day THEN 'present'
                WHEN m.n = 0 THEN 'absent'
                WHEN m.lo IS NOT NULL AND m.worked < v_half THEN 'half_day'
                WHEN m.late_raw > 0 THEN 'late'
                ELSE 'present' END                                                       AS day_status,
           CASE WHEN NOT m.blocked THEN m.src ELSE '{}'::text[] END                      AS sources
      FROM mins m
  )
  INSERT INTO hr.attendance_days AS ad
         (employee_id, att_date, office_id, shift_id, first_in, last_out, worked_minutes, late_minutes,
          early_exit_minutes, overtime_minutes, missing_out, holiday_work, day_status, sources,
          is_manual, processed_at)
  SELECT r.employee_id, p_date, r.office_id, r.shift_id, r.first_in, r.last_out, r.worked_minutes,
         r.late_minutes, r.early_exit_minutes, r.overtime_minutes, r.missing_out, r.holiday_work,
         r.day_status, r.sources, false, now()
    FROM rows_out r
  ON CONFLICT (employee_id, att_date) DO UPDATE
     SET office_id          = EXCLUDED.office_id,
         shift_id           = EXCLUDED.shift_id,
         first_in           = EXCLUDED.first_in,
         last_out           = EXCLUDED.last_out,
         worked_minutes     = EXCLUDED.worked_minutes,
         late_minutes       = EXCLUDED.late_minutes,
         early_exit_minutes = EXCLUDED.early_exit_minutes,
         overtime_minutes   = EXCLUDED.overtime_minutes,
         missing_out        = EXCLUDED.missing_out,
         holiday_work       = EXCLUDED.holiday_work,
         day_status         = EXCLUDED.day_status,
         sources            = EXCLUDED.sources,
         processed_at       = EXCLUDED.processed_at
   WHERE NOT ad.is_manual
     AND (ad.office_id, ad.shift_id, ad.first_in, ad.last_out, ad.worked_minutes, ad.late_minutes,
          ad.early_exit_minutes, ad.overtime_minutes, ad.missing_out, ad.holiday_work, ad.day_status,
          ad.sources)
         IS DISTINCT FROM
         (EXCLUDED.office_id, EXCLUDED.shift_id, EXCLUDED.first_in, EXCLUDED.last_out,
          EXCLUDED.worked_minutes, EXCLUDED.late_minutes, EXCLUDED.early_exit_minutes,
          EXCLUDED.overtime_minutes, EXCLUDED.missing_out, EXCLUDED.holiday_work, EXCLUDED.day_status,
          EXCLUDED.sources);
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  RETURN v_rows;
END
$$;

-- As in 014 (same checks), now through hr.process_attendance_core. CREATE OR REPLACE
-- keeps its EXECUTE grant to rakub_app.
CREATE OR REPLACE FUNCTION hr.process_attendance(p_date date, p_office_id uuid DEFAULT NULL) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
BEGIN
  IF p_date IS NULL THEN
    RAISE EXCEPTION 'process_attendance: the date is required'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF NOT hr.has_permission('attendance', 'edit') THEN
    RAISE EXCEPTION 'Processing attendance needs edit on attendance'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_office_id IS NULL THEN
    IF NOT hr.has_all_offices() THEN
      RAISE EXCEPTION 'Processing attendance for every office needs all-offices scope'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
  ELSIF NOT hr.can_see_office(p_office_id) THEN
    RAISE EXCEPTION 'Processing attendance needs the office in your scope'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN hr.process_attendance_core(p_date, p_office_id, NULL);
END
$$;

-- One employee, one day (internal; no grant). Used after leave decisions.
CREATE FUNCTION hr.process_attendance_employee(p_employee_id uuid, p_date date) RETURNS integer
LANGUAGE sql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  SELECT hr.process_attendance_core(p_date, NULL, p_employee_id)
$$;

-- After approve / cancel / curtail: the ledger row (balance types), then attendance is
-- processed again for that employee for every date from from_date to
-- least(to_date, today). SECURITY DEFINER; trg_20 has checked the caller.
--   approved  -> 'taken' debit of days_x100, entry_date = from_date;
--   cancelled -> 'reversal' credit of days_x100, entry_date = today;
--   curtailed -> 'reversal' credit of days_x100 - leave_days_x100(from_date,
--                rejoined_on - 1) when above 0, entry_date = rejoined_on.
CREATE FUNCTION hr.leave_application_effects() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_balance boolean;
  v_days    integer;
  v_d       date;
BEGIN
  SELECT t.has_balance INTO v_balance FROM hr.leave_types t WHERE t.id = NEW.leave_type_id;

  IF v_balance THEN
    IF NEW.status = 'approved' AND NEW.days_x100 > 0 THEN
      INSERT INTO hr.leave_ledger (employee_id, leave_type_id, entry_date, entry_kind, entry_side, days_x100,
                                   application_id, remarks)
      VALUES (NEW.employee_id, NEW.leave_type_id, NEW.from_date, 'taken', 'debit', NEW.days_x100,
              NEW.id, 'Leave approved');
    ELSIF NEW.status = 'cancelled' AND NEW.days_x100 > 0 THEN
      INSERT INTO hr.leave_ledger (employee_id, leave_type_id, entry_date, entry_kind, entry_side, days_x100,
                                   application_id, remarks)
      VALUES (NEW.employee_id, NEW.leave_type_id, current_date, 'reversal', 'credit', NEW.days_x100,
              NEW.id, 'Leave cancelled');
    ELSIF NEW.status = 'curtailed' THEN
      v_days := NEW.days_x100
              - hr.leave_days_x100(NEW.employee_id, NEW.leave_type_id, NEW.from_date, NEW.rejoined_on - 1);
      IF v_days > 0 THEN
        INSERT INTO hr.leave_ledger (employee_id, leave_type_id, entry_date, entry_kind, entry_side, days_x100,
                                     application_id, remarks)
        VALUES (NEW.employee_id, NEW.leave_type_id, NEW.rejoined_on, 'reversal', 'credit', v_days,
                NEW.id, 'Leave curtailed');
      END IF;
    END IF;
  END IF;

  FOR v_d IN SELECT g.d::date FROM generate_series(NEW.from_date, least(NEW.to_date, current_date),
                                                   interval '1 day') AS g (d) LOOP
    PERFORM hr.process_attendance_employee(NEW.employee_id, v_d);
  END LOOP;
  RETURN NULL;
END
$$;

CREATE TRIGGER trg_40_leave_application_effects AFTER UPDATE ON hr.leave_applications
  FOR EACH ROW WHEN (OLD.status IS DISTINCT FROM NEW.status
                     AND NEW.status IN ('approved', 'cancelled', 'curtailed'))
  EXECUTE FUNCTION hr.leave_application_effects();

-- =====================================================================================
-- C. Accrual
-- =====================================================================================

-- Monthly accrual for p_month (the 1st of a month that has ended). For each employee in
-- the caller's office scope with at least one duty day:
--   duty_days = days of the month with a posting and a status of kind active or
--     suspended, minus days covered by approved leave (approved, or curtailed before
--     rejoined_on) of any type;
--   per type with accrual_rule 'per_duty_days' and a balance:
--     credit = (duty_days x 200 + divisor) / (2 x divisor)   (x100, rounded half up),
--     capped at max_balance_days x 100 - balance on the last day (when set);
--     written only when > 0, entry_date = last day, period_key 'YYYY-MM'.
-- Returns every employee and type with the duty days and what was credited now (0 on a
-- rerun). Needs edit on leave.
CREATE FUNCTION hr.run_leave_accrual(p_month date)
RETURNS TABLE (employee_id uuid, leave_code text, duty_days integer, credited_x100 integer)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_end date;
  v_all boolean;
BEGIN
  IF NOT hr.has_permission('leave', 'edit') THEN
    RAISE EXCEPTION 'Running leave accrual needs edit on leave'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_month IS NULL OR extract(day FROM p_month) <> 1 THEN
    RAISE EXCEPTION 'run_leave_accrual: % is not the first day of a month', p_month
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF (p_month + interval '1 month')::date > current_date THEN
    RAISE EXCEPTION 'run_leave_accrual: the month starting % has not ended', p_month
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  v_end := (p_month + interval '1 month' - interval '1 day')::date;
  v_all := hr.has_all_offices();

  RETURN QUERY
  WITH on_duty AS (
    SELECT DISTINCT sh.employee_id, g.d::date AS d
      FROM hr.employee_status_history sh
      JOIN hr.employment_statuses st ON st.id = sh.status_id AND st.status_kind IN ('active', 'suspended')
      JOIN hr.employee_postings p
        ON p.employee_id = sh.employee_id
       AND p.effective_from <= v_end AND (p.effective_to IS NULL OR p.effective_to > p_month)
      CROSS JOIN LATERAL generate_series(
             greatest(p_month, sh.effective_from, p.effective_from),
             least(v_end, coalesce(sh.effective_to - 1, v_end), coalesce(p.effective_to - 1, v_end)),
             interval '1 day') AS g (d)
     WHERE sh.effective_from <= v_end AND (sh.effective_to IS NULL OR sh.effective_to > p_month)
  ),
  scoped AS (
    SELECT od.employee_id, od.d
      FROM on_duty od
      JOIN hr.employees e ON e.id = od.employee_id
     WHERE v_all OR COALESCE(e.current_office_id, e.appointed_office_id)
                      IN (SELECT s.id FROM hr.user_scope_offices() AS s (id))
  ),
  duty AS (
    SELECT sc.employee_id,
           count(*) FILTER (WHERE NOT EXISTS (
             SELECT 1 FROM hr.leave_applications la
              WHERE la.employee_id = sc.employee_id
                AND ((la.status = 'approved' AND la.from_date <= sc.d AND la.to_date >= sc.d)
                     OR (la.status = 'curtailed' AND la.from_date <= sc.d AND sc.d < la.rejoined_on))))::integer AS duty_days
      FROM scoped sc
     GROUP BY sc.employee_id
  ),
  calc AS (
    SELECT du.employee_id, t.id AS leave_type_id, t.leave_code, du.duty_days,
           CASE WHEN t.max_balance_days IS NULL
                THEN (du.duty_days * 200 + t.accrual_divisor) / (2 * t.accrual_divisor)
                ELSE least((du.duty_days * 200 + t.accrual_divisor) / (2 * t.accrual_divisor),
                           greatest(t.max_balance_days * 100
                                    - hr.leave_balance_x100(du.employee_id, t.id, v_end), 0))
           END AS credit
      FROM duty du
     CROSS JOIN hr.leave_types t
     WHERE t.accrual_rule = 'per_duty_days' AND t.has_balance AND t.is_active
  ),
  ins AS (
    INSERT INTO hr.leave_ledger (employee_id, leave_type_id, entry_date, entry_kind, entry_side, days_x100,
                                 period_key, remarks)
    SELECT c.employee_id, c.leave_type_id, v_end, 'accrual', 'credit', c.credit,
           to_char(p_month, 'YYYY-MM'), 'Monthly accrual'
      FROM calc c
     WHERE c.credit > 0
    ON CONFLICT (employee_id, leave_type_id, entry_kind, period_key) WHERE period_key IS NOT NULL DO NOTHING
    RETURNING employee_id, leave_type_id, days_x100
  )
  SELECT c.employee_id, c.leave_code, c.duty_days, coalesce(i.days_x100, 0)::integer
    FROM calc c
    LEFT JOIN ins i ON i.employee_id = c.employee_id AND i.leave_type_id = c.leave_type_id
   ORDER BY c.employee_id, c.leave_code;
END
$$;

-- Casual leave year. For employees in scope whose status on 1 January of p_year is of
-- kind active, for each type with accrual_rule 'per_calendar_year' and a balance:
--   lapse the balance on 31 December of p_year - 1 ('lapsed' debit, period_key
--   '<p_year-1> lapse', only when > 0), then credit annual_quota_days x 100 on 1 January
--   ('accrual', period_key '<p_year>'). Repeatable. Needs edit on leave.
CREATE FUNCTION hr.run_casual_leave_year(p_year smallint)
RETURNS TABLE (employee_id uuid, credited_x100 integer, lapsed_x100 integer)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
#variable_conflict use_column
DECLARE
  v_jan1  date;
  v_dec31 date;
  v_all   boolean;
BEGIN
  IF NOT hr.has_permission('leave', 'edit') THEN
    RAISE EXCEPTION 'Running the casual leave year needs edit on leave'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_year IS NULL THEN
    RAISE EXCEPTION 'run_casual_leave_year: the year is required'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  v_jan1  := make_date(p_year, 1, 1);
  v_dec31 := make_date(p_year - 1, 12, 31);
  v_all   := hr.has_all_offices();

  RETURN QUERY
  WITH pop AS (
    SELECT DISTINCT sh.employee_id
      FROM hr.employee_status_history sh
      JOIN hr.employment_statuses st ON st.id = sh.status_id AND st.status_kind = 'active'
      JOIN hr.employees e ON e.id = sh.employee_id
     WHERE sh.effective_from <= v_jan1 AND (sh.effective_to IS NULL OR v_jan1 < sh.effective_to)
       AND (v_all OR COALESCE(e.current_office_id, e.appointed_office_id)
                       IN (SELECT s.id FROM hr.user_scope_offices() AS s (id)))
  ),
  pairs AS (
    SELECT p.employee_id, t.id AS leave_type_id, t.annual_quota_days,
           hr.leave_balance_x100(p.employee_id, t.id, v_dec31) AS remaining
      FROM pop p
     CROSS JOIN hr.leave_types t
     WHERE t.accrual_rule = 'per_calendar_year' AND t.has_balance AND t.is_active
  ),
  lapse AS (
    INSERT INTO hr.leave_ledger (employee_id, leave_type_id, entry_date, entry_kind, entry_side, days_x100,
                                 period_key, remarks)
    SELECT pr.employee_id, pr.leave_type_id, v_dec31, 'lapsed', 'debit', pr.remaining,
           (p_year - 1)::text || ' lapse', 'Year-end lapse'
      FROM pairs pr
     WHERE pr.remaining > 0
    ON CONFLICT (employee_id, leave_type_id, entry_kind, period_key) WHERE period_key IS NOT NULL DO NOTHING
    RETURNING employee_id, days_x100
  ),
  credit AS (
    INSERT INTO hr.leave_ledger (employee_id, leave_type_id, entry_date, entry_kind, entry_side, days_x100,
                                 period_key, remarks)
    SELECT pr.employee_id, pr.leave_type_id, v_jan1, 'accrual', 'credit', pr.annual_quota_days * 100,
           p_year::text, 'Yearly credit'
      FROM pairs pr
    ON CONFLICT (employee_id, leave_type_id, entry_kind, period_key) WHERE period_key IS NOT NULL DO NOTHING
    RETURNING employee_id, days_x100
  )
  SELECT p.employee_id,
         coalesce((SELECT sum(c.days_x100) FROM credit c WHERE c.employee_id = p.employee_id), 0)::integer,
         coalesce((SELECT sum(l.days_x100) FROM lapse l  WHERE l.employee_id = p.employee_id), 0)::integer
    FROM pop p
   ORDER BY p.employee_id;
END
$$;

-- Casual credit for the joining year: annual_quota_days x whole months from the joining
-- date to 31 December (the joining month counts only when joining on the 1st) / 12,
-- rounded down to whole days; 'accrual', entry_date = joining date, period_key = the
-- joining year (so the year run does not credit that year again). Internal (no grant):
-- called by hr.appointment_join, which has checked the caller. Returns the days x100
-- credited.
CREATE FUNCTION hr.credit_casual_on_joining(p_employee_id uuid) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_join   date;
  v_months integer;
  v_total  integer := 0;
  v_rows   integer;
  r        record;
BEGIN
  SELECT e.joining_date INTO v_join FROM hr.employees e WHERE e.id = p_employee_id;
  IF v_join IS NULL THEN
    RETURN 0;
  END IF;
  v_months := 12 - extract(month FROM v_join)::integer + CASE WHEN extract(day FROM v_join) = 1 THEN 1 ELSE 0 END;

  FOR r IN
    SELECT t.id, (t.annual_quota_days * v_months / 12) * 100 AS credit
      FROM hr.leave_types t
     WHERE t.accrual_rule = 'per_calendar_year' AND t.has_balance AND t.is_active
  LOOP
    CONTINUE WHEN r.credit <= 0;
    INSERT INTO hr.leave_ledger (employee_id, leave_type_id, entry_date, entry_kind, entry_side, days_x100,
                                 period_key, remarks)
    VALUES (p_employee_id, r.id, v_join, 'accrual', 'credit', r.credit,
            extract(year FROM v_join)::integer::text, 'Credit on joining')
    ON CONFLICT (employee_id, leave_type_id, entry_kind, period_key) WHERE period_key IS NOT NULL DO NOTHING;
    GET DIAGNOSTICS v_rows = ROW_COUNT;
    IF v_rows > 0 THEN
      v_total := v_total + r.credit;
    END IF;
  END LOOP;
  RETURN v_total;
END
$$;

-- As in 008 (body unchanged), plus the casual credit for the joining year.
CREATE OR REPLACE FUNCTION hr.appointment_join() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_emp hr.employees%ROWTYPE;
BEGIN
  IF NOT hr.has_permission('service_events', 'edit') THEN
    RAISE EXCEPTION 'Joining appointment % needs edit permission on service_events', NEW.id
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NEW.employee_id IS NULL OR NEW.joined_on IS NULL THEN
    RAISE EXCEPTION 'Joining appointment % needs employee_id and joined_on', NEW.id
      USING ERRCODE = 'check_violation';
  END IF;
  SELECT * INTO v_emp FROM hr.employees WHERE id = NEW.employee_id;
  IF NOT (hr.can_see_office(COALESCE(v_emp.current_office_id, v_emp.appointed_office_id))
          OR hr.can_see_office(NEW.office_id)) THEN
    RAISE EXCEPTION 'Joining appointment % needs the employee or the place of posting in your scope', NEW.id
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF v_emp.appointed_office_id IS DISTINCT FROM NEW.office_id THEN
    RAISE EXCEPTION 'The employee''s appointed office differs from the appointment''s place of posting'
      USING ERRCODE = 'check_violation';
  END IF;
  IF NEW.joined_on < NEW.order_date THEN
    RAISE EXCEPTION 'joined_on % is before the order date %', NEW.joined_on, NEW.order_date
      USING ERRCODE = 'check_violation';
  END IF;

  IF v_emp.joining_date IS DISTINCT FROM NEW.joined_on THEN
    UPDATE hr.employees SET joining_date = NEW.joined_on WHERE id = NEW.employee_id;
  END IF;
  INSERT INTO hr.employee_postings (employee_id, office_id, department_id, designation_id, post_id,
                                    source, order_no, order_date, effective_from)
  VALUES (NEW.employee_id, NEW.office_id, NEW.department_id, NEW.designation_id, NEW.post_id,
          'appointment', NEW.order_no, NEW.order_date, NEW.joined_on);
  INSERT INTO hr.employee_status_history (employee_id, status_id, order_no, effective_from)
  SELECT NEW.employee_id, s.id, NEW.order_no, NEW.joined_on
    FROM hr.employment_statuses s WHERE s.status_code = 'employed';
  INSERT INTO hr.employee_class_history (employee_id, class_id, order_no, effective_from)
  VALUES (NEW.employee_id, NEW.class_id, NEW.order_no, NEW.joined_on);

  PERFORM hr.credit_casual_on_joining(NEW.employee_id);

  PERFORM hr.refresh_employee_current(current_date, NEW.employee_id);
  RETURN NEW;
END
$$;

-- =====================================================================================
-- G. Views (RLS applies through security_invoker)
-- =====================================================================================

-- Balance today per employee and balance type that has ledger rows.
CREATE VIEW hr.v_leave_balances WITH (security_invoker = true) AS
SELECT b.employee_id,
       e.employee_no,
       nm.name_en              AS employee_name_en,
       b.leave_type_id,
       t.leave_code,
       t.name_en               AS leave_type_name_en,
       b.balance_x100,
       CASE WHEN b.balance_x100 < 0 THEN '-' ELSE '' END
         || (abs(b.balance_x100) / 100)::text || '.' || lpad((abs(b.balance_x100) % 100)::text, 2, '0')
                               AS balance_text
  FROM (SELECT l.employee_id, l.leave_type_id,
               sum(CASE l.entry_side WHEN 'credit' THEN l.days_x100 ELSE -l.days_x100 END)::integer AS balance_x100
          FROM hr.leave_ledger l
         WHERE l.entry_date <= current_date
         GROUP BY l.employee_id, l.leave_type_id) b
  JOIN hr.employees e   ON e.id = b.employee_id
  JOIN hr.leave_types t ON t.id = b.leave_type_id
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = e.id
        AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to);

CREATE VIEW hr.v_leave_applications WITH (security_invoker = true) AS
SELECT a.id                    AS application_id,
       a.employee_id,
       e.employee_no,
       nm.name_en              AS employee_name_en,
       t.leave_code,
       t.name_en               AS leave_type_name_en,
       a.from_date,
       a.to_date,
       a.days_x100,
       a.status,
       a.rejoined_on,
       su.display_name         AS submitted_by_name,
       rc.display_name         AS recommended_by_name,
       ap.display_name         AS approved_by_name,
       a.decided_at,
       a.created_at
  FROM hr.leave_applications a
  JOIN hr.employees e   ON e.id = a.employee_id
  JOIN hr.leave_types t ON t.id = a.leave_type_id
  LEFT JOIN hr.app_users su ON su.id = a.submitted_by
  LEFT JOIN hr.app_users rc ON rc.id = a.recommended_by
  LEFT JOIN hr.app_users ap ON ap.id = a.approved_by
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = e.id
        AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to);

-- Approved and curtailed leave (a curtailed leave ends the day before rejoined_on).
CREATE VIEW hr.v_leave_history WITH (security_invoker = true) AS
SELECT a.id                    AS application_id,
       a.employee_id,
       e.employee_no,
       nm.name_en              AS employee_name_en,
       t.leave_code,
       t.name_en               AS leave_type_name_en,
       a.from_date,
       CASE WHEN a.status = 'curtailed' THEN a.rejoined_on - 1 ELSE a.to_date END AS to_date,
       CASE WHEN a.status = 'curtailed'
            THEN hr.leave_days_x100(a.employee_id, a.leave_type_id, a.from_date, a.rejoined_on - 1)
            ELSE a.days_x100 END AS days_x100,
       a.status,
       t.pay_rule,
       CASE t.pay_rule WHEN 'full' THEN 'with pay' WHEN 'half' THEN 'half pay' ELSE 'without pay' END AS pay_rule_text
  FROM hr.leave_applications a
  JOIN hr.employees e   ON e.id = a.employee_id
  JOIN hr.leave_types t ON t.id = a.leave_type_id
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = e.id
        AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to)
 WHERE a.status IN ('approved', 'curtailed');

-- Per employee and calendar month: days x100 (counted with hr.leave_days_x100, only
-- inside the month) of approved leave whose pay_rule is 'none' and 'half'. Payroll
-- reads this.
CREATE VIEW hr.v_monthly_unpaid_leave WITH (security_invoker = true) AS
WITH lv AS (
  SELECT a.employee_id, a.leave_type_id, t.pay_rule, a.from_date,
         CASE WHEN a.status = 'curtailed' THEN a.rejoined_on - 1 ELSE a.to_date END AS end_date
    FROM hr.leave_applications a
    JOIN hr.leave_types t ON t.id = a.leave_type_id
   WHERE a.status IN ('approved', 'curtailed') AND t.pay_rule IN ('none', 'half')
),
parts AS (
  SELECT lv.employee_id, lv.pay_rule,
         m.ms::date AS month_start,
         hr.leave_days_x100(lv.employee_id, lv.leave_type_id,
                            greatest(lv.from_date, m.ms::date),
                            least(lv.end_date, (m.ms + interval '1 month' - interval '1 day')::date)) AS days_x100
    FROM lv
   CROSS JOIN LATERAL generate_series(date_trunc('month', lv.from_date), date_trunc('month', lv.end_date),
                                      interval '1 month') AS m (ms)
   WHERE lv.end_date >= lv.from_date
)
SELECT extract(year FROM p.month_start)::integer  AS year,
       extract(month FROM p.month_start)::integer AS month,
       p.employee_id,
       e.employee_no,
       sum(CASE WHEN p.pay_rule = 'none' THEN p.days_x100 ELSE 0 END)::integer AS unpaid_days_x100,
       sum(CASE WHEN p.pay_rule = 'half' THEN p.days_x100 ELSE 0 END)::integer AS half_pay_days_x100
  FROM parts p
  JOIN hr.employees e ON e.id = p.employee_id
 GROUP BY p.month_start, p.employee_id, e.employee_no;

CREATE VIEW hr.v_leave_encashments WITH (security_invoker = true) AS
SELECT x.id                    AS encashment_id,
       x.employee_id,
       e.employee_no,
       nm.name_en              AS employee_name_en,
       t.leave_code,
       x.encash_date,
       x.balance_before_x100,
       x.days_x100,
       x.basic_poisha,
       x.amount_poisha,
       x.currency_code,
       x.status,
       cr.display_name         AS created_by_name,
       ap.display_name         AS approved_by_name,
       x.approved_at
  FROM hr.leave_encashments x
  JOIN hr.employees e   ON e.id = x.employee_id
  JOIN hr.leave_types t ON t.id = x.leave_type_id
  LEFT JOIN hr.app_users cr ON cr.id = x.created_by
  LEFT JOIN hr.app_users ap ON ap.id = x.approved_by
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = e.id
        AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to);

-- =====================================================================================
-- H. Row-level security
-- =====================================================================================

ALTER TABLE hr.leave_ledger       ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.leave_ledger       FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.leave_applications ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.leave_applications FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.leave_encashments  ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.leave_encashments  FORCE ROW LEVEL SECURITY;

CREATE POLICY owner_all ON hr.leave_ledger       FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.leave_applications FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.leave_encashments  FOR ALL TO rakub_owner USING (true) WITH CHECK (true);

-- Ledger: view and the employee visible, or own rows. Insert: approve and the employee
-- visible (the trigger allows only opening and adjustment). No update policy.
CREATE POLICY leave_ledger_select ON hr.leave_ledger FOR SELECT TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('leave', 'view')) AND hr.can_see_employee(employee_id))
         OR employee_id = (SELECT hr.current_employee_id()));
CREATE POLICY leave_ledger_insert ON hr.leave_ledger FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('leave', 'approve')) AND hr.can_see_employee(employee_id));

-- Applications: read as the ledger; insert by the employee themself or with create and
-- the employee visible; update by the employee themself or with edit or approve and the
-- employee visible (the trigger decides which step each may take).
CREATE POLICY leave_applications_select ON hr.leave_applications FOR SELECT TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('leave', 'view')) AND hr.can_see_employee(employee_id))
         OR employee_id = (SELECT hr.current_employee_id()));
CREATE POLICY leave_applications_insert ON hr.leave_applications FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (employee_id = (SELECT hr.current_employee_id())
              OR ((SELECT hr.has_permission('leave', 'create')) AND hr.can_see_employee(employee_id)));
CREATE POLICY leave_applications_update ON hr.leave_applications FOR UPDATE TO rakub_app, rakub_report
  USING (employee_id = (SELECT hr.current_employee_id())
         OR (((SELECT hr.has_permission('leave', 'edit')) OR (SELECT hr.has_permission('leave', 'approve')))
             AND hr.can_see_employee(employee_id)))
  WITH CHECK (employee_id = (SELECT hr.current_employee_id())
              OR (((SELECT hr.has_permission('leave', 'edit')) OR (SELECT hr.has_permission('leave', 'approve')))
                  AND hr.can_see_employee(employee_id)));

-- Encashments: read as the ledger; insert with create, update with create or approve,
-- both with the employee visible.
CREATE POLICY leave_encashments_select ON hr.leave_encashments FOR SELECT TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('leave', 'view')) AND hr.can_see_employee(employee_id))
         OR employee_id = (SELECT hr.current_employee_id()));
CREATE POLICY leave_encashments_insert ON hr.leave_encashments FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('leave', 'create')) AND hr.can_see_employee(employee_id));
CREATE POLICY leave_encashments_update ON hr.leave_encashments FOR UPDATE TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('leave', 'create')) OR (SELECT hr.has_permission('leave', 'approve')))
         AND hr.can_see_employee(employee_id))
  WITH CHECK (((SELECT hr.has_permission('leave', 'create')) OR (SELECT hr.has_permission('leave', 'approve')))
              AND hr.can_see_employee(employee_id));

-- =====================================================================================
-- Grants
-- =====================================================================================

-- Default privileges gave rakub_app INSERT and UPDATE on the views too; they are read-only.
REVOKE INSERT, UPDATE ON hr.v_leave_balances, hr.v_leave_applications, hr.v_leave_history,
                         hr.v_monthly_unpaid_leave, hr.v_leave_encashments FROM rakub_app;
GRANT SELECT ON hr.v_leave_balances, hr.v_leave_applications, hr.v_leave_history,
                hr.v_monthly_unpaid_leave, hr.v_leave_encashments TO rakub_app, rakub_report;

GRANT EXECUTE ON FUNCTION hr.leave_days_x100(uuid, uuid, date, date) TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.leave_balance_x100(uuid, uuid, date)    TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.run_leave_accrual(date)                 TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.run_casual_leave_year(smallint)         TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.propose_leave_encashment(uuid, date)    TO rakub_app;
-- hr.process_attendance keeps its grant. hr.credit_casual_on_joining,
-- hr.process_attendance_core, hr.process_attendance_employee and the trigger
-- functions: no grants.

SELECT hr.assert_rls_conventions();

COMMIT;
