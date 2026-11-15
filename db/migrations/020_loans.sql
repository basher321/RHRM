-- 020_loans.sql  (spec 20 - Employee loans (M21))
-- Run as rakub_owner (via db/tools/migrate.ps1).
-- Employee loans (house building, motorcycle, computer, other): loan types with ceilings,
-- applications with a snapshot of the employee's details, sanction by a second person,
-- disbursement, monthly interest, repayment and closure through an append-only loan
-- ledger; loan statement, balance statement and sanction letter views; outstanding
-- loans become deductions of a new retirement case and are settled when its gratuity is
-- paid.
-- Loan types and the number sequences: db/seed/020_loans.sql.
--
-- Money is whole poisha (BIGINT), rates are basis points (INTEGER). Rounding half up for
-- a >= 0 and b > 0 is (2a + b) / (2b) in integer division; 'ceil' is (a + b - 1) / b.
--
-- Actors:
--   own    - the employee linked to the current user (hr.current_employee_id());
--   system - current_user = rakub_owner, i.e. inside the SECURITY DEFINER functions of
--            this migration; they check the caller's permission themselves. Business
--            rules apply to the system too.
--
-- Replaces one earlier function (as the spec requires):
--   hr.propose_retirement_case (019): body unchanged, then one 'loan' deduction line per
--   disbursed loan of the employee with a balance on service_to.
--
-- NOT YET IN THIS MIGRATION (spec 20 F, last item): CREATE OR REPLACE
-- hr.v_retired_liabilities with a 'source' column and loan rows. That view is created by
-- step 17, which is not built yet; its exact column list must be copied from step 17's
-- definition, so the change cannot be written before step 17 exists.
--
-- Concurrency: every ledger insert takes a transaction advisory lock on the loan
-- ('loan:' || id); applications take one on (employee, loan type) for the one-open rule.
--
-- RLS recursion: policies call hr.can_see_employee / hr.current_employee_id (read
-- employees, app_users) and hr.has_permission (SECURITY DEFINER). The ledger policy looks
-- up hr.loans; loans never read back into the ledger in a policy.

BEGIN;

-- =====================================================================================
-- A. Loan types
-- =====================================================================================

CREATE TABLE hr.loan_types (
  id                    uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  loan_type_code        TEXT        NOT NULL UNIQUE,
  name_en               TEXT        NOT NULL,
  name_bn               TEXT        NULL,
  default_interest_bps  INTEGER     NOT NULL CHECK (default_interest_bps BETWEEN 0 AND 5000),
  ceiling_poisha        BIGINT      NOT NULL CHECK (ceiling_poisha > 0),
  currency_code         CHAR(3)     NOT NULL DEFAULT 'BDT',
  ceiling_basic_months  SMALLINT    NULL CHECK (ceiling_basic_months > 0),
  max_installments      SMALLINT    NOT NULL CHECK (max_installments > 0),
  requires_confirmation BOOLEAN     NOT NULL DEFAULT true,
  is_provisional        BOOLEAN     NOT NULL DEFAULT true,
  is_active             BOOLEAN     NOT NULL DEFAULT true,
  sort_order            SMALLINT    NOT NULL DEFAULT 100,
  created_at            timestamptz NOT NULL DEFAULT now(),
  updated_at            timestamptz NOT NULL DEFAULT now()
);
SELECT hr.attach_standard_triggers('hr.loan_types');

-- The type's ceiling, or least(ceiling, basic x ceiling_basic_months) when months are
-- set (basic from hr.pay_on on p_as_of; error when there is none). RLS applies.
CREATE FUNCTION hr.loan_ceiling(p_employee_id uuid, p_loan_type_id uuid, p_as_of date) RETURNS bigint
LANGUAGE plpgsql STABLE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_type  hr.loan_types%ROWTYPE;
  v_basic bigint;
BEGIN
  SELECT * INTO v_type FROM hr.loan_types t WHERE t.id = p_loan_type_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Loan type % does not exist', p_loan_type_id
      USING ERRCODE = 'no_data_found';
  END IF;
  IF v_type.ceiling_basic_months IS NULL THEN
    RETURN v_type.ceiling_poisha;
  END IF;
  v_basic := (hr.pay_on(p_employee_id, p_as_of)).basic_poisha;
  IF v_basic IS NULL THEN
    RAISE EXCEPTION 'The employee has no issued pay fixation valid on %', p_as_of
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN least(v_type.ceiling_poisha, v_basic * v_type.ceiling_basic_months);
END
$$;

-- =====================================================================================
-- B. Applications
-- =====================================================================================

CREATE TABLE hr.loan_applications (
  id                      uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  application_no          TEXT        NOT NULL UNIQUE,      -- from loan_application_no when empty
  employee_id             uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  loan_type_id            uuid        NOT NULL REFERENCES hr.loan_types (id) ON DELETE RESTRICT,
  applied_on              DATE        NOT NULL,
  -- Snapshot, set by trigger on insert:
  designation_id          uuid        NOT NULL REFERENCES hr.designations (id) ON DELETE RESTRICT,
  office_id               uuid        NOT NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  date_of_birth           DATE        NOT NULL,
  confirmation_date       DATE        NULL,
  retirement_date         DATE        NOT NULL,
  basic_poisha            BIGINT      NOT NULL,
  ceiling_poisha          BIGINT      NOT NULL,
  currency_code           CHAR(3)     NOT NULL DEFAULT 'BDT',
  requested_amount_poisha BIGINT      NOT NULL CHECK (requested_amount_poisha > 0),
  requested_installments  SMALLINT    NOT NULL CHECK (requested_installments > 0),
  others_text             TEXT        NULL,
  status                  TEXT        NOT NULL DEFAULT 'submitted'
                            CHECK (status IN ('submitted', 'sanctioned', 'rejected', 'withdrawn')),
  submitted_by            uuid        NOT NULL DEFAULT hr.current_user_id()
                            REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  decided_by              uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  decided_at              timestamptz NULL,
  reject_reason           TEXT        NULL,
  created_at              timestamptz NOT NULL DEFAULT now(),
  updated_at              timestamptz NOT NULL DEFAULT now(),
  CHECK (status <> 'rejected' OR reject_reason IS NOT NULL)
);
-- Also serves the employee_id foreign key.
CREATE INDEX loan_applications_employee_type_idx  ON hr.loan_applications (employee_id, loan_type_id);
CREATE INDEX loan_applications_loan_type_id_idx   ON hr.loan_applications (loan_type_id);
CREATE INDEX loan_applications_designation_id_idx ON hr.loan_applications (designation_id);
CREATE INDEX loan_applications_office_id_idx      ON hr.loan_applications (office_id);
CREATE INDEX loan_applications_submitted_by_idx   ON hr.loan_applications (submitted_by);
CREATE INDEX loan_applications_decided_by_idx     ON hr.loan_applications (decided_by);
SELECT hr.attach_standard_triggers('hr.loan_applications');

