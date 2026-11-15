-- 019_superannuation_welfare.sql  (spec 19 - Superannuation (M19) and employee welfare fund (M20))
-- Run as rakub_owner (via db/tools/migrate.ps1).
-- End-of-service benefits: PRL sanction (with the PRL leave application), payment of
-- leave encashments, pension service slabs, retirement benefit cases (gratuity and
-- pension, self or family) with deductions and payees; and the employee welfare fund:
-- schemes, applications (scholarships, one-time and monthly donations), the monthly
-- payment schedule and an append-only fund ledger.
-- Parameters, the provisional slab, welfare schemes and the despatch_no sequence:
-- db/seed/019_superannuation_welfare.sql.
--
-- Money is whole poisha (BIGINT), rates are basis points (INTEGER). Rounding half up for
-- a >= 0 and b > 0 is (2a + b) / (2b) in integer division; 'rounded down' is a / b.
--
-- Effective-dated slabs follow CLAUDE.md: daterange(effective_from, effective_to, '[)')
-- (effective_to exclusive). Slab year ranges are inclusive: int4range(min, max, '[]'),
-- a NULL max_years is unbounded.
--
-- Actors:
--   system - current_user = rakub_owner, i.e. inside the SECURITY DEFINER functions of
--            this migration; they check the caller's permission themselves. Business
--            rules apply to the system too.
--
-- Replaces one earlier function (as the spec requires):
--   hr.check_leave_encashment (015): unchanged, plus approved -> paid.
--
-- Dependency: hr.recalculate_retirement_case (called by hr.propose_retirement_case)
-- reads hr.observation_persons, hr.audit_observations and hr.audits (step 17) at run
-- time.
--
-- RLS recursion: policies call hr.can_see_employee / hr.current_employee_id /
-- hr.has_all_offices (read employees, app_users, user_roles) and hr.has_permission
-- (SECURITY DEFINER). Child-table policies look up their parent case or application;
-- parents never read back into the children.

BEGIN;

-- =====================================================================================
-- A. PRL sanction
-- =====================================================================================

CREATE TABLE hr.prl_sanctions (
  id                  uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id         uuid        NOT NULL UNIQUE REFERENCES hr.employees (id) ON DELETE RESTRICT,
  despatch_no         TEXT        NOT NULL UNIQUE,     -- filled by trigger when empty
  despatch_date       DATE        NOT NULL,
  prl_from            DATE        NOT NULL,
  prl_to              DATE        NOT NULL,
  last_designation_id uuid        NULL REFERENCES hr.designations (id) ON DELETE RESTRICT,
  last_office_id      uuid        NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  letter_document_id  uuid        NULL REFERENCES hr.documents (id) ON DELETE RESTRICT,
  status              TEXT        NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'issued', 'cancelled')),
  created_by          uuid        NOT NULL DEFAULT hr.current_user_id()
                        REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  approved_by         uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  approved_at         timestamptz NULL,
  created_at          timestamptz NOT NULL DEFAULT now(),
  updated_at          timestamptz NOT NULL DEFAULT now(),
  CHECK (prl_to >= prl_from)
);
CREATE INDEX prl_sanctions_last_designation_id_idx ON hr.prl_sanctions (last_designation_id);
CREATE INDEX prl_sanctions_last_office_id_idx      ON hr.prl_sanctions (last_office_id);
CREATE INDEX prl_sanctions_letter_document_id_idx  ON hr.prl_sanctions (letter_document_id);
CREATE INDEX prl_sanctions_created_by_idx          ON hr.prl_sanctions (created_by);
CREATE INDEX prl_sanctions_approved_by_idx         ON hr.prl_sanctions (approved_by);
SELECT hr.attach_standard_triggers('hr.prl_sanctions');

-- Insert: draft; despatch_no from the despatch_no sequence when empty; last designation
-- and office copied from the employee. Rules (insert, draft edits and issue):
-- prl_from = prl_start_date, prl_to = retirement_date, despatch_date >= prl_from -
-- prl_sanction_window_months, employee status kind active, suspended or prl.
-- Transitions: draft->issued (approve on superannuation, not created_by, employee
-- visible), draft->cancelled (create or edit). issued and cancelled never change.
CREATE FUNCTION hr.check_prl_sanction() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system  boolean := current_user = 'rakub_owner';
  v_me      uuid    := hr.current_user_id();
  v_emp     hr.employees%ROWTYPE;
  v_kind    text;
  v_allowed text[];
  v_changed text[];
  v_window  integer;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'draft' OR NEW.approved_by IS NOT NULL OR NEW.approved_at IS NOT NULL THEN
      RAISE EXCEPTION 'A new PRL sanction must start as draft without approval data'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system AND NEW.created_by IS DISTINCT FROM v_me THEN
      RAISE EXCEPTION 'created_by must be the current user'
        USING ERRCODE = 'check_violation';
    END IF;
    IF coalesce(btrim(NEW.despatch_no), '') = '' THEN
      NEW.despatch_no := hr.next_number('despatch_no');
    END IF;
  ELSE
    IF OLD.status IN ('issued', 'cancelled') THEN
      RAISE EXCEPTION 'PRL sanction % is %; it can no longer change', OLD.despatch_no, OLD.status
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.status = OLD.status THEN
      v_allowed := ARRAY['updated_at', 'despatch_date', 'prl_from', 'prl_to', 'letter_document_id'];
    ELSIF NEW.status = 'issued' THEN
      v_allowed := ARRAY['updated_at', 'status', 'letter_document_id', 'approved_by', 'approved_at'];
    ELSIF NEW.status = 'cancelled' THEN
      v_allowed := ARRAY['updated_at', 'status'];
    ELSE
      RAISE EXCEPTION 'A PRL sanction cannot go from % to %', OLD.status, NEW.status
        USING ERRCODE = 'check_violation';
    END IF;
    SELECT array_agg(n.key ORDER BY n.key) INTO v_changed
      FROM jsonb_each(to_jsonb(NEW)) AS n (key, value)
     WHERE (to_jsonb(OLD) -> n.key) IS DISTINCT FROM n.value
       AND n.key <> ALL (v_allowed);
    IF v_changed IS NOT NULL THEN
      RAISE EXCEPTION 'PRL sanction % (% -> %): % cannot be changed', OLD.despatch_no, OLD.status, NEW.status,
        array_to_string(v_changed, ', ')
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.status = 'cancelled' THEN
      IF NOT v_system AND NOT (hr.has_permission('superannuation', 'create')
                               OR hr.has_permission('superannuation', 'edit')) THEN
        RAISE EXCEPTION 'Cancelling a PRL sanction needs create or edit on superannuation'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      RETURN NEW;
    END IF;
    IF NEW.status = 'issued' THEN
      IF NOT v_system THEN
        IF NOT hr.has_permission('superannuation', 'approve') THEN
          RAISE EXCEPTION 'Issuing a PRL sanction needs approve on superannuation'
            USING ERRCODE = 'insufficient_privilege';
        END IF;
        IF NOT hr.can_see_employee(NEW.employee_id) THEN
          RAISE EXCEPTION 'Issuing a PRL sanction needs the employee visible'
            USING ERRCODE = 'insufficient_privilege';
        END IF;
        IF v_me IS NOT DISTINCT FROM OLD.created_by THEN
          RAISE EXCEPTION 'The creator cannot issue their own PRL sanction'
            USING ERRCODE = 'check_violation';
        END IF;
      END IF;
      NEW.approved_by := v_me;
      NEW.approved_at := now();
    END IF;
  END IF;

  -- Rules --------------------------------------------------------------------------
  SELECT * INTO v_emp FROM hr.employees e WHERE e.id = NEW.employee_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Employee % does not exist or is not visible', NEW.employee_id
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF TG_OP = 'INSERT' THEN
    NEW.last_designation_id := v_emp.current_designation_id;
    NEW.last_office_id      := COALESCE(v_emp.current_office_id, v_emp.appointed_office_id);
  END IF;
  IF NEW.prl_from IS DISTINCT FROM v_emp.prl_start_date OR NEW.prl_to IS DISTINCT FROM v_emp.retirement_date THEN
    RAISE EXCEPTION 'A PRL sanction must run from the PRL start date % to the retirement date % (got % to %)',
      v_emp.prl_start_date, v_emp.retirement_date, NEW.prl_from, NEW.prl_to
      USING ERRCODE = 'check_violation';
  END IF;
  v_window := hr.param('prl_sanction_window_months', NEW.despatch_date)::integer;
  IF NEW.despatch_date < (NEW.prl_from - make_interval(months => v_window))::date THEN
    RAISE EXCEPTION 'A PRL sanction can be despatched at most % months before the PRL start (% is before %)',
      v_window, NEW.despatch_date, (NEW.prl_from - make_interval(months => v_window))::date
      USING ERRCODE = 'check_violation';
  END IF;
  SELECT s.status_kind INTO v_kind FROM hr.employment_statuses s WHERE s.id = v_emp.current_status_id;
  IF v_kind IS NULL OR v_kind NOT IN ('active', 'suspended', 'prl') THEN
    RAISE EXCEPTION 'A PRL sanction needs an employee whose status is active, suspended or prl (status kind %)', v_kind
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_prl_sanction BEFORE INSERT OR UPDATE ON hr.prl_sanctions
  FOR EACH ROW EXECUTE FUNCTION hr.check_prl_sanction();

-- On draft -> issued: if the employee has no approved PRL leave application, create one
-- for prl_from .. prl_to. It is inserted as submitted and then approved by the system
-- (the leave trigger's own rules still apply; PRL leave has no balance), so approved_by
-- is the issuing user. SECURITY DEFINER; trg_20 has checked the user.
CREATE FUNCTION hr.prl_sanction_issue_effects() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_type uuid;
  v_app  uuid;
BEGIN
  SELECT t.id INTO v_type FROM hr.leave_types t WHERE t.is_prl AND t.is_active;
  IF v_type IS NULL THEN
    RAISE EXCEPTION 'No active PRL leave type exists'
      USING ERRCODE = 'no_data_found';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.leave_applications a
                  WHERE a.employee_id = NEW.employee_id AND a.leave_type_id = v_type
                    AND a.status = 'approved') THEN
    INSERT INTO hr.leave_applications (employee_id, leave_type_id, from_date, to_date, reason)
    VALUES (NEW.employee_id, v_type, NEW.prl_from, NEW.prl_to, 'PRL sanction ' || NEW.despatch_no)
    RETURNING id INTO v_app;
    UPDATE hr.leave_applications SET status = 'approved' WHERE id = v_app;
  END IF;
  RETURN NULL;
END
$$;

CREATE TRIGGER trg_40_prl_sanction_issue_effects AFTER UPDATE ON hr.prl_sanctions
  FOR EACH ROW WHEN (OLD.status = 'draft' AND NEW.status = 'issued')
  EXECUTE FUNCTION hr.prl_sanction_issue_effects();

-- =====================================================================================
-- B. Leave encashment payment
-- =====================================================================================

ALTER TABLE hr.leave_encashments
  ADD COLUMN despatch_no      TEXT NULL UNIQUE,
  ADD COLUMN despatch_date    DATE NULL,
  ADD COLUMN paid_on          DATE NULL,
  ADD COLUMN payment_ref      TEXT NULL,
  ADD COLUMN paying_office_id uuid NULL REFERENCES hr.offices (id) ON DELETE RESTRICT;
CREATE INDEX leave_encashments_paying_office_id_idx ON hr.leave_encashments (paying_office_id);

ALTER TABLE hr.leave_encashments DROP CONSTRAINT leave_encashments_status_check;
ALTER TABLE hr.leave_encashments
  ADD CONSTRAINT leave_encashments_status_check CHECK (status IN ('draft', 'approved', 'paid', 'cancelled')),
  ADD CONSTRAINT leave_encashments_paid_ck
    CHECK (status <> 'paid' OR (despatch_no IS NOT NULL AND paid_on IS NOT NULL AND payment_ref IS NOT NULL));

-- Only one approved encashment per employee and leave type; a paid one still counts.
DROP INDEX hr.leave_encashments_one_approved_uq;
CREATE UNIQUE INDEX leave_encashments_one_approved_uq ON hr.leave_encashments (employee_id, leave_type_id)
  WHERE status IN ('approved', 'paid');

-- Unchanged from 015, plus: insert carries no payment data; approved -> paid needs approve
-- on superannuation, the employee visible, paid_on and payment_ref; despatch_no from the
-- despatch_no sequence and despatch_date = today when empty. Paid never changes.
CREATE OR REPLACE FUNCTION hr.check_leave_encashment() RETURNS trigger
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
    IF NEW.despatch_no IS NOT NULL OR NEW.despatch_date IS NOT NULL OR NEW.paid_on IS NOT NULL
       OR NEW.payment_ref IS NOT NULL OR NEW.paying_office_id IS NOT NULL THEN
      RAISE EXCEPTION 'A new encashment cannot carry payment data'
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

  -- approved -> paid --------------------------------------------------------------
  IF OLD.status = 'approved' AND NEW.status = 'paid' THEN
    SELECT array_agg(n.key ORDER BY n.key) INTO v_changed
      FROM jsonb_each(to_jsonb(NEW)) AS n (key, value)
     WHERE (to_jsonb(OLD) -> n.key) IS DISTINCT FROM n.value
       AND n.key NOT IN ('updated_at', 'status', 'despatch_no', 'despatch_date', 'paid_on',
                         'payment_ref', 'paying_office_id');
    IF v_changed IS NOT NULL THEN
      RAISE EXCEPTION 'Encashment %: % cannot be changed', OLD.id, array_to_string(v_changed, ', ')
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system THEN
      IF NOT hr.has_permission('superannuation', 'approve') THEN
        RAISE EXCEPTION 'Paying an encashment needs approve on superannuation'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      IF NOT hr.can_see_employee(NEW.employee_id) THEN
        RAISE EXCEPTION 'Paying an encashment needs the employee visible'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
    END IF;
    IF NEW.paid_on IS NULL OR coalesce(btrim(NEW.payment_ref), '') = '' THEN
      RAISE EXCEPTION 'Paying an encashment needs paid_on and payment_ref'
        USING ERRCODE = 'check_violation';
    END IF;
    IF coalesce(btrim(NEW.despatch_no), '') = '' THEN
      NEW.despatch_no := hr.next_number('despatch_no');
    END IF;
    NEW.despatch_date := coalesce(NEW.despatch_date, current_date);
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

-- =====================================================================================
-- C. Pension service slabs
-- =====================================================================================

CREATE TABLE hr.pension_service_slabs (
  id                uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  min_years         SMALLINT    NOT NULL CHECK (min_years >= 0),
  max_years         SMALLINT    NULL,
  gross_pension_bps INTEGER     NOT NULL CHECK (gross_pension_bps BETWEEN 1 AND 10000),
  is_provisional    BOOLEAN     NOT NULL DEFAULT true,
  effective_from    DATE        NOT NULL,
  effective_to      DATE        NULL,
  created_at        timestamptz NOT NULL DEFAULT now(),
  updated_at        timestamptz NOT NULL DEFAULT now(),
  CHECK (max_years IS NULL OR max_years >= min_years),
  CHECK (effective_to IS NULL OR effective_to > effective_from),
  CONSTRAINT pension_service_slabs_no_overlap EXCLUDE USING gist
    (int4range(min_years, max_years, '[]') WITH &&,
     daterange(effective_from, effective_to, '[)') WITH &&)
);
SELECT hr.attach_standard_triggers('hr.pension_service_slabs');

-- =====================================================================================
-- D. Retirement benefit cases
-- =====================================================================================

CREATE TABLE hr.retirement_cases (
  id                         uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id                uuid        NOT NULL UNIQUE REFERENCES hr.employees (id) ON DELETE RESTRICT,
  case_kind                  TEXT        NOT NULL
                               CHECK (case_kind IN ('retirement', 'voluntary_retirement', 'death_in_service',
                                                    'death_after_retirement', 'other')),
  pension_kind               TEXT        NOT NULL CHECK (pension_kind IN ('self', 'family')),
  service_from               DATE        NOT NULL,
  service_to                 DATE        NOT NULL,
  qualifying_years_x100      INTEGER     NOT NULL,
  last_basic_poisha          BIGINT      NOT NULL,
  gross_pension_bps          INTEGER     NOT NULL,
  gross_pension_poisha       BIGINT      NOT NULL,
  commuted_pension_poisha    BIGINT      NOT NULL,
  gratuity_gross_poisha      BIGINT      NOT NULL,
  gratuity_deductions_poisha BIGINT      NOT NULL DEFAULT 0,
  gratuity_net_poisha        BIGINT      NOT NULL CHECK (gratuity_net_poisha >= 0),
  monthly_pension_poisha     BIGINT      NOT NULL,
  medical_allowance_poisha   BIGINT      NOT NULL,
  currency_code              CHAR(3)     NOT NULL DEFAULT 'BDT',
  pension_effective_from     DATE        NOT NULL,
  paying_office_id           uuid        NOT NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  gratuity_despatch_no       TEXT        NULL UNIQUE,
  gratuity_despatch_date     DATE        NULL,
  pension_despatch_no        TEXT        NULL UNIQUE,
  pension_despatch_date      DATE        NULL,
  gratuity_paid_on           DATE        NULL,
  gratuity_payment_ref       TEXT        NULL,
  status                     TEXT        NOT NULL DEFAULT 'draft'
                               CHECK (status IN ('draft', 'approved', 'gratuity_paid', 'cancelled')),
  created_by                 uuid        NOT NULL DEFAULT hr.current_user_id()
                               REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  approved_by                uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  approved_at                timestamptz NULL,
  remarks                    TEXT        NULL,
  created_at                 timestamptz NOT NULL DEFAULT now(),
  updated_at                 timestamptz NOT NULL DEFAULT now(),
  CHECK (status <> 'gratuity_paid' OR (gratuity_paid_on IS NOT NULL AND gratuity_payment_ref IS NOT NULL))
);
CREATE INDEX retirement_cases_paying_office_id_idx ON hr.retirement_cases (paying_office_id);
CREATE INDEX retirement_cases_created_by_idx       ON hr.retirement_cases (created_by);
CREATE INDEX retirement_cases_approved_by_idx      ON hr.retirement_cases (approved_by);
SELECT hr.attach_standard_triggers('hr.retirement_cases');

-- Insert only by hr.propose_retirement_case (the system), as draft. While draft the app
-- may change only remarks; the system (hr.recalculate_retirement_case and the deduction
-- trigger) may change the computed figures. Transitions: draft->approved (approve on
-- superannuation, not created_by, employee visible; gratuity and pension despatch
-- numbers from the despatch_no sequence and dates = today when empty), draft->cancelled
-- (create or edit), approved->gratuity_paid (edit; gratuity_paid_on and
-- gratuity_payment_ref). Otherwise approved and later never change.
CREATE FUNCTION hr.check_retirement_case() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system  boolean := current_user = 'rakub_owner';
  v_me      uuid    := hr.current_user_id();
  v_allowed text[];
  v_changed text[];
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NOT v_system THEN
      RAISE EXCEPTION 'A retirement case is created only by hr.propose_retirement_case'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.status <> 'draft' THEN
      RAISE EXCEPTION 'A new retirement case must start as draft'
        USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
  END IF;

  IF OLD.status IN ('gratuity_paid', 'cancelled') THEN
    RAISE EXCEPTION 'Retirement case % is %; it can no longer change', OLD.id, OLD.status
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.status = OLD.status THEN
    IF OLD.status = 'draft' AND v_system THEN
      v_allowed := ARRAY['updated_at', 'remarks', 'pension_kind', 'service_from', 'service_to',
                         'qualifying_years_x100', 'last_basic_poisha', 'gross_pension_bps',
                         'gross_pension_poisha', 'commuted_pension_poisha', 'gratuity_gross_poisha',
                         'gratuity_deductions_poisha', 'gratuity_net_poisha', 'monthly_pension_poisha',
                         'medical_allowance_poisha', 'pension_effective_from'];
    ELSIF OLD.status = 'draft' THEN
      v_allowed := ARRAY['updated_at', 'remarks'];
    ELSE
      v_allowed := ARRAY['updated_at'];
    END IF;
  ELSIF OLD.status = 'draft' AND NEW.status = 'approved' THEN
    v_allowed := ARRAY['updated_at', 'status', 'remarks', 'approved_by', 'approved_at',
                       'gratuity_despatch_no', 'gratuity_despatch_date',
                       'pension_despatch_no', 'pension_despatch_date'];
  ELSIF OLD.status = 'draft' AND NEW.status = 'cancelled' THEN
    v_allowed := ARRAY['updated_at', 'status', 'remarks'];
  ELSIF OLD.status = 'approved' AND NEW.status = 'gratuity_paid' THEN
    v_allowed := ARRAY['updated_at', 'status', 'gratuity_paid_on', 'gratuity_payment_ref'];
  ELSE
    RAISE EXCEPTION 'A retirement case cannot go from % to %', OLD.status, NEW.status
      USING ERRCODE = 'check_violation';
  END IF;
  SELECT array_agg(n.key ORDER BY n.key) INTO v_changed
    FROM jsonb_each(to_jsonb(NEW)) AS n (key, value)
   WHERE (to_jsonb(OLD) -> n.key) IS DISTINCT FROM n.value
     AND n.key <> ALL (v_allowed);
  IF v_changed IS NOT NULL THEN
    RAISE EXCEPTION 'Retirement case % (% -> %): % cannot be changed', OLD.id, OLD.status, NEW.status,
      array_to_string(v_changed, ', ')
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.status = OLD.status THEN
    RETURN NEW;
  END IF;

  IF NEW.status = 'approved' THEN
    IF NOT v_system THEN
      IF NOT hr.has_permission('superannuation', 'approve') THEN
        RAISE EXCEPTION 'Approving a retirement case needs approve on superannuation'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      IF NOT hr.can_see_employee(NEW.employee_id) THEN
        RAISE EXCEPTION 'Approving a retirement case needs the employee visible'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      IF v_me IS NOT DISTINCT FROM OLD.created_by THEN
        RAISE EXCEPTION 'The creator cannot approve their own retirement case'
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
    IF coalesce(btrim(NEW.gratuity_despatch_no), '') = '' THEN
      NEW.gratuity_despatch_no := hr.next_number('despatch_no');
    END IF;
    IF coalesce(btrim(NEW.pension_despatch_no), '') = '' THEN
      NEW.pension_despatch_no := hr.next_number('despatch_no');
    END IF;
    NEW.gratuity_despatch_date := coalesce(NEW.gratuity_despatch_date, current_date);
    NEW.pension_despatch_date  := coalesce(NEW.pension_despatch_date, current_date);
    NEW.approved_by := v_me;
    NEW.approved_at := now();

  ELSIF NEW.status = 'cancelled' THEN
    IF NOT v_system AND NOT (hr.has_permission('superannuation', 'create')
                             OR hr.has_permission('superannuation', 'edit')) THEN
      RAISE EXCEPTION 'Cancelling a retirement case needs create or edit on superannuation'
        USING ERRCODE = 'insufficient_privilege';
    END IF;

  ELSIF NEW.status = 'gratuity_paid' THEN
    IF NOT v_system AND NOT hr.has_permission('superannuation', 'edit') THEN
      RAISE EXCEPTION 'Recording a gratuity payment needs edit on superannuation'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF NEW.gratuity_paid_on IS NULL OR coalesce(btrim(NEW.gratuity_payment_ref), '') = '' THEN
      RAISE EXCEPTION 'A gratuity payment needs gratuity_paid_on and gratuity_payment_ref'
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_retirement_case BEFORE INSERT OR UPDATE ON hr.retirement_cases
  FOR EACH ROW EXECUTE FUNCTION hr.check_retirement_case();