-- =====================================================================================
-- C. Loans (sanction)
-- =====================================================================================

CREATE TABLE hr.loans (
  id                       uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  loan_no                  TEXT        NOT NULL UNIQUE,      -- from loan_no when empty
  application_id           uuid        NOT NULL UNIQUE REFERENCES hr.loan_applications (id) ON DELETE RESTRICT,
  employee_id              uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  loan_type_id             uuid        NOT NULL REFERENCES hr.loan_types (id) ON DELETE RESTRICT,
  sanction_date            DATE        NOT NULL,
  sanctioned_amount_poisha BIGINT      NOT NULL CHECK (sanctioned_amount_poisha > 0),
  currency_code            CHAR(3)     NOT NULL DEFAULT 'BDT',
  interest_bps             INTEGER     NOT NULL CHECK (interest_bps BETWEEN 0 AND 5000),  -- default by trigger
  installments             SMALLINT    NOT NULL CHECK (installments > 0),
  installment_poisha       BIGINT      NOT NULL,                                          -- set by trigger
  first_installment_month  DATE        NOT NULL CHECK (extract(day FROM first_installment_month) = 1),
  last_installment_month   DATE        NOT NULL,                                          -- set by trigger
  others_text              TEXT        NULL,
  letter_document_id       uuid        NULL REFERENCES hr.documents (id) ON DELETE RESTRICT,
  disbursed_on             DATE        NULL,
  status                   TEXT        NOT NULL DEFAULT 'draft'
                             CHECK (status IN ('draft', 'sanctioned', 'disbursed', 'closed', 'cancelled')),
  created_by               uuid        NOT NULL DEFAULT hr.current_user_id()
                             REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  sanctioned_by            uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  sanctioned_at            timestamptz NULL,
  created_at               timestamptz NOT NULL DEFAULT now(),
  updated_at               timestamptz NOT NULL DEFAULT now(),
  CHECK (status NOT IN ('disbursed', 'closed') OR disbursed_on IS NOT NULL)
);
CREATE INDEX loans_employee_id_idx        ON hr.loans (employee_id);
CREATE INDEX loans_loan_type_id_idx       ON hr.loans (loan_type_id);
CREATE INDEX loans_letter_document_id_idx ON hr.loans (letter_document_id);
CREATE INDEX loans_created_by_idx         ON hr.loans (created_by);
CREATE INDEX loans_sanctioned_by_idx      ON hr.loans (sanctioned_by);
CREATE INDEX loans_status_idx             ON hr.loans (status);
SELECT hr.attach_standard_triggers('hr.loans');

-- Application trigger (needs hr.loans for the one-open rule, so it is created here).
-- Insert: submitted without decision data; application_no from the sequence when empty;
-- snapshot of designation, office, date of birth, confirmation and retirement dates from
-- the employee, basic from hr.pay_on and ceiling from hr.loan_ceiling on applied_on.
-- Rules (insert and edits while submitted): employee status kind active; a type that
-- requires confirmation needs confirmation_date <= applied_on; requested amount <=
-- ceiling; requested installments <= max_installments; no other application of the same
-- employee and type that is not rejected or withdrawn, unless its loan is closed.
-- Transitions: submitted->sanctioned (system, when its loan is sanctioned),
-- submitted->rejected (approve on loans, not submitted_by; reject_reason),
-- submitted->withdrawn (the employee or the submitter). sanctioned, rejected and
-- withdrawn never change.
CREATE FUNCTION hr.check_loan_application() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system  boolean := current_user = 'rakub_owner';
  v_me      uuid    := hr.current_user_id();
  v_own     boolean;
  v_emp     hr.employees%ROWTYPE;
  v_type    hr.loan_types%ROWTYPE;
  v_kind    text;
  v_allowed text[];
  v_changed text[];
  v_rules   boolean := false;