-- =====================================================================================
-- E. Deductions
-- =====================================================================================

CREATE TABLE hr.retirement_case_deductions (
  id             uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  case_id        uuid        NOT NULL REFERENCES hr.retirement_cases (id) ON DELETE RESTRICT,
  deduction_kind TEXT        NOT NULL CHECK (deduction_kind IN ('audit_liability', 'loan', 'pf_advance', 'other')),
  amount_poisha  BIGINT      NOT NULL CHECK (amount_poisha > 0),
  currency_code  CHAR(3)     NOT NULL DEFAULT 'BDT',
  reference      TEXT        NOT NULL,
  remarks        TEXT        NULL,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX retirement_case_deductions_case_id_idx ON hr.retirement_case_deductions (case_id);
SELECT hr.attach_standard_triggers('hr.retirement_case_deductions');

-- Lines change only while the case is draft; case_id never changes; 'audit_liability'
-- lines are created and updated only by the system (hr.recalculate_retirement_case).
CREATE FUNCTION hr.check_retirement_case_deduction() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_status text;
BEGIN
  IF TG_OP = 'UPDATE' AND NEW.case_id <> OLD.case_id THEN
    RAISE EXCEPTION 'A deduction line cannot move to another retirement case'
      USING ERRCODE = 'check_violation';
  END IF;
  SELECT c.status INTO v_status FROM hr.retirement_cases c WHERE c.id = NEW.case_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Retirement case % does not exist or is not visible', NEW.case_id
      USING ERRCODE = 'foreign_key_violation';
  END IF;
  IF v_status <> 'draft' THEN
    RAISE EXCEPTION 'Retirement case % is %; its deductions can change only while draft', NEW.case_id, v_status
      USING ERRCODE = 'check_violation';
  END IF;
  IF current_user <> 'rakub_owner'
     AND (NEW.deduction_kind = 'audit_liability' OR (TG_OP = 'UPDATE' AND OLD.deduction_kind = 'audit_liability')) THEN
    RAISE EXCEPTION 'audit_liability deduction lines are maintained by hr.recalculate_retirement_case'
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_retirement_case_deduction BEFORE INSERT OR UPDATE ON hr.retirement_case_deductions
  FOR EACH ROW EXECUTE FUNCTION hr.check_retirement_case_deduction();

-- After a line changes: gratuity_deductions = sum of the case's lines and gratuity_net =
-- gratuity_gross - deductions (the CHECK on gratuity_net rejects deductions above the
-- gratuity). SECURITY DEFINER; trg_20 has checked the user.
CREATE FUNCTION hr.retirement_case_deduction_effects() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_sum bigint;
BEGIN
  SELECT coalesce(sum(d.amount_poisha), 0)::bigint INTO v_sum
    FROM hr.retirement_case_deductions d WHERE d.case_id = NEW.case_id;
  UPDATE hr.retirement_cases
     SET gratuity_deductions_poisha = v_sum,
         gratuity_net_poisha        = gratuity_gross_poisha - v_sum
   WHERE id = NEW.case_id;
  RETURN NULL;
END
$$;

CREATE TRIGGER trg_40_retirement_case_deduction_effects AFTER INSERT OR UPDATE ON hr.retirement_case_deductions
  FOR EACH ROW EXECUTE FUNCTION hr.retirement_case_deduction_effects();

-- =====================================================================================
-- F. Payees
-- =====================================================================================

CREATE TABLE hr.retirement_case_payees (
  id            uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  case_id       uuid        NOT NULL REFERENCES hr.retirement_cases (id) ON DELETE RESTRICT,
  benefit       TEXT        NOT NULL CHECK (benefit IN ('gratuity', 'pension')),
  nominee_id    uuid        NULL REFERENCES hr.nominees (id) ON DELETE RESTRICT,
  payee_name    TEXT        NOT NULL,
  share_bps     INTEGER     NOT NULL CHECK (share_bps > 0 AND share_bps <= 10000),
  amount_poisha BIGINT      NOT NULL CHECK (amount_poisha >= 0),
  currency_code CHAR(3)     NOT NULL DEFAULT 'BDT',
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX retirement_case_payees_case_id_idx    ON hr.retirement_case_payees (case_id);
CREATE INDEX retirement_case_payees_nominee_id_idx ON hr.retirement_case_payees (nominee_id);
SELECT hr.attach_standard_triggers('hr.retirement_case_payees');

-- Payees are written only by the system, while the case is draft.
CREATE FUNCTION hr.check_retirement_case_payee() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_status text;
BEGIN
  IF current_user <> 'rakub_owner' THEN
    RAISE EXCEPTION 'Retirement case payees are written only by the retirement case functions'
      USING ERRCODE = 'check_violation';
  END IF;
  SELECT c.status INTO v_status FROM hr.retirement_cases c WHERE c.id = NEW.case_id;
  IF v_status IS DISTINCT FROM 'draft' THEN
    RAISE EXCEPTION 'Retirement case % is %; its payees can no longer change', NEW.case_id, v_status
      USING ERRCODE = 'check_violation';
  END IF;
  IF TG_OP = 'UPDATE' AND (NEW.case_id <> OLD.case_id OR NEW.benefit <> OLD.benefit) THEN
    RAISE EXCEPTION 'A payee cannot move to another case or benefit'
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_retirement_case_payee BEFORE INSERT OR UPDATE ON hr.retirement_case_payees
  FOR EACH ROW EXECUTE FUNCTION hr.check_retirement_case_payee();

-- After any change of a draft case: payee amounts follow the case figures. Per benefit
-- (gratuity -> gratuity_net, pension -> monthly_pension) each payee gets
-- amount x share_bps / 10000 rounded down; the remainder goes to the first payee
-- (nominee sort_order, then nominee id), so each benefit sums exactly. SECURITY DEFINER.
CREATE FUNCTION hr.retirement_case_payee_effects() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
BEGIN
  UPDATE hr.retirement_case_payees p
     SET amount_poisha = x.amount
    FROM (SELECT q.id,
                 (q.base + CASE WHEN q.rn = 1 THEN q.total - sum(q.base) OVER (PARTITION BY q.benefit)
                                ELSE 0 END)::bigint AS amount
            FROM (SELECT p2.id, p2.benefit, t.total,
                         t.total * p2.share_bps / 10000 AS base,
                         row_number() OVER (PARTITION BY p2.benefit ORDER BY n.sort_order, n.id, p2.id) AS rn
                    FROM hr.retirement_case_payees p2
                    LEFT JOIN hr.nominees n ON n.id = p2.nominee_id
                   CROSS JOIN LATERAL (SELECT CASE p2.benefit WHEN 'gratuity' THEN NEW.gratuity_net_poisha
                                                              ELSE NEW.monthly_pension_poisha END AS total) t
                   WHERE p2.case_id = NEW.id) q) x
   WHERE p.id = x.id
     AND p.amount_poisha IS DISTINCT FROM x.amount;
  RETURN NULL;
END
$$;

CREATE TRIGGER trg_40_retirement_case_payee_effects AFTER UPDATE ON hr.retirement_cases
  FOR EACH ROW WHEN (NEW.status = 'draft')
  EXECUTE FUNCTION hr.retirement_case_payee_effects();

-- =====================================================================================
-- D (functions). Propose and recalculate
-- =====================================================================================

-- Recalculates a draft case from the separation, pay, slabs, parameters, liabilities
-- and nominees. Needs create or edit on superannuation and the employee's office in
-- scope. SECURITY DEFINER: checks the permission first.
--   separation: the employee's latest issued separation (error when none);
--     death_in_service needs kind 'deceased' and service_to = date_of_death;
--     other case kinds need another kind and service_to = effective_date - 1;
--     pension_kind 'family' for death cases, else 'self'.
--   service_from = joining_date; months = whole months from service_from to
--     service_to + 1 (age()); qualifying_years_x100 = months x 100 / 12 rounded down;
--     slab years = months / 12.
--   slab: the one whose year range contains the slab years and that is valid on
--     service_to; error 'no pension slab for N years' when none.
--   last_basic = hr.pay_on(service_to).basic_poisha;
--   gross      = round_half_up(last_basic x gross_pension_bps / 10000);
--   commuted   = round_half_up(gross x pension_commutation_bps / 10000);
--   gratuity_gross = commuted x gratuity_per_taka; monthly = gross - commuted;
--   medical = pension_medical_allowance_poisha; pension_effective_from = service_to + 1.
--   Deductions: one 'audit_liability' line per hr.observation_persons row of the employee
--     with an outstanding liability (inserted, or its amount updated); an existing
--     audit_liability line whose liability is no longer outstanding is an error (lines
--     cannot be zeroed or deleted).
--   Payees: created on the first calculation ('self': the employee for each benefit with
--     share 10000; 'family': the verified 'gratuity' and 'pension' nominees on
--     service_to, error when either is missing); on later calculations they must be the
--     same people and shares. Amounts follow by trigger.
--   Finally gratuity_deductions and gratuity_net are set from the lines.
CREATE FUNCTION hr.recalculate_retirement_case(p_case_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_case     hr.retirement_cases%ROWTYPE;
  v_emp      hr.employees%ROWTYPE;
  v_sep      hr.separations%ROWTYPE;
  v_family   boolean;
  v_to       date;
  v_age      interval;
  v_months   integer;
  v_years    integer;
  v_bps      integer;
  v_basic    bigint;
  v_gross    bigint;
  v_comm     bigint;
  v_grat     bigint;
  v_comm_bps bigint;
  v_per_taka bigint;
  v_med      bigint;
  v_sum      bigint;
  v_name     text;
  v_ben      text[];
  v_nom      uuid[];
  v_names    text[];
  v_shares   integer[];
  v_count    bigint;
  v_refs     text[] := ARRAY[]::text[];
  v_stale    text;
  v_old_keys text[];
  v_new_keys text[];
  r          record;
BEGIN
  IF NOT (hr.has_permission('superannuation', 'create') OR hr.has_permission('superannuation', 'edit')) THEN
    RAISE EXCEPTION 'Calculating a retirement case needs create or edit on superannuation'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT * INTO v_case FROM hr.retirement_cases c WHERE c.id = p_case_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Retirement case % does not exist', p_case_id
      USING ERRCODE = 'no_data_found';
  END IF;
  SELECT * INTO v_emp FROM hr.employees e WHERE e.id = v_case.employee_id;
  IF NOT hr.can_see_office(COALESCE(v_emp.current_office_id, v_emp.appointed_office_id)) THEN
    RAISE EXCEPTION 'Calculating a retirement case needs the employee''s office in your scope'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF v_case.status <> 'draft' THEN
    RAISE EXCEPTION 'Retirement case % is %; it can be recalculated only while draft', p_case_id, v_case.status
      USING ERRCODE = 'check_violation';
  END IF;

  -- Separation and service period ----------------------------------------------------
  SELECT * INTO v_sep
    FROM hr.separations s
   WHERE s.employee_id = v_emp.id AND s.status = 'issued'
   ORDER BY s.effective_date DESC
   LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Employee % has no issued separation; a retirement case needs an issued separation',
      v_emp.employee_no
      USING ERRCODE = 'check_violation';
  END IF;
  v_family := v_case.case_kind IN ('death_in_service', 'death_after_retirement');
  IF v_case.case_kind = 'death_in_service' THEN
    IF v_sep.separation_kind <> 'deceased' THEN
      RAISE EXCEPTION 'A death_in_service case needs an issued separation of kind deceased (found %)',
        v_sep.separation_kind
        USING ERRCODE = 'check_violation';
    END IF;
    v_to := v_sep.date_of_death;
  ELSE
    IF v_sep.separation_kind = 'deceased' THEN
      RAISE EXCEPTION 'The employee died in service; use case kind death_in_service'
        USING ERRCODE = 'check_violation';
    END IF;
    v_to := v_sep.effective_date - 1;
  END IF;
  IF v_to < v_emp.joining_date THEN
    RAISE EXCEPTION 'Service ends (%) before the joining date %', v_to, v_emp.joining_date
      USING ERRCODE = 'check_violation';
  END IF;
  v_age    := age(v_to + 1, v_emp.joining_date);
  v_months := (extract(year FROM v_age) * 12 + extract(month FROM v_age))::integer;
  v_years  := v_months / 12;

  -- Slab, pay and amounts ------------------------------------------------------------
  SELECT s.gross_pension_bps INTO v_bps
    FROM hr.pension_service_slabs s
   WHERE s.min_years <= v_years
     AND (s.max_years IS NULL OR s.max_years >= v_years)
     AND s.effective_from <= v_to
     AND (s.effective_to IS NULL OR v_to < s.effective_to);
  IF v_bps IS NULL THEN
    RAISE EXCEPTION 'no pension slab for % years', v_years
      USING ERRCODE = 'check_violation';
  END IF;
  v_basic := (hr.pay_on(v_emp.id, v_to)).basic_poisha;
  IF v_basic IS NULL THEN
    RAISE EXCEPTION 'Employee % has no issued pay fixation valid on %', v_emp.employee_no, v_to
      USING ERRCODE = 'check_violation';
  END IF;
  v_comm_bps := hr.param('pension_commutation_bps', v_to)::bigint;
  v_per_taka := hr.param('gratuity_per_taka', v_to)::bigint;
  v_med      := hr.param('pension_medical_allowance_poisha', v_to)::bigint;
  v_gross    := (2 * v_basic * v_bps + 10000) / 20000;
  v_comm     := (2 * v_gross * v_comm_bps + 10000) / 20000;
  v_grat     := v_comm * v_per_taka;

  SELECT coalesce(sum(d.amount_poisha), 0)::bigint INTO v_sum
    FROM hr.retirement_case_deductions d WHERE d.case_id = p_case_id;
  UPDATE hr.retirement_cases
     SET pension_kind               = CASE WHEN v_family THEN 'family' ELSE 'self' END,
         service_from               = v_emp.joining_date,
         service_to                 = v_to,
         qualifying_years_x100      = v_months * 100 / 12,
         last_basic_poisha          = v_basic,
         gross_pension_bps          = v_bps,
         gross_pension_poisha       = v_gross,
         commuted_pension_poisha    = v_comm,
         gratuity_gross_poisha      = v_grat,
         gratuity_deductions_poisha = v_sum,
         gratuity_net_poisha        = v_grat - v_sum,
         monthly_pension_poisha     = v_gross - v_comm,
         medical_allowance_poisha   = v_med,
         pension_effective_from     = v_to + 1
   WHERE id = p_case_id;

  -- Automatic audit liability deductions ----------------------------------------------
  FOR r IN
    SELECT o.liability_amount_poisha - o.liability_recovered_poisha AS outstanding,
           CASE WHEN a.audit_no IS NOT NULL THEN a.audit_no || ' para ' || coalesce(ob.para_no, '?')
                ELSE 'complaint: ' || ob.title || ' [' || left(ob.id::text, 8) || ']' END AS ref
      FROM hr.observation_persons o
      JOIN hr.audit_observations ob ON ob.id = o.observation_id
      LEFT JOIN hr.audits a ON a.id = ob.audit_id
     WHERE o.employee_id = v_emp.id
       AND o.liability_amount_poisha IS NOT NULL
       AND o.liability_amount_poisha - o.liability_recovered_poisha > 0
  LOOP
    v_refs := v_refs || r.ref;
    UPDATE hr.retirement_case_deductions d
       SET amount_poisha = r.outstanding
     WHERE d.case_id = p_case_id AND d.deduction_kind = 'audit_liability' AND d.reference = r.ref
       AND d.amount_poisha <> r.outstanding;
    IF NOT EXISTS (SELECT 1 FROM hr.retirement_case_deductions d
                    WHERE d.case_id = p_case_id AND d.deduction_kind = 'audit_liability' AND d.reference = r.ref) THEN
      INSERT INTO hr.retirement_case_deductions (case_id, deduction_kind, amount_poisha, reference, remarks)
      VALUES (p_case_id, 'audit_liability', r.outstanding, r.ref, 'Outstanding audit liability');
    END IF;
  END LOOP;
  SELECT d.reference INTO v_stale
    FROM hr.retirement_case_deductions d
   WHERE d.case_id = p_case_id AND d.deduction_kind = 'audit_liability'
     AND NOT (d.reference = ANY (v_refs))
   LIMIT 1;
  IF v_stale IS NOT NULL THEN
    RAISE EXCEPTION 'The audit liability % is no longer outstanding, but its deduction line cannot be removed',
      v_stale
      USING ERRCODE = 'check_violation';
  END IF;

  -- Payees ----------------------------------------------------------------------------
  IF v_family THEN
    SELECT array_agg('gratuity'::text ORDER BY n.sort_order, n.id), array_agg(n.id ORDER BY n.sort_order, n.id),
           array_agg(n.name_en ORDER BY n.sort_order, n.id), array_agg(n.share_bps ORDER BY n.sort_order, n.id)
      INTO v_ben, v_nom, v_names, v_shares
      FROM hr.current_nominees(v_emp.id, 'gratuity', v_to) n;
    IF v_nom IS NULL THEN
      RAISE EXCEPTION 'Employee % has no verified gratuity nominee on %', v_emp.employee_no, v_to
        USING ERRCODE = 'check_violation';
    END IF;
    SELECT v_ben || array_agg('pension'::text ORDER BY n.sort_order, n.id),
           v_nom || array_agg(n.id ORDER BY n.sort_order, n.id),
           v_names || array_agg(n.name_en ORDER BY n.sort_order, n.id),
           v_shares || array_agg(n.share_bps ORDER BY n.sort_order, n.id),
           count(*)
      INTO v_ben, v_nom, v_names, v_shares, v_count
      FROM hr.current_nominees(v_emp.id, 'pension', v_to) n;
    IF v_count = 0 THEN
      RAISE EXCEPTION 'Employee % has no verified pension nominee on %', v_emp.employee_no, v_to
        USING ERRCODE = 'check_violation';
    END IF;
  ELSE
    v_name   := coalesce((hr.employee_name_on(v_emp.id, v_to)).name_en, v_emp.employee_no);
    v_ben    := ARRAY['gratuity', 'pension'];
    v_nom    := ARRAY[NULL::uuid, NULL::uuid];
    v_names  := ARRAY[v_name, v_name];
    v_shares := ARRAY[10000, 10000];
  END IF;

  SELECT array_agg(k ORDER BY k) INTO v_old_keys
    FROM (SELECT p.benefit || ':' || coalesce(p.nominee_id::text, 'employee') || ':' || p.share_bps AS k
            FROM hr.retirement_case_payees p WHERE p.case_id = p_case_id) x;
  SELECT array_agg(k ORDER BY k) INTO v_new_keys
    FROM (SELECT u.ben || ':' || coalesce(u.nom::text, 'employee') || ':' || u.share AS k
            FROM unnest(v_ben, v_nom, v_shares) AS u (ben, nom, share)) x;
  IF v_old_keys IS NULL THEN
    INSERT INTO hr.retirement_case_payees (case_id, benefit, nominee_id, payee_name, share_bps, amount_poisha)
    SELECT p_case_id, u.ben, u.nom, u.nm, u.share, 0
      FROM unnest(v_ben, v_nom, v_names, v_shares) AS u (ben, nom, nm, share);
  ELSIF v_old_keys IS DISTINCT FROM v_new_keys THEN
    RAISE EXCEPTION 'The payees of retirement case % would change; it cannot be recalculated', p_case_id
      USING ERRCODE = 'check_violation';
  END IF;

  -- Final totals (fires the payee amount trigger) -------------------------------------
  SELECT coalesce(sum(d.amount_poisha), 0)::bigint INTO v_sum
    FROM hr.retirement_case_deductions d WHERE d.case_id = p_case_id;
  UPDATE hr.retirement_cases
     SET gratuity_deductions_poisha = v_sum,
         gratuity_net_poisha        = gratuity_gross_poisha - v_sum
   WHERE id = p_case_id;
END
$$;

-- Creates a draft case for the employee and calculates it with
-- hr.recalculate_retirement_case (which checks the separation, slab, pay and nominees;
-- any error there undoes the proposal). Needs create on superannuation and the
-- employee's office in scope. SECURITY DEFINER: checks the permission first.
CREATE FUNCTION hr.propose_retirement_case(p_employee_id uuid, p_case_kind text, p_paying_office_id uuid)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_emp hr.employees%ROWTYPE;
  v_id  uuid;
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
  RETURN v_id;
END
$$;

-- =====================================================================================
-- G. Welfare fund (M20)
-- =====================================================================================

CREATE TABLE hr.welfare_schemes (
  id             uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  scheme_code    TEXT        NOT NULL UNIQUE,
  name_en        TEXT        NOT NULL,
  name_bn        TEXT        NULL,
  scheme_kind    TEXT        NOT NULL CHECK (scheme_kind IN ('scholarship', 'one_time_donation', 'monthly_donation')),
  exam_level_id  uuid        NULL REFERENCES hr.exam_levels (id) ON DELETE RESTRICT,
  min_gpa_x100   INTEGER     NULL CHECK (min_gpa_x100 > 0),
  amount_poisha  BIGINT      NOT NULL CHECK (amount_poisha > 0),
  currency_code  CHAR(3)     NOT NULL DEFAULT 'BDT',
  max_months     SMALLINT    NULL CHECK (max_months > 0),
  is_provisional BOOLEAN     NOT NULL DEFAULT true,
  is_active      BOOLEAN     NOT NULL DEFAULT true,
  sort_order     SMALLINT    NOT NULL DEFAULT 100,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  CHECK (scheme_kind <> 'monthly_donation' OR max_months IS NOT NULL)
);
CREATE INDEX welfare_schemes_exam_level_id_idx ON hr.welfare_schemes (exam_level_id);
SELECT hr.attach_standard_triggers('hr.welfare_schemes');

CREATE TABLE hr.welfare_applications (
  id                   uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  application_no       TEXT        NOT NULL UNIQUE,   -- from the despatch_no sequence when empty
  employee_id          uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  scheme_id            uuid        NOT NULL REFERENCES hr.welfare_schemes (id) ON DELETE RESTRICT,
  beneficiary_name     TEXT        NOT NULL,
  beneficiary_relation TEXT        NOT NULL
                         CHECK (beneficiary_relation IN ('self', 'spouse', 'son', 'daughter', 'nominee', 'other')),
  exam_year            SMALLINT    NULL,
  gpa_x100             INTEGER     NULL CHECK (gpa_x100 > 0),
  institution          TEXT        NULL,
  event_date           DATE        NULL,
  amount_poisha        BIGINT      NOT NULL CHECK (amount_poisha > 0),
  currency_code        CHAR(3)     NOT NULL DEFAULT 'BDT',
  month_from           DATE        NULL,
  month_to             DATE        NULL,
  status               TEXT        NOT NULL DEFAULT 'submitted'
                         CHECK (status IN ('submitted', 'approved', 'rejected', 'paid', 'closed', 'withdrawn')),
  submitted_by         uuid        NOT NULL DEFAULT hr.current_user_id()
                         REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  approved_by          uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  approved_at          timestamptz NULL,
  reject_reason        TEXT        NULL,
  paid_on              DATE        NULL,
  payment_ref          TEXT        NULL,
  created_at           timestamptz NOT NULL DEFAULT now(),
  updated_at           timestamptz NOT NULL DEFAULT now(),
  CHECK (status <> 'rejected' OR reject_reason IS NOT NULL),
  CHECK (status <> 'paid' OR (paid_on IS NOT NULL AND payment_ref IS NOT NULL))
);
CREATE INDEX welfare_applications_employee_id_idx  ON hr.welfare_applications (employee_id);
CREATE INDEX welfare_applications_scheme_id_idx    ON hr.welfare_applications (scheme_id);
CREATE INDEX welfare_applications_submitted_by_idx ON hr.welfare_applications (submitted_by);
CREATE INDEX welfare_applications_approved_by_idx  ON hr.welfare_applications (approved_by);
-- One scholarship per employee, beneficiary, scheme and exam year.
CREATE UNIQUE INDEX welfare_applications_scholarship_uq
  ON hr.welfare_applications (employee_id, beneficiary_name, scheme_id, exam_year);
SELECT hr.attach_standard_triggers('hr.welfare_applications');

-- Insert: submitted without decision or payment data; application_no from the
-- despatch_no sequence when empty. Rules (insert, edits while submitted, approval):
--   amount <= the scheme amount;
--   scholarship: exam_year, beneficiary son or daughter, gpa_x100 >= min_gpa_x100 when the
--     scheme has a minimum;
--   donations: event_date;
--   monthly: month_from and month_to on the 1st, month_from <= month_to <=
--     month_from + (max_months - 1) months;
--   schemes whose code contains 'death': the employee is deceased (an issued 'deceased'
--     separation or current status 'deceased');
--   schemes whose code contains 'post_retirement': current status kind separated with
--     code retired or self_retired.
-- Transitions: submitted->approved (approve on welfare_fund, not submitted_by),
-- submitted->rejected (approve; reject_reason), submitted->withdrawn (the employee or the
-- submitter), approved->paid (scholarship / one-time; edit; paid_on and payment_ref),
-- approved->closed (monthly; system). rejected, paid, closed and withdrawn never change.
CREATE FUNCTION hr.check_welfare_application() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system  boolean := current_user = 'rakub_owner';
  v_me      uuid    := hr.current_user_id();
  v_own     boolean;
  v_scheme  hr.welfare_schemes%ROWTYPE;
  v_code    text;
  v_kind    text;
  v_allowed text[];
  v_changed text[];
  v_rules   boolean := false;
BEGIN
  SELECT * INTO v_scheme FROM hr.welfare_schemes s WHERE s.id = NEW.scheme_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Welfare scheme % does not exist', NEW.scheme_id
      USING ERRCODE = 'foreign_key_violation';
  END IF;
  v_own := coalesce(hr.current_employee_id() = NEW.employee_id, false);

  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'submitted' OR NEW.approved_by IS NOT NULL OR NEW.approved_at IS NOT NULL
       OR NEW.paid_on IS NOT NULL OR NEW.payment_ref IS NOT NULL OR NEW.reject_reason IS NOT NULL THEN
      RAISE EXCEPTION 'A new welfare application must start as submitted without decision or payment data'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system AND NEW.submitted_by IS DISTINCT FROM v_me THEN
      RAISE EXCEPTION 'submitted_by must be the current user'
        USING ERRCODE = 'check_violation';
    END IF;
    IF coalesce(btrim(NEW.application_no), '') = '' THEN
      NEW.application_no := hr.next_number('despatch_no');
    END IF;
    v_rules := true;
  ELSE
    IF NEW.employee_id <> OLD.employee_id OR NEW.scheme_id <> OLD.scheme_id
       OR NEW.submitted_by <> OLD.submitted_by OR NEW.application_no <> OLD.application_no THEN
      RAISE EXCEPTION 'employee_id, scheme_id, submitted_by and application_no of a welfare application cannot change'
        USING ERRCODE = 'check_violation';
    END IF;
    IF OLD.status IN ('rejected', 'paid', 'closed', 'withdrawn') THEN
      RAISE EXCEPTION 'Welfare application % is %; it can no longer change', OLD.application_no, OLD.status
        USING ERRCODE = 'check_violation';
    END IF;

    IF NEW.status = OLD.status THEN
      IF OLD.status = 'submitted' THEN
        v_allowed := ARRAY['updated_at', 'beneficiary_name', 'beneficiary_relation', 'exam_year', 'gpa_x100',
                           'institution', 'event_date', 'amount_poisha', 'month_from', 'month_to'];
      ELSE
        v_allowed := ARRAY['updated_at'];
      END IF;
    ELSIF OLD.status = 'submitted' AND NEW.status = 'approved' THEN
      v_allowed := ARRAY['updated_at', 'status', 'approved_by', 'approved_at'];
    ELSIF OLD.status = 'submitted' AND NEW.status = 'rejected' THEN
      v_allowed := ARRAY['updated_at', 'status', 'reject_reason'];
    ELSIF OLD.status = 'submitted' AND NEW.status = 'withdrawn' THEN
      v_allowed := ARRAY['updated_at', 'status'];
    ELSIF OLD.status = 'approved' AND NEW.status = 'paid' THEN
      v_allowed := ARRAY['updated_at', 'status', 'paid_on', 'payment_ref'];
    ELSIF OLD.status = 'approved' AND NEW.status = 'closed' THEN
      v_allowed := ARRAY['updated_at', 'status'];
    ELSE
      RAISE EXCEPTION 'A welfare application cannot go from % to %', OLD.status, NEW.status
        USING ERRCODE = 'check_violation';
    END IF;
    SELECT array_agg(n.key ORDER BY n.key) INTO v_changed
      FROM jsonb_each(to_jsonb(NEW)) AS n (key, value)
     WHERE (to_jsonb(OLD) -> n.key) IS DISTINCT FROM n.value
       AND n.key <> ALL (v_allowed);
    IF v_changed IS NOT NULL THEN
      RAISE EXCEPTION 'Welfare application % (% -> %): % cannot be changed', OLD.application_no, OLD.status,
        NEW.status, array_to_string(v_changed, ', ')
        USING ERRCODE = 'check_violation';
    END IF;

    IF NEW.status = OLD.status THEN
      IF OLD.status = 'submitted' THEN
        IF NOT v_system AND NOT (v_own OR v_me IS NOT DISTINCT FROM OLD.submitted_by) THEN
          RAISE EXCEPTION 'Only the employee or the submitter can change a submitted welfare application'
            USING ERRCODE = 'insufficient_privilege';
        END IF;
        v_rules := true;
      END IF;

    ELSIF NEW.status IN ('approved', 'rejected') THEN
      IF NOT v_system THEN
        IF NOT hr.has_permission('welfare_fund', 'approve') THEN
          RAISE EXCEPTION 'Deciding a welfare application needs approve on welfare_fund'
            USING ERRCODE = 'insufficient_privilege';
        END IF;
        IF NOT hr.can_see_employee(NEW.employee_id) THEN
          RAISE EXCEPTION 'Deciding a welfare application needs the employee visible'
            USING ERRCODE = 'insufficient_privilege';
        END IF;
        IF v_me IS NOT DISTINCT FROM OLD.submitted_by THEN
          RAISE EXCEPTION 'The submitter cannot decide their own welfare application'
            USING ERRCODE = 'check_violation';
        END IF;
      END IF;
      IF NEW.status = 'approved' THEN
        NEW.approved_by := v_me;
        NEW.approved_at := now();
        v_rules := true;
      ELSIF coalesce(btrim(NEW.reject_reason), '') = '' THEN
        RAISE EXCEPTION 'Rejecting a welfare application needs a reject_reason'
          USING ERRCODE = 'check_violation';
      END IF;

    ELSIF NEW.status = 'withdrawn' THEN
      IF NOT v_system AND NOT (v_own OR v_me IS NOT DISTINCT FROM OLD.submitted_by) THEN
        RAISE EXCEPTION 'Only the employee or the submitter can withdraw a welfare application'
          USING ERRCODE = 'insufficient_privilege';
      END IF;

    ELSIF NEW.status = 'paid' THEN
      IF v_scheme.scheme_kind = 'monthly_donation' THEN
        RAISE EXCEPTION 'A monthly donation is paid month by month (hr.welfare_monthly_payments)'
          USING ERRCODE = 'check_violation';
      END IF;
      IF NOT v_system AND NOT (hr.has_permission('welfare_fund', 'edit') AND hr.can_see_employee(NEW.employee_id)) THEN
        RAISE EXCEPTION 'Recording a welfare payment needs edit on welfare_fund and the employee visible'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      IF NEW.paid_on IS NULL OR coalesce(btrim(NEW.payment_ref), '') = '' THEN
        RAISE EXCEPTION 'A paid welfare application needs paid_on and payment_ref'
          USING ERRCODE = 'check_violation';
      END IF;

    ELSIF NEW.status = 'closed' THEN
      IF NOT v_system THEN
        RAISE EXCEPTION 'A monthly welfare application is closed by the system when its last month is paid'
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
  END IF;

  -- Rules ----------------------------------------------------------------------------
  IF v_rules THEN
    IF NEW.amount_poisha > v_scheme.amount_poisha THEN
      RAISE EXCEPTION 'Amount % poisha is above the scheme amount % poisha', NEW.amount_poisha, v_scheme.amount_poisha
        USING ERRCODE = 'check_violation';
    END IF;
    IF v_scheme.scheme_kind = 'scholarship' THEN
      IF NEW.exam_year IS NULL THEN
        RAISE EXCEPTION 'A scholarship needs exam_year'
          USING ERRCODE = 'check_violation';
      END IF;
      IF NEW.beneficiary_relation NOT IN ('son', 'daughter') THEN
        RAISE EXCEPTION 'A scholarship is for a son or daughter (got %)', NEW.beneficiary_relation
          USING ERRCODE = 'check_violation';
      END IF;
      IF v_scheme.min_gpa_x100 IS NOT NULL
         AND (NEW.gpa_x100 IS NULL OR NEW.gpa_x100 < v_scheme.min_gpa_x100) THEN
        RAISE EXCEPTION 'GPA % is below the scheme minimum %', NEW.gpa_x100, v_scheme.min_gpa_x100
          USING ERRCODE = 'check_violation';
      END IF;
    ELSE
      IF NEW.event_date IS NULL THEN
        RAISE EXCEPTION 'A donation needs event_date'
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
    IF v_scheme.scheme_kind = 'monthly_donation' THEN
      IF NEW.month_from IS NULL OR NEW.month_to IS NULL
         OR extract(day FROM NEW.month_from) <> 1 OR extract(day FROM NEW.month_to) <> 1 THEN
        RAISE EXCEPTION 'A monthly donation needs month_from and month_to on the 1st of a month'
          USING ERRCODE = 'check_violation';
      END IF;
      IF NEW.month_to < NEW.month_from
         OR NEW.month_to > (NEW.month_from + make_interval(months => v_scheme.max_months - 1))::date THEN
        RAISE EXCEPTION 'month_to must be between % and % (at most % months)', NEW.month_from,
          (NEW.month_from + make_interval(months => v_scheme.max_months - 1))::date, v_scheme.max_months
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
    IF v_scheme.scheme_code LIKE '%death%' THEN
      IF NOT EXISTS (SELECT 1 FROM hr.separations s
                      WHERE s.employee_id = NEW.employee_id AND s.status = 'issued'
                        AND s.separation_kind = 'deceased')
         AND NOT EXISTS (SELECT 1 FROM hr.employees e JOIN hr.employment_statuses st ON st.id = e.current_status_id
                          WHERE e.id = NEW.employee_id AND st.status_code = 'deceased') THEN
        RAISE EXCEPTION 'Scheme % is for a deceased employee; the employee is not recorded as deceased',
          v_scheme.scheme_code
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
    IF v_scheme.scheme_code LIKE '%post_retirement%' THEN
      SELECT st.status_kind || ':' || st.status_code INTO v_code
        FROM hr.employees e JOIN hr.employment_statuses st ON st.id = e.current_status_id
       WHERE e.id = NEW.employee_id;
      IF v_code IS NULL OR v_code NOT IN ('separated:retired', 'separated:self_retired') THEN
        RAISE EXCEPTION 'Scheme % is for a retired employee (current status %)', v_scheme.scheme_code, v_code
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_welfare_application BEFORE INSERT OR UPDATE ON hr.welfare_applications
  FOR EACH ROW EXECUTE FUNCTION hr.check_welfare_application();

CREATE TABLE hr.welfare_monthly_payments (
  id             uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  application_id uuid        NOT NULL REFERENCES hr.welfare_applications (id) ON DELETE RESTRICT,
  pay_month      DATE        NOT NULL CHECK (extract(day FROM pay_month) = 1),
  amount_poisha  BIGINT      NOT NULL CHECK (amount_poisha > 0),
  currency_code  CHAR(3)     NOT NULL DEFAULT 'BDT',
  paid_on        DATE        NULL,
  payment_ref    TEXT        NULL,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  UNIQUE (application_id, pay_month),           -- also serves the application_id foreign key
  CHECK ((paid_on IS NULL) = (payment_ref IS NULL))
);
SELECT hr.attach_standard_triggers('hr.welfare_monthly_payments');

-- Rows are inserted only by hr.generate_welfare_monthly. Update: only paid_on and
-- payment_ref, both at once, with edit on welfare_fund; a paid row never changes.
CREATE FUNCTION hr.check_welfare_monthly_payment() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system  boolean := current_user = 'rakub_owner';
  v_changed text[];
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NOT v_system THEN
      RAISE EXCEPTION 'Monthly welfare payments are created only by hr.generate_welfare_monthly'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.paid_on IS NOT NULL THEN
      RAISE EXCEPTION 'A new monthly welfare payment cannot be paid already'
        USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
  END IF;
  IF OLD.paid_on IS NOT NULL THEN
    RAISE EXCEPTION 'Monthly welfare payment % was paid on %; it can no longer change', OLD.id, OLD.paid_on
      USING ERRCODE = 'check_violation';
  END IF;
  SELECT array_agg(n.key ORDER BY n.key) INTO v_changed
    FROM jsonb_each(to_jsonb(NEW)) AS n (key, value)
   WHERE (to_jsonb(OLD) -> n.key) IS DISTINCT FROM n.value
     AND n.key NOT IN ('updated_at', 'paid_on', 'payment_ref');
  IF v_changed IS NOT NULL THEN
    RAISE EXCEPTION 'Monthly welfare payment %: % cannot be changed', OLD.id, array_to_string(v_changed, ', ')
      USING ERRCODE = 'check_violation';
  END IF;
  IF NEW.paid_on IS NULL OR coalesce(btrim(NEW.payment_ref), '') = '' THEN
    RAISE EXCEPTION 'Paying a monthly welfare payment needs paid_on and payment_ref'
      USING ERRCODE = 'check_violation';
  END IF;
  IF NOT v_system AND NOT hr.has_permission('welfare_fund', 'edit') THEN
    RAISE EXCEPTION 'Recording a welfare payment needs edit on welfare_fund'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_welfare_monthly_payment BEFORE INSERT OR UPDATE ON hr.welfare_monthly_payments
  FOR EACH ROW EXECUTE FUNCTION hr.check_welfare_monthly_payment();

CREATE TABLE hr.welfare_fund_ledger (
  id                 uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  entry_date         DATE        NOT NULL,
  entry_kind         TEXT        NOT NULL CHECK (entry_kind IN ('opening', 'contribution', 'payment', 'adjustment')),
  entry_side         TEXT        NOT NULL CHECK (entry_side IN ('credit', 'debit')),
  amount_poisha      BIGINT      NOT NULL CHECK (amount_poisha > 0),
  currency_code      CHAR(3)     NOT NULL DEFAULT 'BDT',
  application_id     uuid        NULL REFERENCES hr.welfare_applications (id) ON DELETE RESTRICT,
  monthly_payment_id uuid        NULL REFERENCES hr.welfare_monthly_payments (id) ON DELETE RESTRICT,
  remarks            TEXT        NULL,
  created_by         uuid        NOT NULL DEFAULT hr.current_user_id()
                       REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  created_at         timestamptz NOT NULL DEFAULT now(),
  -- Each kind has a fixed side, except adjustment.
  CHECK ((entry_kind IN ('opening', 'contribution') AND entry_side = 'credit')
      OR (entry_kind = 'payment' AND entry_side = 'debit')
      OR entry_kind = 'adjustment')
);
CREATE INDEX welfare_fund_ledger_entry_date_idx         ON hr.welfare_fund_ledger (entry_date);
CREATE INDEX welfare_fund_ledger_application_id_idx     ON hr.welfare_fund_ledger (application_id);
CREATE INDEX welfare_fund_ledger_monthly_payment_id_idx ON hr.welfare_fund_ledger (monthly_payment_id);
CREATE INDEX welfare_fund_ledger_created_by_idx         ON hr.welfare_fund_ledger (created_by);
SELECT hr.attach_standard_triggers('hr.welfare_fund_ledger');

-- UPDATE is always rejected. opening and adjustment need approve on welfare_fund,
-- all-offices scope and remarks (created_by = the current user); payment and
-- contribution rows are written only by the system.
CREATE FUNCTION hr.check_welfare_fund_ledger() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system boolean := current_user = 'rakub_owner';
BEGIN
  IF TG_OP = 'UPDATE' THEN
    RAISE EXCEPTION 'The welfare fund ledger is append-only; add an adjustment row instead'
      USING ERRCODE = 'check_violation';
  END IF;
  IF NEW.entry_kind IN ('opening', 'adjustment') THEN
    IF coalesce(btrim(NEW.remarks), '') = '' THEN
      RAISE EXCEPTION 'An % welfare fund ledger row needs remarks', NEW.entry_kind
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system THEN
      IF NEW.created_by IS DISTINCT FROM hr.current_user_id() THEN
        RAISE EXCEPTION 'created_by must be the current user'
          USING ERRCODE = 'check_violation';
      END IF;
      IF NOT (hr.has_permission('welfare_fund', 'approve') AND hr.has_all_offices()) THEN
        RAISE EXCEPTION 'An % welfare fund ledger row needs approve on welfare_fund and all-offices scope',
          NEW.entry_kind
          USING ERRCODE = 'insufficient_privilege';
      END IF;
    END IF;
  ELSIF NOT v_system THEN
    RAISE EXCEPTION 'Welfare fund ledger rows of kind % are written only by the welfare functions', NEW.entry_kind
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_welfare_fund_ledger BEFORE INSERT OR UPDATE ON hr.welfare_fund_ledger
  FOR EACH ROW EXECUTE FUNCTION hr.check_welfare_fund_ledger();

-- On approved -> paid (scholarship / one-time): a 'payment' debit on paid_on.
-- SECURITY DEFINER (system row); trg_20 has checked the user.
CREATE FUNCTION hr.welfare_application_paid_effects() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
BEGIN
  INSERT INTO hr.welfare_fund_ledger (entry_date, entry_kind, entry_side, amount_poisha, application_id, remarks)
  VALUES (NEW.paid_on, 'payment', 'debit', NEW.amount_poisha, NEW.id,
          'Welfare payment ' || NEW.application_no);
  RETURN NULL;
END
$$;

CREATE TRIGGER trg_40_welfare_application_paid_effects AFTER UPDATE ON hr.welfare_applications
  FOR EACH ROW WHEN (OLD.status = 'approved' AND NEW.status = 'paid')
  EXECUTE FUNCTION hr.welfare_application_paid_effects();

-- On a monthly row being paid: a 'payment' debit on paid_on; when every month from
-- month_from to month_to has a paid row, the application becomes 'closed'.
-- SECURITY DEFINER (system rows); trg_20 has checked the user.
CREATE FUNCTION hr.welfare_monthly_paid_effects() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_app    hr.welfare_applications%ROWTYPE;
  v_months integer;
  v_paid   integer;
BEGIN
  SELECT * INTO v_app FROM hr.welfare_applications a WHERE a.id = NEW.application_id;
  INSERT INTO hr.welfare_fund_ledger (entry_date, entry_kind, entry_side, amount_poisha, application_id,
                                      monthly_payment_id, remarks)
  VALUES (NEW.paid_on, 'payment', 'debit', NEW.amount_poisha, NEW.application_id, NEW.id,
          'Welfare monthly payment ' || v_app.application_no || ' ' || to_char(NEW.pay_month, 'YYYY-MM'));
  v_months := (extract(year FROM age(v_app.month_to, v_app.month_from)) * 12
               + extract(month FROM age(v_app.month_to, v_app.month_from)))::integer + 1;
  SELECT count(*) INTO v_paid
    FROM hr.welfare_monthly_payments m
   WHERE m.application_id = v_app.id AND m.paid_on IS NOT NULL
     AND m.pay_month BETWEEN v_app.month_from AND v_app.month_to;
  IF v_app.status = 'approved' AND v_paid >= v_months THEN
    UPDATE hr.welfare_applications SET status = 'closed' WHERE id = v_app.id;
  END IF;
  RETURN NULL;
END
$$;

CREATE TRIGGER trg_40_welfare_monthly_paid_effects AFTER UPDATE ON hr.welfare_monthly_payments
  FOR EACH ROW WHEN (OLD.paid_on IS NULL AND NEW.paid_on IS NOT NULL)
  EXECUTE FUNCTION hr.welfare_monthly_paid_effects();

-- One row per approved monthly application whose month_from .. month_to covers p_month
-- (the 1st of a month), for the application's amount. Idempotent. Needs edit on
-- welfare_fund. Returns the rows added. SECURITY DEFINER: checks the permission first.
CREATE FUNCTION hr.generate_welfare_monthly(p_month date) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_count integer;
BEGIN
  IF NOT hr.has_permission('welfare_fund', 'edit') THEN
    RAISE EXCEPTION 'Generating monthly welfare payments needs edit on welfare_fund'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_month IS NULL OR extract(day FROM p_month) <> 1 THEN
    RAISE EXCEPTION 'generate_welfare_monthly: % is not the 1st of a month', p_month
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  INSERT INTO hr.welfare_monthly_payments (application_id, pay_month, amount_poisha)
  SELECT a.id, p_month, a.amount_poisha
    FROM hr.welfare_applications a
    JOIN hr.welfare_schemes s ON s.id = a.scheme_id
   WHERE s.scheme_kind = 'monthly_donation'
     AND a.status = 'approved'
     AND a.month_from <= p_month
     AND a.month_to >= p_month
  ON CONFLICT (application_id, pay_month) DO NOTHING;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END
$$;

-- Credits minus debits with entry_date <= p_as_of (RLS applies).
CREATE FUNCTION hr.welfare_fund_balance(p_as_of date) RETURNS bigint
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
  SELECT coalesce(sum(CASE l.entry_side WHEN 'credit' THEN l.amount_poisha ELSE -l.amount_poisha END), 0)::bigint
    FROM hr.welfare_fund_ledger l
   WHERE l.entry_date <= p_as_of
$$;

-- =====================================================================================
-- H. Views (RLS applies through security_invoker)
-- =====================================================================================

-- Leave encashment register: despatch, name, last designation and posting, basic,
-- months due (days_x100 / 3000, 2 decimals), amount, status.
CREATE VIEW hr.v_leave_encashment_register WITH (security_invoker = true) AS
SELECT x.id                AS encashment_id,
       x.employee_id,
       x.despatch_no,
       x.despatch_date,
       e.employee_no,
       nm.name_en,
       d.name_en           AS last_designation,
       o.name_en           AS last_posting,
       x.encash_date,
       x.basic_poisha,
       x.days_x100,
       to_char(x.days_x100::numeric / 3000, 'FM9999990.00') AS months_due,
       x.amount_poisha,
       x.status,
       x.paid_on,
       x.payment_ref,
       po.name_en          AS paying_office
  FROM hr.leave_encashments x
  JOIN hr.employees e         ON e.id = x.employee_id
  LEFT JOIN hr.designations d ON d.id = e.current_designation_id
  LEFT JOIN hr.offices o      ON o.id = COALESCE(e.current_office_id, e.appointed_office_id)
  LEFT JOIN hr.offices po     ON po.id = x.paying_office_id
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = e.id
        AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to);

CREATE VIEW hr.v_prl_sanction_register WITH (security_invoker = true) AS
SELECT p.id                AS sanction_id,
       p.employee_id,
       p.despatch_no,
       p.despatch_date,
       e.employee_no,
       nm.name_en,
       nm.father_name_en,
       d.name_en           AS last_designation,
       o.name_en           AS last_posting,
       p.prl_from,
       p.prl_to,
       p.status,
       p.approved_at
  FROM hr.prl_sanctions p
  JOIN hr.employees e         ON e.id = p.employee_id
  LEFT JOIN hr.designations d ON d.id = p.last_designation_id
  LEFT JOIN hr.offices o      ON o.id = p.last_office_id
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = e.id
        AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to);

CREATE VIEW hr.v_gratuity_register WITH (security_invoker = true) AS
SELECT c.id                         AS case_id,
       c.employee_id,
       c.gratuity_despatch_no       AS despatch_no,
       c.gratuity_despatch_date     AS despatch_date,
       e.employee_no,
       nm.name_en,
       nm.father_name_en,
       d.name_en                    AS last_designation,
       o.name_en                    AS last_posting,
       c.case_kind,
       c.pension_kind,
       c.gratuity_gross_poisha      AS total_gratuity_poisha,
       c.gratuity_deductions_poisha AS total_deduction_poisha,
       c.gratuity_net_poisha        AS net_poisha,
       po.name_en                   AS paying_branch,
       c.status,
       c.gratuity_paid_on,
       c.gratuity_payment_ref
  FROM hr.retirement_cases c
  JOIN hr.employees e         ON e.id = c.employee_id
  JOIN hr.offices po          ON po.id = c.paying_office_id
  LEFT JOIN hr.designations d ON d.id = e.current_designation_id
  LEFT JOIN hr.offices o      ON o.id = COALESCE(e.current_office_id, e.appointed_office_id)
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = e.id
        AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to);

CREATE VIEW hr.v_pension_register WITH (security_invoker = true) AS
SELECT c.id                       AS case_id,
       c.employee_id,
       c.pension_despatch_no      AS despatch_no,
       c.pension_despatch_date    AS despatch_date,
       e.employee_no,
       nm.name_en,
       nm.father_name_en,
       d.name_en                  AS last_designation,
       o.name_en                  AS last_posting,
       c.monthly_pension_poisha,
       c.medical_allowance_poisha,
       c.pension_effective_from   AS effective_date,
       po.name_en                 AS paying_branch,
       c.pension_kind,
       c.status
  FROM hr.retirement_cases c
  JOIN hr.employees e         ON e.id = c.employee_id
  JOIN hr.offices po          ON po.id = c.paying_office_id
  LEFT JOIN hr.designations d ON d.id = e.current_designation_id
  LEFT JOIN hr.offices o      ON o.id = COALESCE(e.current_office_id, e.appointed_office_id)
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = e.id
        AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to);

-- Gratuity provision: employees with status kind active, suspended or prl; service from
-- joining_date to today (whole months as in the retirement case), current basic, and the
-- gratuity they would get if they retired today with the same formula (NULL when no
-- slab applies or no current basic).
CREATE VIEW hr.v_gratuity_provision WITH (security_invoker = true) AS
WITH prm AS (
  SELECT hr.param('pension_commutation_bps')::bigint  AS comm_bps,
         hr.param('gratuity_per_taka')::bigint         AS per_taka
), svc AS (
  SELECT e.id AS employee_id, e.employee_no, e.joining_date, e.current_basic_poisha,
         e.current_office_id, e.current_designation_id,
         (extract(year FROM age(current_date + 1, e.joining_date)) * 12
          + extract(month FROM age(current_date + 1, e.joining_date)))::integer AS months
    FROM hr.employees e
    JOIN hr.employment_statuses st ON st.id = e.current_status_id
   WHERE st.status_kind IN ('active', 'suspended', 'prl')
)
SELECT s.employee_id,
       s.employee_no,
       nm.name_en,
       d.name_en                          AS designation,
       o.name_en                          AS office,
       s.joining_date,
       s.months / 12                      AS years_of_service,
       s.months * 100 / 12                AS qualifying_years_x100,
       s.current_basic_poisha,
       sl.gross_pension_bps,
       CASE WHEN sl.gross_pension_bps IS NOT NULL AND s.current_basic_poisha IS NOT NULL THEN
         ((2 * ((2 * s.current_basic_poisha * sl.gross_pension_bps + 10000) / 20000) * prm.comm_bps + 10000)
            / 20000) * prm.per_taka
       END                                AS estimated_gratuity_poisha
  FROM svc s
 CROSS JOIN prm
  LEFT JOIN hr.pension_service_slabs sl
         ON sl.min_years <= s.months / 12
        AND (sl.max_years IS NULL OR sl.max_years >= s.months / 12)
        AND sl.effective_from <= current_date
        AND (sl.effective_to IS NULL OR current_date < sl.effective_to)
  LEFT JOIN hr.designations d ON d.id = s.current_designation_id
  LEFT JOIN hr.offices o      ON o.id = s.current_office_id
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = s.employee_id
        AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to);