BEGIN
  SELECT * INTO v_type FROM hr.loan_types t WHERE t.id = NEW.loan_type_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Loan type % does not exist', NEW.loan_type_id
      USING ERRCODE = 'foreign_key_violation';
  END IF;
  SELECT * INTO v_emp FROM hr.employees e WHERE e.id = NEW.employee_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Employee % does not exist or is not visible', NEW.employee_id
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  v_own := coalesce(hr.current_employee_id() = NEW.employee_id, false);

  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'submitted' OR NEW.decided_by IS NOT NULL OR NEW.decided_at IS NOT NULL
       OR NEW.reject_reason IS NOT NULL THEN
      RAISE EXCEPTION 'A new loan application must start as submitted without decision data'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system AND NEW.submitted_by IS DISTINCT FROM v_me THEN
      RAISE EXCEPTION 'submitted_by must be the current user'
        USING ERRCODE = 'check_violation';
    END IF;
    IF coalesce(btrim(NEW.application_no), '') = '' THEN
      NEW.application_no := hr.next_number('loan_application_no');
    END IF;
    IF v_emp.current_designation_id IS NULL THEN
      RAISE EXCEPTION 'Employee % has no current designation; the application cannot be filled', v_emp.employee_no
        USING ERRCODE = 'check_violation';
    END IF;
    NEW.designation_id    := v_emp.current_designation_id;
    NEW.office_id         := COALESCE(v_emp.current_office_id, v_emp.appointed_office_id);
    NEW.date_of_birth     := v_emp.date_of_birth;
    NEW.confirmation_date := v_emp.confirmation_date;
    NEW.retirement_date   := v_emp.retirement_date;
    NEW.basic_poisha      := (hr.pay_on(NEW.employee_id, NEW.applied_on)).basic_poisha;
    IF NEW.basic_poisha IS NULL THEN
      RAISE EXCEPTION 'Employee % has no issued pay fixation valid on %', v_emp.employee_no, NEW.applied_on
        USING ERRCODE = 'check_violation';
    END IF;
    NEW.ceiling_poisha    := hr.loan_ceiling(NEW.employee_id, NEW.loan_type_id, NEW.applied_on);
    v_rules := true;
  ELSE
    IF OLD.status IN ('sanctioned', 'rejected', 'withdrawn') THEN
      RAISE EXCEPTION 'Loan application % is %; it can no longer change', OLD.application_no, OLD.status
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.status = OLD.status THEN
      v_allowed := ARRAY['updated_at', 'requested_amount_poisha', 'requested_installments', 'others_text'];
    ELSIF NEW.status = 'sanctioned' THEN
      v_allowed := ARRAY['updated_at', 'status', 'decided_by', 'decided_at'];
    ELSIF NEW.status = 'rejected' THEN
      v_allowed := ARRAY['updated_at', 'status', 'reject_reason', 'decided_by', 'decided_at'];
    ELSIF NEW.status = 'withdrawn' THEN
      v_allowed := ARRAY['updated_at', 'status'];
    ELSE
      RAISE EXCEPTION 'A loan application cannot go from % to %', OLD.status, NEW.status
        USING ERRCODE = 'check_violation';
    END IF;
    SELECT array_agg(n.key ORDER BY n.key) INTO v_changed
      FROM jsonb_each(to_jsonb(NEW)) AS n (key, value)
     WHERE (to_jsonb(OLD) -> n.key) IS DISTINCT FROM n.value
       AND n.key <> ALL (v_allowed);
    IF v_changed IS NOT NULL THEN
      RAISE EXCEPTION 'Loan application % (% -> %): % cannot be changed', OLD.application_no, OLD.status,
        NEW.status, array_to_string(v_changed, ', ')
        USING ERRCODE = 'check_violation';
    END IF;

    IF NEW.status = OLD.status THEN
      IF NOT v_system AND NOT (v_own OR v_me IS NOT DISTINCT FROM OLD.submitted_by) THEN
        RAISE EXCEPTION 'Only the employee or the submitter can change a submitted loan application'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      v_rules := true;
    ELSIF NEW.status = 'sanctioned' THEN
      IF NOT v_system THEN
        RAISE EXCEPTION 'A loan application becomes sanctioned only when its loan is sanctioned'
          USING ERRCODE = 'check_violation';
      END IF;
    ELSIF NEW.status = 'rejected' THEN
      IF NOT v_system THEN
        IF NOT hr.has_permission('loans', 'approve') THEN
          RAISE EXCEPTION 'Rejecting a loan application needs approve on loans'
            USING ERRCODE = 'insufficient_privilege';
        END IF;
        IF NOT hr.can_see_employee(NEW.employee_id) THEN
          RAISE EXCEPTION 'Rejecting a loan application needs the employee visible'
            USING ERRCODE = 'insufficient_privilege';
        END IF;
        IF v_me IS NOT DISTINCT FROM OLD.submitted_by THEN
          RAISE EXCEPTION 'The submitter cannot reject their own loan application'
            USING ERRCODE = 'check_violation';
        END IF;
      END IF;
      IF coalesce(btrim(NEW.reject_reason), '') = '' THEN
        RAISE EXCEPTION 'Rejecting a loan application needs a reject_reason'
          USING ERRCODE = 'check_violation';
      END IF;
      NEW.decided_by := v_me;
      NEW.decided_at := now();
    ELSIF NEW.status = 'withdrawn' THEN
      IF NOT v_system AND NOT (v_own OR v_me IS NOT DISTINCT FROM OLD.submitted_by) THEN
        RAISE EXCEPTION 'Only the employee or the submitter can withdraw a loan application'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
    END IF;
  END IF;

  -- Rules ----------------------------------------------------------------------------
  IF v_rules THEN
    SELECT s.status_kind INTO v_kind FROM hr.employment_statuses s WHERE s.id = v_emp.current_status_id;
    IF v_kind IS DISTINCT FROM 'active' THEN
      RAISE EXCEPTION 'A loan application needs an employee whose status is active (status kind %)', v_kind
        USING ERRCODE = 'check_violation';
    END IF;
    IF v_type.requires_confirmation
       AND (NEW.confirmation_date IS NULL OR NEW.confirmation_date > NEW.applied_on) THEN
      RAISE EXCEPTION 'Loan type % requires a confirmed employee (confirmation date %, applied on %)',
        v_type.loan_type_code, NEW.confirmation_date, NEW.applied_on
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.requested_amount_poisha > NEW.ceiling_poisha THEN
      RAISE EXCEPTION 'Requested amount % poisha is above the ceiling % poisha', NEW.requested_amount_poisha,
        NEW.ceiling_poisha
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.requested_installments > v_type.max_installments THEN
      RAISE EXCEPTION 'Requested installments % are more than the % allowed for %', NEW.requested_installments,
        v_type.max_installments, v_type.loan_type_code
        USING ERRCODE = 'check_violation';
    END IF;
    PERFORM pg_advisory_xact_lock(hashtext('loan_open:' || NEW.employee_id::text || ':' || NEW.loan_type_id::text));
    IF EXISTS (SELECT 1
                 FROM hr.loan_applications a
                WHERE a.employee_id = NEW.employee_id
                  AND a.loan_type_id = NEW.loan_type_id
                  AND a.id <> NEW.id
                  AND a.status NOT IN ('rejected', 'withdrawn')
                  AND NOT EXISTS (SELECT 1 FROM hr.loans l
                                   WHERE l.application_id = a.id AND l.status = 'closed')) THEN
      RAISE EXCEPTION 'Employee % already has an open % loan or application', v_emp.employee_no, v_type.loan_type_code
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_loan_application BEFORE INSERT OR UPDATE ON hr.loan_applications
  FOR EACH ROW EXECUTE FUNCTION hr.check_loan_application();