CREATE VIEW hr.v_welfare_register WITH (security_invoker = true) AS
SELECT a.id                 AS application_id,
       a.application_no,
       a.employee_id,
       e.employee_no,
       nm.name_en,
       o.name_en            AS office,
       s.scheme_code,
       s.name_en            AS scheme,
       s.scheme_kind,
       a.beneficiary_name,
       a.beneficiary_relation,
       a.exam_year,
       a.gpa_x100,
       a.institution,
       a.event_date,
       a.amount_poisha,
       a.month_from,
       a.month_to,
       a.status,
       a.approved_at,
       a.paid_on,
       a.payment_ref,
       (SELECT count(*) FROM hr.welfare_monthly_payments m
         WHERE m.application_id = a.id AND m.paid_on IS NOT NULL)::integer AS months_paid
  FROM hr.welfare_applications a
  JOIN hr.welfare_schemes s ON s.id = a.scheme_id
  JOIN hr.employees e       ON e.id = a.employee_id
  LEFT JOIN hr.offices o    ON o.id = COALESCE(e.current_office_id, e.appointed_office_id)
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = e.id
        AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to);

-- =====================================================================================
-- I. Row-level security
-- =====================================================================================

ALTER TABLE hr.prl_sanctions              ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.prl_sanctions              FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.pension_service_slabs      ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.pension_service_slabs      FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.retirement_cases           ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.retirement_cases           FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.retirement_case_deductions ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.retirement_case_deductions FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.retirement_case_payees     ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.retirement_case_payees     FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.welfare_schemes            ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.welfare_schemes            FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.welfare_applications       ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.welfare_applications       FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.welfare_monthly_payments   ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.welfare_monthly_payments   FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.welfare_fund_ledger        ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.welfare_fund_ledger        FORCE ROW LEVEL SECURITY;