-- Insert: draft without sanction or disbursement data; the application must be
-- submitted; employee and loan type come from the application; interest_bps defaults
-- to the type's rate; loan_no from the sequence when empty. installment_poisha =
-- ceil(amount / installments); last_installment_month = first + (installments - 1)
-- months. Rules (insert, draft edits, sanction): amount <= the application's ceiling and
-- requested amount; installments <= max_installments; last_installment_month before the
-- month of the employee's retirement_date.
-- Transitions: draft->sanctioned (approve on loans, not created_by, employee visible),
-- draft->cancelled and sanctioned->cancelled (create or edit), sanctioned->disbursed
-- (edit; disbursed_on), disbursed->closed (system, balance 0). closed and cancelled
-- never change.
CREATE FUNCTION hr.check_loan() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system  boolean := current_user = 'rakub_owner';
  v_me      uuid    := hr.current_user_id();
  v_app     hr.loan_applications%ROWTYPE;
  v_type    hr.loan_types%ROWTYPE;
  v_retire  date;
  v_allowed text[];
  v_changed text[];
  v_rules   boolean := false;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'draft' OR NEW.sanctioned_by IS NOT NULL OR NEW.sanctioned_at IS NOT NULL
       OR NEW.disbursed_on IS NOT NULL THEN
      RAISE EXCEPTION 'A new loan must start as draft without sanction or disbursement data'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system AND NEW.created_by IS DISTINCT FROM v_me THEN
      RAISE EXCEPTION 'created_by must be the current user'
        USING ERRCODE = 'check_violation';
    END IF;
    SELECT * INTO v_app FROM hr.loan_applications a WHERE a.id = NEW.application_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Loan application % does not exist or is not visible', NEW.application_id
        USING ERRCODE = 'foreign_key_violation';
    END IF;
    IF v_app.status <> 'submitted' THEN
      RAISE EXCEPTION 'Loan application % is %; only a submitted application can get a loan',
        v_app.application_no, v_app.status
        USING ERRCODE = 'check_violation';
    END IF;
    IF (NEW.employee_id IS NOT NULL AND NEW.employee_id <> v_app.employee_id)
       OR (NEW.loan_type_id IS NOT NULL AND NEW.loan_type_id <> v_app.loan_type_id) THEN
      RAISE EXCEPTION 'The loan''s employee and type must be those of application %', v_app.application_no
        USING ERRCODE = 'check_violation';
    END IF;
    NEW.employee_id  := v_app.employee_id;
    NEW.loan_type_id := v_app.loan_type_id;
    IF NEW.interest_bps IS NULL THEN
      SELECT t.default_interest_bps INTO NEW.interest_bps FROM hr.loan_types t WHERE t.id = NEW.loan_type_id;
    END IF;
    IF coalesce(btrim(NEW.loan_no), '') = '' THEN
      NEW.loan_no := hr.next_number('loan_no');
    END IF;
    v_rules := true;
  ELSE
    IF OLD.status IN ('closed', 'cancelled') THEN
      RAISE EXCEPTION 'Loan % is %; it can no longer change', OLD.loan_no, OLD.status
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.status = OLD.status THEN
      IF OLD.status = 'draft' THEN
        v_allowed := ARRAY['updated_at', 'sanction_date', 'sanctioned_amount_poisha', 'interest_bps', 'installments',
                           'installment_poisha', 'first_installment_month', 'last_installment_month',
                           'others_text', 'letter_document_id'];
        v_rules := true;
      ELSE
        v_allowed := ARRAY['updated_at', 'letter_document_id'];
      END IF;
    ELSIF OLD.status = 'draft' AND NEW.status = 'sanctioned' THEN
      v_allowed := ARRAY['updated_at', 'status', 'sanctioned_by', 'sanctioned_at', 'letter_document_id'];
      v_rules := true;
    ELSIF OLD.status IN ('draft', 'sanctioned') AND NEW.status = 'cancelled' THEN
      v_allowed := ARRAY['updated_at', 'status'];
    ELSIF OLD.status = 'sanctioned' AND NEW.status = 'disbursed' THEN
      v_allowed := ARRAY['updated_at', 'status', 'disbursed_on'];
    ELSIF OLD.status = 'disbursed' AND NEW.status = 'closed' THEN
      v_allowed := ARRAY['updated_at', 'status'];
    ELSE
      RAISE EXCEPTION 'A loan cannot go from % to %', OLD.status, NEW.status
        USING ERRCODE = 'check_violation';
    END IF;
    SELECT array_agg(n.key ORDER BY n.key) INTO v_changed
      FROM jsonb_each(to_jsonb(NEW)) AS n (key, value)
     WHERE (to_jsonb(OLD) -> n.key) IS DISTINCT FROM n.value
       AND n.key <> ALL (v_allowed);
    IF v_changed IS NOT NULL THEN
      RAISE EXCEPTION 'Loan % (% -> %): % cannot be changed', OLD.loan_no, OLD.status, NEW.status,
        array_to_string(v_changed, ', ')
        USING ERRCODE = 'check_violation';
    END IF;

    IF NEW.status = 'sanctioned' AND OLD.status = 'draft' THEN
      IF NOT v_system THEN
        IF NOT hr.has_permission('loans', 'approve') THEN
          RAISE EXCEPTION 'Sanctioning a loan needs approve on loans'
            USING ERRCODE = 'insufficient_privilege';
        END IF;
        IF NOT hr.can_see_employee(NEW.employee_id) THEN
          RAISE EXCEPTION 'Sanctioning a loan needs the employee visible'
            USING ERRCODE = 'insufficient_privilege';
        END IF;
        IF v_me IS NOT DISTINCT FROM OLD.created_by THEN
          RAISE EXCEPTION 'The creator cannot sanction their own loan'
            USING ERRCODE = 'check_violation';
        END IF;
      END IF;
      SELECT * INTO v_app FROM hr.loan_applications a WHERE a.id = NEW.application_id;
      IF v_app.status IS DISTINCT FROM 'submitted' THEN
        RAISE EXCEPTION 'Loan application % is %; the loan cannot be sanctioned', v_app.application_no, v_app.status
          USING ERRCODE = 'check_violation';
      END IF;
      NEW.sanctioned_by := v_me;
      NEW.sanctioned_at := now();
    ELSIF NEW.status = 'cancelled' THEN
      IF NOT v_system AND NOT (hr.has_permission('loans', 'create') OR hr.has_permission('loans', 'edit')) THEN
        RAISE EXCEPTION 'Cancelling a loan needs create or edit on loans'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
    ELSIF NEW.status = 'disbursed' THEN
      IF NOT v_system AND NOT hr.has_permission('loans', 'edit') THEN
        RAISE EXCEPTION 'Disbursing a loan needs edit on loans'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      IF NEW.disbursed_on IS NULL THEN
        RAISE EXCEPTION 'Disbursing a loan needs disbursed_on'
          USING ERRCODE = 'check_violation';
      END IF;
    ELSIF NEW.status = 'closed' THEN
      IF NOT v_system THEN
        RAISE EXCEPTION 'A loan is closed only by the system when its balance reaches 0'
          USING ERRCODE = 'check_violation';
      END IF;
      IF hr.loan_balance(NEW.id, 'infinity'::date) <> 0 THEN
        RAISE EXCEPTION 'Loan % still has a balance; it cannot be closed', NEW.loan_no
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
  END IF;

  -- Computed columns and rules -------------------------------------------------------
  IF v_rules THEN
    SELECT * INTO v_app FROM hr.loan_applications a WHERE a.id = NEW.application_id;
    SELECT * INTO v_type FROM hr.loan_types t WHERE t.id = NEW.loan_type_id;
    NEW.installment_poisha     := (NEW.sanctioned_amount_poisha + NEW.installments - 1) / NEW.installments;
    NEW.last_installment_month := (NEW.first_installment_month
                                   + make_interval(months => NEW.installments - 1))::date;
    IF NEW.sanctioned_amount_poisha > v_app.ceiling_poisha
       OR NEW.sanctioned_amount_poisha > v_app.requested_amount_poisha THEN
      RAISE EXCEPTION 'Sanctioned amount % poisha is above the ceiling % or the requested amount % poisha',
        NEW.sanctioned_amount_poisha, v_app.ceiling_poisha, v_app.requested_amount_poisha
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.installments > v_type.max_installments THEN
      RAISE EXCEPTION 'Installments % are more than the % allowed for %', NEW.installments,
        v_type.max_installments, v_type.loan_type_code
        USING ERRCODE = 'check_violation';
    END IF;
    SELECT e.retirement_date INTO v_retire FROM hr.employees e WHERE e.id = NEW.employee_id;
    IF NEW.last_installment_month >= date_trunc('month', v_retire)::date THEN
      RAISE EXCEPTION 'The last installment month % must be before the retirement month of %',
        NEW.last_installment_month, v_retire
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_loan BEFORE INSERT OR UPDATE ON hr.loans
  FOR EACH ROW EXECUTE FUNCTION hr.check_loan();