CREATE POLICY owner_all ON hr.prl_sanctions              FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.pension_service_slabs      FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.retirement_cases           FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.retirement_case_deductions FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.retirement_case_payees     FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.welfare_schemes            FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.welfare_applications       FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.welfare_monthly_payments   FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.welfare_fund_ledger        FOR ALL TO rakub_owner USING (true) WITH CHECK (true);

-- PRL sanctions: superannuation view and the employee visible, or the user's own.
-- Insert: create and the employee visible. Update: create, edit or approve and the
-- employee visible (the trigger decides which step each may take).
CREATE POLICY prl_sanctions_select ON hr.prl_sanctions FOR SELECT TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('superannuation', 'view')) AND hr.can_see_employee(employee_id))
         OR employee_id = (SELECT hr.current_employee_id()));
CREATE POLICY prl_sanctions_insert ON hr.prl_sanctions FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('superannuation', 'create')) AND hr.can_see_employee(employee_id));
CREATE POLICY prl_sanctions_update ON hr.prl_sanctions FOR UPDATE TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('superannuation', 'create')) OR (SELECT hr.has_permission('superannuation', 'edit'))
          OR (SELECT hr.has_permission('superannuation', 'approve')))
         AND hr.can_see_employee(employee_id))
  WITH CHECK (((SELECT hr.has_permission('superannuation', 'create')) OR (SELECT hr.has_permission('superannuation', 'edit'))
               OR (SELECT hr.has_permission('superannuation', 'approve')))
              AND hr.can_see_employee(employee_id));