-- =====================================================================================
-- D. Loan ledger
-- =====================================================================================

CREATE TABLE hr.loan_ledger (
  id            uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  loan_id       uuid        NOT NULL REFERENCES hr.loans (id) ON DELETE RESTRICT,
  entry_date    DATE        NOT NULL,
  details       TEXT        NOT NULL,
  entry_kind    TEXT        NOT NULL
                  CHECK (entry_kind IN ('disbursement', 'interest', 'repayment', 'adjustment', 'final_settlement')),
  entry_side    TEXT        NOT NULL CHECK (entry_side IN ('debit', 'credit')),
  amount_poisha BIGINT      NOT NULL CHECK (amount_poisha > 0),
  currency_code CHAR(3)     NOT NULL DEFAULT 'BDT',
  interest_bps  INTEGER     NOT NULL,             -- the loan's rate when not given (trigger)
  period_key    TEXT        NULL,
  source        TEXT        NULL CHECK (source IN ('payroll', 'cash', 'bank', 'final_settlement', 'system')),
  reference     TEXT        NULL,
  remarks       TEXT        NULL,
  created_by    uuid        NOT NULL DEFAULT hr.current_user_id()
                  REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  created_at    timestamptz NOT NULL DEFAULT now(),
  -- Debits: disbursement, interest. Credits: repayment, final_settlement. Adjustment: either.
  CHECK ((entry_kind IN ('disbursement', 'interest') AND entry_side = 'debit')
      OR (entry_kind IN ('repayment', 'final_settlement') AND entry_side = 'credit')
      OR entry_kind = 'adjustment')
);
-- Also serves the loan_id foreign key; used by every balance.
CREATE INDEX loan_ledger_loan_date_idx  ON hr.loan_ledger (loan_id, entry_date);
CREATE INDEX loan_ledger_created_by_idx ON hr.loan_ledger (created_by);
CREATE UNIQUE INDEX loan_ledger_period_uq ON hr.loan_ledger (loan_id, entry_kind, period_key)
  WHERE period_key IS NOT NULL;
SELECT hr.attach_standard_triggers('hr.loan_ledger');

-- Debits minus credits with entry_date <= p_as_of (RLS applies).
CREATE FUNCTION hr.loan_balance(p_loan_id uuid, p_as_of date DEFAULT current_date) RETURNS bigint
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
  SELECT coalesce(sum(CASE l.entry_side WHEN 'debit' THEN l.amount_poisha ELSE -l.amount_poisha END), 0)::bigint
    FROM hr.loan_ledger l
   WHERE l.loan_id = p_loan_id
     AND l.entry_date <= p_as_of
$$;

-- UPDATE is always rejected. Insert: the loan must be disbursed; interest_bps defaults to
-- the loan's rate; 'adjustment' needs approve on loans and remarks (created_by = the
-- current user); every other kind is written only by the system. A credit may never take
-- the balance below 0 on its date or on any later date.
CREATE FUNCTION hr.check_loan_ledger() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system boolean := current_user = 'rakub_owner';
  v_loan   hr.loans%ROWTYPE;
  v_min    bigint;
BEGIN
  IF TG_OP = 'UPDATE' THEN
    RAISE EXCEPTION 'The loan ledger is append-only; add an adjustment row instead'
      USING ERRCODE = 'check_violation';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext('loan:' || NEW.loan_id::text));
  SELECT * INTO v_loan FROM hr.loans l WHERE l.id = NEW.loan_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Loan % does not exist or is not visible', NEW.loan_id
      USING ERRCODE = 'foreign_key_violation';
  END IF;
  IF v_loan.status <> 'disbursed' THEN
    RAISE EXCEPTION 'Loan % is %; ledger entries are allowed only for disbursed loans', v_loan.loan_no, v_loan.status
      USING ERRCODE = 'check_violation';
  END IF;
  NEW.interest_bps := coalesce(NEW.interest_bps, v_loan.interest_bps);

  IF NEW.entry_kind = 'adjustment' THEN
    IF coalesce(btrim(NEW.remarks), '') = '' THEN
      RAISE EXCEPTION 'An adjustment loan ledger row needs remarks'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system THEN
      IF NEW.created_by IS DISTINCT FROM hr.current_user_id() THEN
        RAISE EXCEPTION 'created_by must be the current user'
          USING ERRCODE = 'check_violation';
      END IF;
      IF NOT hr.has_permission('loans', 'approve') THEN
        RAISE EXCEPTION 'An adjustment loan ledger row needs approve on loans'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
    END IF;
  ELSIF NOT v_system THEN
    RAISE EXCEPTION 'Loan ledger rows of kind % are written only by the loan functions', NEW.entry_kind
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.entry_side = 'credit' THEN
    SELECT least(hr.loan_balance(NEW.loan_id, NEW.entry_date),
                 (SELECT min(x.running)
                    FROM (SELECT l.entry_date,
                                 sum(CASE l.entry_side WHEN 'debit' THEN l.amount_poisha ELSE -l.amount_poisha END)
                                   OVER (ORDER BY l.entry_date) AS running
                            FROM hr.loan_ledger l
                           WHERE l.loan_id = NEW.loan_id) x
                   WHERE x.entry_date > NEW.entry_date))
      INTO v_min;
    IF v_min - NEW.amount_poisha < 0 THEN
      RAISE EXCEPTION 'A credit of % poisha on % would take the balance of loan % below 0 (lowest balance from that date is % poisha)',
        NEW.amount_poisha, NEW.entry_date, v_loan.loan_no, v_min
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_loan_ledger BEFORE INSERT OR UPDATE ON hr.loan_ledger
  FOR EACH ROW EXECUTE FUNCTION hr.check_loan_ledger();

-- After an entry: when the loan's balance is 0, the loan becomes 'closed'.
-- SECURITY DEFINER (system update); trg_20 has checked the entry.
CREATE FUNCTION hr.loan_ledger_effects() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
BEGIN
  IF hr.loan_balance(NEW.loan_id, 'infinity'::date) = 0 THEN
    UPDATE hr.loans SET status = 'closed' WHERE id = NEW.loan_id AND status = 'disbursed';
  END IF;
  RETURN NULL;