-- Slabs: readable by every signed-in role; writes need superannuation edit.
CREATE POLICY pension_service_slabs_select ON hr.pension_service_slabs FOR SELECT TO rakub_app, rakub_report
  USING (true);
CREATE POLICY pension_service_slabs_insert ON hr.pension_service_slabs FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('superannuation', 'edit')));
CREATE POLICY pension_service_slabs_update ON hr.pension_service_slabs FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('superannuation', 'edit')))
  WITH CHECK ((SELECT hr.has_permission('superannuation', 'edit')));

-- Retirement cases: read as sanctions. Created only by hr.propose_retirement_case (no
-- insert policy). Update: create, edit or approve and the employee visible.
CREATE POLICY retirement_cases_select ON hr.retirement_cases FOR SELECT TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('superannuation', 'view')) AND hr.can_see_employee(employee_id))
         OR employee_id = (SELECT hr.current_employee_id()));
CREATE POLICY retirement_cases_update ON hr.retirement_cases FOR UPDATE TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('superannuation', 'create')) OR (SELECT hr.has_permission('superannuation', 'edit'))
          OR (SELECT hr.has_permission('superannuation', 'approve')))
         AND hr.can_see_employee(employee_id))
  WITH CHECK (((SELECT hr.has_permission('superannuation', 'create')) OR (SELECT hr.has_permission('superannuation', 'edit'))
               OR (SELECT hr.has_permission('superannuation', 'approve')))
              AND hr.can_see_employee(employee_id));

-- Deductions: read when the case is visible; insert/update with create or edit and the
-- case visible (the trigger keeps them to draft cases and manual kinds).
CREATE POLICY retirement_case_deductions_select ON hr.retirement_case_deductions FOR SELECT TO rakub_app, rakub_report
  USING (EXISTS (SELECT 1 FROM hr.retirement_cases c WHERE c.id = case_id));
CREATE POLICY retirement_case_deductions_insert ON hr.retirement_case_deductions FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (((SELECT hr.has_permission('superannuation', 'create')) OR (SELECT hr.has_permission('superannuation', 'edit')))
              AND EXISTS (SELECT 1 FROM hr.retirement_cases c WHERE c.id = case_id));
CREATE POLICY retirement_case_deductions_update ON hr.retirement_case_deductions FOR UPDATE TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('superannuation', 'create')) OR (SELECT hr.has_permission('superannuation', 'edit')))
         AND EXISTS (SELECT 1 FROM hr.retirement_cases c WHERE c.id = case_id))
  WITH CHECK (((SELECT hr.has_permission('superannuation', 'create')) OR (SELECT hr.has_permission('superannuation', 'edit')))
              AND EXISTS (SELECT 1 FROM hr.retirement_cases c WHERE c.id = case_id));

-- Payees: read when the case is visible; written only by the system.
CREATE POLICY retirement_case_payees_select ON hr.retirement_case_payees FOR SELECT TO rakub_app, rakub_report
  USING (EXISTS (SELECT 1 FROM hr.retirement_cases c WHERE c.id = case_id));

-- Leave encashments (015 policies stay): superannuation users may also read them (view
-- and the employee visible) and pay them (approve and the employee visible; the trigger
-- allows them only approved -> paid).
CREATE POLICY leave_encashments_select_superannuation ON hr.leave_encashments FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('superannuation', 'view')) AND hr.can_see_employee(employee_id));
CREATE POLICY leave_encashments_pay ON hr.leave_encashments FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('superannuation', 'approve')) AND hr.can_see_employee(employee_id))
  WITH CHECK ((SELECT hr.has_permission('superannuation', 'approve')) AND hr.can_see_employee(employee_id));

-- Welfare schemes: readable by every signed-in role; writes need welfare_fund edit.
CREATE POLICY welfare_schemes_select ON hr.welfare_schemes FOR SELECT TO rakub_app, rakub_report
  USING (true);
CREATE POLICY welfare_schemes_insert ON hr.welfare_schemes FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('welfare_fund', 'edit')));
CREATE POLICY welfare_schemes_update ON hr.welfare_schemes FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('welfare_fund', 'edit')))
  WITH CHECK ((SELECT hr.has_permission('welfare_fund', 'edit')));

-- Welfare applications: welfare_fund view and the employee visible, or the user's own.
-- Insert: the employee themself, or create and the employee visible. Update: the
-- employee themself, or edit or approve and the employee visible (the trigger decides
-- which step each may take).
CREATE POLICY welfare_applications_select ON hr.welfare_applications FOR SELECT TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('welfare_fund', 'view')) AND hr.can_see_employee(employee_id))
         OR employee_id = (SELECT hr.current_employee_id()));
CREATE POLICY welfare_applications_insert ON hr.welfare_applications FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (employee_id = (SELECT hr.current_employee_id())
              OR ((SELECT hr.has_permission('welfare_fund', 'create')) AND hr.can_see_employee(employee_id)));
CREATE POLICY welfare_applications_update ON hr.welfare_applications FOR UPDATE TO rakub_app, rakub_report
  USING (employee_id = (SELECT hr.current_employee_id())
         OR (((SELECT hr.has_permission('welfare_fund', 'edit')) OR (SELECT hr.has_permission('welfare_fund', 'approve')))
             AND hr.can_see_employee(employee_id)))
  WITH CHECK (employee_id = (SELECT hr.current_employee_id())
              OR (((SELECT hr.has_permission('welfare_fund', 'edit')) OR (SELECT hr.has_permission('welfare_fund', 'approve')))
                  AND hr.can_see_employee(employee_id)));

-- Monthly payments: read when the application is visible. Created only by
-- hr.generate_welfare_monthly (no insert policy); update with welfare_fund edit and the
-- application visible.
CREATE POLICY welfare_monthly_payments_select ON hr.welfare_monthly_payments FOR SELECT TO rakub_app, rakub_report
  USING (EXISTS (SELECT 1 FROM hr.welfare_applications a WHERE a.id = application_id));
CREATE POLICY welfare_monthly_payments_update ON hr.welfare_monthly_payments FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('welfare_fund', 'edit'))
         AND EXISTS (SELECT 1 FROM hr.welfare_applications a WHERE a.id = application_id))
  WITH CHECK ((SELECT hr.has_permission('welfare_fund', 'edit'))
              AND EXISTS (SELECT 1 FROM hr.welfare_applications a WHERE a.id = application_id));

-- Fund ledger: welfare_fund view and all-offices scope. Insert: approve and all-offices
-- scope (the trigger allows only opening and adjustment). No update policy.
CREATE POLICY welfare_fund_ledger_select ON hr.welfare_fund_ledger FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('welfare_fund', 'view')) AND (SELECT hr.has_all_offices()));
CREATE POLICY welfare_fund_ledger_insert ON hr.welfare_fund_ledger FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('welfare_fund', 'approve')) AND (SELECT hr.has_all_offices()));

-- =====================================================================================
-- Grants
-- =====================================================================================

-- Default privileges gave rakub_app INSERT and UPDATE on the views too; they are read-only.
REVOKE INSERT, UPDATE ON hr.v_leave_encashment_register, hr.v_prl_sanction_register, hr.v_gratuity_register,
                         hr.v_pension_register, hr.v_gratuity_provision, hr.v_welfare_register FROM rakub_app;
GRANT SELECT ON hr.v_leave_encashment_register, hr.v_prl_sanction_register, hr.v_gratuity_register,
                hr.v_pension_register, hr.v_gratuity_provision, hr.v_welfare_register TO rakub_app, rakub_report;

-- The fund ledger is append-only. Without an UPDATE policy an UPDATE by rakub_app would
-- silently match no rows (RLS), so the privilege is revoked: any UPDATE fails with
-- permission denied. trg_20_welfare_fund_ledger also rejects UPDATE by anyone else.
REVOKE UPDATE ON hr.welfare_fund_ledger FROM rakub_app;

GRANT EXECUTE ON FUNCTION hr.propose_retirement_case(uuid, text, uuid) TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.recalculate_retirement_case(uuid)         TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.generate_welfare_monthly(date)            TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.welfare_fund_balance(date)                TO rakub_app, rakub_report;
-- hr.check_leave_encashment keeps its owner; trigger functions: no grants.

SELECT hr.assert_rls_conventions();

COMMIT;