END
$$;

CREATE TRIGGER trg_40_loan_ledger_effects AFTER INSERT ON hr.loan_ledger
  FOR EACH ROW EXECUTE FUNCTION hr.loan_ledger_effects();

-- On draft -> sanctioned: the application becomes 'sanctioned' (decided by the
-- sanctioning user). SECURITY DEFINER; trg_20 has checked the user.
CREATE FUNCTION hr.loan_sanction_effects() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
BEGIN
  UPDATE hr.loan_applications
     SET status = 'sanctioned', decided_by = NEW.sanctioned_by, decided_at = now()
   WHERE id = NEW.application_id;
  RETURN NULL;
END
$$;

CREATE TRIGGER trg_40_loan_sanction_effects AFTER UPDATE ON hr.loans
  FOR EACH ROW WHEN (OLD.status = 'draft' AND NEW.status = 'sanctioned')
  EXECUTE FUNCTION hr.loan_sanction_effects();

-- On sanctioned -> disbursed: a 'disbursement' debit of the sanctioned amount on
-- disbursed_on. SECURITY DEFINER (system row); trg_20 has checked the user.
CREATE FUNCTION hr.loan_disbursement_effects() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
BEGIN
  INSERT INTO hr.loan_ledger (loan_id, entry_date, details, entry_kind, entry_side, amount_poisha,
                              interest_bps, source, reference)
  VALUES (NEW.id, NEW.disbursed_on, 'Loan disbursed', 'disbursement', 'debit', NEW.sanctioned_amount_poisha,
          NEW.interest_bps, 'system', NEW.loan_no);
  RETURN NULL;
END
$$;

CREATE TRIGGER trg_40_loan_disbursement_effects AFTER UPDATE ON hr.loans
  FOR EACH ROW WHEN (OLD.status = 'sanctioned' AND NEW.status = 'disbursed')
  EXECUTE FUNCTION hr.loan_disbursement_effects();

-- Interest for the month starting p_month (the 1st of a month that has ended): for every
-- disbursed loan with a balance > 0 on p_month, interest = round_half_up(balance x
-- interest_bps / 120000), dated the last day of the month, period_key 'YYYY-MM', details
-- 'Interest for Mon YYYY'. Idempotent. Needs edit on loans. Returns the rows added.
-- SECURITY DEFINER: checks the permission first.
CREATE FUNCTION hr.post_loan_interest(p_month date) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_end   date;
  v_count integer;
BEGIN
  IF NOT hr.has_permission('loans', 'edit') THEN
    RAISE EXCEPTION 'Posting loan interest needs edit on loans'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_month IS NULL OR extract(day FROM p_month) <> 1 THEN
    RAISE EXCEPTION 'post_loan_interest: % is not the 1st of a month', p_month
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  v_end := (p_month + interval '1 month')::date - 1;
  IF v_end >= current_date THEN
    RAISE EXCEPTION 'post_loan_interest: the month of % has not ended (it ends on %)', p_month, v_end
      USING ERRCODE = 'check_violation';
  END IF;

  INSERT INTO hr.loan_ledger (loan_id, entry_date, details, entry_kind, entry_side, amount_poisha,
                              interest_bps, period_key, source)
  SELECT b.id, v_end, 'Interest for ' || to_char(p_month, 'Mon YYYY'), 'interest', 'debit',
         (2 * b.balance * b.interest_bps + 120000) / 240000,
         b.interest_bps, to_char(p_month, 'YYYY-MM'), 'system'
    FROM (SELECT l.id, l.interest_bps, hr.loan_balance(l.id, p_month) AS balance
            FROM hr.loans l
           WHERE l.status = 'disbursed') b
   WHERE b.balance > 0
     AND (2 * b.balance * b.interest_bps + 120000) / 240000 > 0
  ON CONFLICT (loan_id, entry_kind, period_key) WHERE period_key IS NOT NULL DO NOTHING;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END
$$;

-- A 'repayment' credit (the loan closes when its balance becomes 0). Needs edit on
-- loans and the employee's office in scope. SECURITY DEFINER: checks the permission
-- first.
CREATE FUNCTION hr.record_loan_repayment(p_loan_id uuid, p_date date, p_amount_poisha bigint,
                                         p_source text, p_reference text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_office uuid;
  v_id     uuid;
BEGIN
  IF NOT hr.has_permission('loans', 'edit') THEN
    RAISE EXCEPTION 'Recording a loan repayment needs edit on loans'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT COALESCE(e.current_office_id, e.appointed_office_id) INTO v_office
    FROM hr.loans l JOIN hr.employees e ON e.id = l.employee_id
   WHERE l.id = p_loan_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Loan % does not exist', p_loan_id
      USING ERRCODE = 'no_data_found';
  END IF;
  IF NOT hr.can_see_office(v_office) THEN
    RAISE EXCEPTION 'Recording a loan repayment needs the employee''s office in your scope'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_date IS NULL OR p_amount_poisha IS NULL OR p_amount_poisha <= 0 THEN
    RAISE EXCEPTION 'record_loan_repayment: a date and a positive amount are required'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  INSERT INTO hr.loan_ledger (loan_id, entry_date, details, entry_kind, entry_side, amount_poisha,
                              source, reference)
  VALUES (p_loan_id, p_date, 'Repayment', 'repayment', 'credit', p_amount_poisha, p_source, p_reference)
  RETURNING id INTO v_id;
  RETURN v_id;
END
$$;

-- =====================================================================================
-- E. Retirement link
-- =====================================================================================

-- Unchanged from 019, then: one 'loan' deduction line (reference = loan_no) for each loan
-- of the employee in status disbursed with a balance > 0 on the case's service_to. The
-- deduction trigger then updates gratuity_net and the payee amounts.
CREATE OR REPLACE FUNCTION hr.propose_retirement_case(p_employee_id uuid, p_case_kind text, p_paying_office_id uuid)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_emp hr.employees%ROWTYPE;
  v_id  uuid;
  v_to  date;
  r     record;
BEGIN
  IF NOT hr.has_permission('superannuation', 'create') THEN
    RAISE EXCEPTION 'Proposing a retirement case needs create on superannuation'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_case_kind IS NULL OR p_case_kind NOT IN ('retirement', 'voluntary_retirement', 'death_in_service',
                                                'death_after_retirement', 'other') THEN
    RAISE EXCEPTION 'Unknown retirement case kind ''%''', p_case_kind
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF p_paying_office_id IS NULL THEN
    RAISE EXCEPTION 'propose_retirement_case: the paying office is required'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  SELECT * INTO v_emp FROM hr.employees e WHERE e.id = p_employee_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Employee % does not exist', p_employee_id
      USING ERRCODE = 'no_data_found';
  END IF;
  IF NOT hr.can_see_office(COALESCE(v_emp.current_office_id, v_emp.appointed_office_id)) THEN
    RAISE EXCEPTION 'Proposing a retirement case needs the employee''s office in your scope'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  -- Placeholder figures; hr.recalculate_retirement_case sets every one of them.
  INSERT INTO hr.retirement_cases (employee_id, case_kind, pension_kind, service_from, service_to,
                                   qualifying_years_x100, last_basic_poisha, gross_pension_bps,
                                   gross_pension_poisha, commuted_pension_poisha, gratuity_gross_poisha,
                                   gratuity_net_poisha, monthly_pension_poisha, medical_allowance_poisha,
                                   pension_effective_from, paying_office_id)
  VALUES (p_employee_id, p_case_kind,
          CASE WHEN p_case_kind IN ('death_in_service', 'death_after_retirement') THEN 'family' ELSE 'self' END,
          v_emp.joining_date, v_emp.joining_date, 0, 0, 0, 0, 0, 0, 0, 0, 0, v_emp.joining_date, p_paying_office_id)
  RETURNING id INTO v_id;
  PERFORM hr.recalculate_retirement_case(v_id);

  -- Step 20: outstanding loans on service_to become 'loan' deduction lines.
  SELECT c.service_to INTO v_to FROM hr.retirement_cases c WHERE c.id = v_id;
  FOR r IN
    SELECT l.loan_no, hr.loan_balance(l.id, v_to) AS balance
      FROM hr.loans l
     WHERE l.employee_id = p_employee_id AND l.status = 'disbursed'
     ORDER BY l.loan_no
  LOOP
    IF r.balance > 0 THEN
      INSERT INTO hr.retirement_case_deductions (case_id, deduction_kind, amount_poisha, reference, remarks)
      VALUES (v_id, 'loan', r.balance, r.loan_no, 'Outstanding loan balance on ' || v_to);
    END IF;
  END LOOP;
  RETURN v_id;
END
$$;

-- On approved -> gratuity_paid: each 'loan' deduction line of the case records a
-- 'final_settlement' credit of its amount on gratuity_paid_on (source
-- 'final_settlement'); the loan closes when its balance reaches 0. A line whose
-- reference is not a loan of the employee is an error. SECURITY DEFINER (system rows);
-- the case trigger has checked the user.
CREATE FUNCTION hr.retirement_case_loan_settlement() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  r      record;
  v_loan uuid;
BEGIN
  FOR r IN
    SELECT d.reference, d.amount_poisha
      FROM hr.retirement_case_deductions d
     WHERE d.case_id = NEW.id AND d.deduction_kind = 'loan'
     ORDER BY d.reference
  LOOP
    SELECT l.id INTO v_loan FROM hr.loans l WHERE l.loan_no = r.reference AND l.employee_id = NEW.employee_id;
    IF v_loan IS NULL THEN
      RAISE EXCEPTION 'Loan deduction % of retirement case % does not name a loan of the employee', r.reference, NEW.id
        USING ERRCODE = 'check_violation';
    END IF;
    INSERT INTO hr.loan_ledger (loan_id, entry_date, details, entry_kind, entry_side, amount_poisha,
                                source, reference)
    VALUES (v_loan, NEW.gratuity_paid_on, 'Final settlement from gratuity', 'final_settlement', 'credit',
            r.amount_poisha, 'final_settlement', NEW.gratuity_despatch_no);
  END LOOP;
  RETURN NULL;
END
$$;

CREATE TRIGGER trg_40_retirement_case_loan_settlement AFTER UPDATE ON hr.retirement_cases
  FOR EACH ROW WHEN (OLD.status = 'approved' AND NEW.status = 'gratuity_paid')
  EXECUTE FUNCTION hr.retirement_case_loan_settlement();

-- =====================================================================================
-- F. Views (RLS applies through security_invoker)
-- =====================================================================================

-- Loan statement (spec 20.c / report m): one row per ledger entry with the running
-- balance per loan.
CREATE VIEW hr.v_loan_statement WITH (security_invoker = true) AS
SELECT g.id                AS entry_id,
       g.loan_id,
       l.loan_no,
       l.employee_id,
       e.employee_no,
       nm.name_en          AS name,
       d.name_en           AS designation,
       o.name_en           AS office,
       g.entry_date,
       g.details,
       g.entry_kind,
       to_char(g.interest_bps::numeric / 100, 'FM9990.00') || '%' AS rate_text,
       CASE g.entry_side WHEN 'debit'  THEN g.amount_poisha ELSE 0 END AS debit_poisha,
       CASE g.entry_side WHEN 'credit' THEN g.amount_poisha ELSE 0 END AS credit_poisha,
       sum(CASE g.entry_side WHEN 'debit' THEN g.amount_poisha ELSE -g.amount_poisha END)
         OVER (PARTITION BY g.loan_id ORDER BY g.entry_date, g.created_at, g.id
               ROWS UNBOUNDED PRECEDING)::bigint AS balance_poisha,
       g.source,
       g.reference,
       g.remarks
  FROM hr.loan_ledger g
  JOIN hr.loans l             ON l.id = g.loan_id
  JOIN hr.employees e         ON e.id = l.employee_id
  LEFT JOIN hr.designations d ON d.id = e.current_designation_id
  LEFT JOIN hr.offices o      ON o.id = COALESCE(e.current_office_id, e.appointed_office_id)
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = e.id
        AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to);

-- Balance statement (spec 20.d): per loan. installments_paid = number of repayment
-- entries; principal_recovered = credits after first covering the interest charged,
-- capped at the sanctioned amount.
CREATE VIEW hr.v_loan_balance_statement WITH (security_invoker = true) AS
SELECT l.id                                   AS loan_id,
       l.loan_no,
       l.employee_id,
       e.employee_no,
       nm.name_en                             AS employee_name,
       t.loan_type_code,
       t.name_en                              AS loan_type,
       l.sanctioned_amount_poisha,
       l.disbursed_on,
       l.installments,
       coalesce(a.repayments, 0)::integer     AS installments_paid,
       greatest(l.installments - coalesce(a.repayments, 0), 0)::integer AS installments_remaining,
       least(l.sanctioned_amount_poisha,
             greatest(coalesce(a.credits, 0) - coalesce(a.interest, 0), 0))::bigint AS principal_recovered_poisha,
       coalesce(a.interest, 0)::bigint        AS interest_charged_poisha,
       (coalesce(a.debits, 0) - coalesce(a.credits, 0))::bigint AS outstanding_poisha,
       l.last_installment_month,
       l.status
  FROM hr.loans l
  JOIN hr.loan_types t ON t.id = l.loan_type_id
  JOIN hr.employees e  ON e.id = l.employee_id
  LEFT JOIN LATERAL (SELECT count(*) FILTER (WHERE g.entry_kind = 'repayment')                    AS repayments,
                            sum(g.amount_poisha) FILTER (WHERE g.entry_kind = 'interest')        AS interest,
                            sum(g.amount_poisha) FILTER (WHERE g.entry_side = 'debit')           AS debits,
                            sum(g.amount_poisha) FILTER (WHERE g.entry_side = 'credit')          AS credits
                       FROM hr.loan_ledger g WHERE g.loan_id = l.id) a ON true
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = e.id
        AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to);

-- Sanction letter (spec 20.b): one row per sanctioned loan (sanctioned, disbursed or
-- closed); designation and office from the application snapshot.
CREATE VIEW hr.v_loan_sanction_letter WITH (security_invoker = true) AS
SELECT l.id                AS loan_id,
       l.loan_no,
       l.employee_id,
       e.employee_no,
       nm.name_en          AS name,
       d.name_en           AS designation,
       o.name_en           AS office,
       l.sanction_date,
       l.sanctioned_amount_poisha,
       l.installments,
       l.installment_poisha,
       l.first_installment_month,
       l.last_installment_month,
       l.interest_bps,
       to_char(l.interest_bps::numeric / 100, 'FM9990.00') || '%' AS rate_text,
       l.others_text,
       l.letter_document_id,
       l.status
  FROM hr.loans l
  JOIN hr.loan_applications a ON a.id = l.application_id
  JOIN hr.employees e         ON e.id = l.employee_id
  LEFT JOIN hr.designations d ON d.id = a.designation_id
  LEFT JOIN hr.offices o      ON o.id = a.office_id
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = e.id
        AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to)
 WHERE l.status IN ('sanctioned', 'disbursed', 'closed');

-- =====================================================================================
-- G. Row-level security
-- =====================================================================================

ALTER TABLE hr.loan_types        ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.loan_types        FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.loan_applications ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.loan_applications FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.loans             ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.loans             FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.loan_ledger       ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.loan_ledger       FORCE ROW LEVEL SECURITY;

CREATE POLICY owner_all ON hr.loan_types        FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.loan_applications FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.loans             FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.loan_ledger       FOR ALL TO rakub_owner USING (true) WITH CHECK (true);

-- Loan types: readable by every signed-in role; writes need loans edit.
CREATE POLICY loan_types_select ON hr.loan_types FOR SELECT TO rakub_app, rakub_report
  USING (true);
CREATE POLICY loan_types_insert ON hr.loan_types FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('loans', 'edit')));
CREATE POLICY loan_types_update ON hr.loan_types FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('loans', 'edit')))
  WITH CHECK ((SELECT hr.has_permission('loans', 'edit')));

-- Applications: loans view and the employee visible, or the user's own. Insert: the
-- employee themself, or create and the employee visible. Update: the employee themself,
-- or edit or approve and the employee visible (the trigger decides which step each may
-- take).
CREATE POLICY loan_applications_select ON hr.loan_applications FOR SELECT TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('loans', 'view')) AND hr.can_see_employee(employee_id))
         OR employee_id = (SELECT hr.current_employee_id()));
CREATE POLICY loan_applications_insert ON hr.loan_applications FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (employee_id = (SELECT hr.current_employee_id())
              OR ((SELECT hr.has_permission('loans', 'create')) AND hr.can_see_employee(employee_id)));
CREATE POLICY loan_applications_update ON hr.loan_applications FOR UPDATE TO rakub_app, rakub_report
  USING (employee_id = (SELECT hr.current_employee_id())
         OR (((SELECT hr.has_permission('loans', 'edit')) OR (SELECT hr.has_permission('loans', 'approve')))
             AND hr.can_see_employee(employee_id)))
  WITH CHECK (employee_id = (SELECT hr.current_employee_id())
              OR (((SELECT hr.has_permission('loans', 'edit')) OR (SELECT hr.has_permission('loans', 'approve')))
                  AND hr.can_see_employee(employee_id)));

-- Loans: read as applications. Insert: create and the employee visible. Update: create,
-- edit or approve and the employee visible (the trigger decides which step each may take).
CREATE POLICY loans_select ON hr.loans FOR SELECT TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('loans', 'view')) AND hr.can_see_employee(employee_id))
         OR employee_id = (SELECT hr.current_employee_id()));
CREATE POLICY loans_insert ON hr.loans FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('loans', 'create')) AND hr.can_see_employee(employee_id));
CREATE POLICY loans_update ON hr.loans FOR UPDATE TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('loans', 'create')) OR (SELECT hr.has_permission('loans', 'edit'))
          OR (SELECT hr.has_permission('loans', 'approve')))
         AND hr.can_see_employee(employee_id))
  WITH CHECK (((SELECT hr.has_permission('loans', 'create')) OR (SELECT hr.has_permission('loans', 'edit'))
               OR (SELECT hr.has_permission('loans', 'approve')))
              AND hr.can_see_employee(employee_id));

-- Ledger: read when the loan is visible. Insert: approve and the loan visible (the
-- trigger allows only adjustments). No update policy.
CREATE POLICY loan_ledger_select ON hr.loan_ledger FOR SELECT TO rakub_app, rakub_report
  USING (EXISTS (SELECT 1 FROM hr.loans l WHERE l.id = loan_id));
CREATE POLICY loan_ledger_insert ON hr.loan_ledger FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('loans', 'approve'))
              AND EXISTS (SELECT 1 FROM hr.loans l WHERE l.id = loan_id));

-- =====================================================================================
-- Grants
-- =====================================================================================

-- Default privileges gave rakub_app INSERT and UPDATE on the views too; they are read-only.
REVOKE INSERT, UPDATE ON hr.v_loan_statement, hr.v_loan_balance_statement, hr.v_loan_sanction_letter FROM rakub_app;
GRANT SELECT ON hr.v_loan_statement, hr.v_loan_balance_statement, hr.v_loan_sanction_letter
  TO rakub_app, rakub_report;

-- The ledger is append-only. Without an UPDATE policy an UPDATE by rakub_app would
-- silently match no rows (RLS), so the privilege is revoked: any UPDATE fails with
-- permission denied. trg_20_loan_ledger also rejects UPDATE by anyone else.
REVOKE UPDATE ON hr.loan_ledger FROM rakub_app;

GRANT EXECUTE ON FUNCTION hr.loan_ceiling(uuid, uuid, date)                              TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.loan_balance(uuid, date)                                    TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.post_loan_interest(date)                                    TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.record_loan_repayment(uuid, date, bigint, text, text)       TO rakub_app;
-- hr.propose_retirement_case keeps its grant (019). Trigger functions: no grants.

SELECT hr.assert_rls_conventions();

COMMIT;
