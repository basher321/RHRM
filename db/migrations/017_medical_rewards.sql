-- 017_medical_rewards.sql  (spec 16 - Medical claims (M12) and achievements / rewards
-- (M13); numbered 017 because 016 is 016_training)
-- Run as rakub_owner (via db/tools/migrate.ps1).
-- Medical aid and hospitalisation claims: claim types, eligibility rules by pay grade,
-- claims with one calculation function, check / approve / pay with three different
-- users, and claim documents. Special achievements and rewards, shown in the service
-- book once issued. Register and summary views.
-- Claim types, provisional rules and the claim number sequence: db/seed/016_medical.sql.
--
-- Actors are recognised by identity:
--   own    - the employee linked to the current user (hr.current_employee_id());
--   system - current_user = rakub_owner, i.e. inside the SECURITY DEFINER functions of
--            this migration (and seed scripts); business rules still apply to it, but
--            permission and different-user checks do not.
-- Who may take each claim step (the spec fixes check, approve and withdraw; the rest is
-- chosen here):
--   submit          - own claim, or create on medical_claims with the employee visible;
--   check           - edit, not the submitter;
--   reject          - while submitted: edit, not the submitter; while checked: approve,
--                     neither the submitter nor the checker;
--   approve         - approve, neither the submitter nor the checker;
--   pay             - approve;
--   withdraw        - the employee's own user or the submitter, while submitted.
-- Achievements: create to add, create or edit to change a draft, approve (not the
-- creator) to issue, edit or the creator to cancel a draft.
--
-- Replaces hr.v_service_book and hr.service_book (013): every row and column unchanged,
-- plus one 'achievement' row per issued achievement.
--
-- Access checks inside SECURITY DEFINER functions cannot use hr.can_see_employee (it
-- follows RLS, and the owner sees every row); they use hr.can_see_office on the
-- employee's current (or appointed) office, as the step 13 proposal functions do.
--
-- Money is whole poisha and rates are basis points; every calculation is integer only.
-- Amount texts use the same 'Tk 1,234.50' format as the step 13 service book rows.
--
-- RLS recursion: policies call hr.has_permission (SECURITY DEFINER) and
-- hr.can_see_employee / hr.current_employee_id (read employees, app_users). The claim
-- document policies read hr.medical_claims, whose policies never read documents.

BEGIN;

-- =====================================================================================
-- A. Claim types (master)
-- =====================================================================================

CREATE TABLE hr.medical_claim_types (
  id              uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  claim_type_code TEXT        NOT NULL UNIQUE,
  name_en         TEXT        NOT NULL,
  name_bn         TEXT        NULL,
  description     TEXT        NULL,
  needs_hospital  BOOLEAN     NOT NULL DEFAULT false,
  is_provisional  BOOLEAN     NOT NULL DEFAULT true,
  is_active       BOOLEAN     NOT NULL DEFAULT true,
  sort_order      SMALLINT    NOT NULL DEFAULT 100,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now()
);
SELECT hr.attach_standard_triggers('hr.medical_claim_types');

-- =====================================================================================
-- B. Eligibility rules
-- =====================================================================================

CREATE TABLE hr.medical_eligibility_rules (
  id                   uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  claim_type_id        uuid        NOT NULL REFERENCES hr.medical_claim_types (id) ON DELETE RESTRICT,
  grade_from           SMALLINT    NOT NULL,
  grade_to             SMALLINT    NOT NULL,
  covers               TEXT        NOT NULL CHECK (covers IN ('self', 'family', 'both')),
  reimburse_bps        INTEGER     NOT NULL CHECK (reimburse_bps BETWEEN 1 AND 10000),
  max_per_claim_poisha BIGINT      NULL CHECK (max_per_claim_poisha > 0),
  max_per_year_poisha  BIGINT      NULL CHECK (max_per_year_poisha > 0),
  max_claims_per_year  SMALLINT    NULL CHECK (max_claims_per_year > 0),
  min_service_months   SMALLINT    NOT NULL DEFAULT 0 CHECK (min_service_months >= 0),
  effective_from       DATE        NOT NULL,
  effective_to         DATE        NULL,
  remarks              TEXT        NULL,
  created_at           timestamptz NOT NULL DEFAULT now(),
  updated_at           timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT medical_eligibility_rules_grades_ck
    CHECK (1 <= grade_from AND grade_from <= grade_to AND grade_to <= 20),
  CONSTRAINT medical_eligibility_rules_dates_ck
    CHECK (effective_to IS NULL OR effective_to > effective_from),
  -- For one claim type, grade ranges and date ranges never both overlap. Its gist index
  -- also serves the claim_type_id foreign key.
  CONSTRAINT medical_eligibility_rules_no_overlap EXCLUDE USING gist
    (claim_type_id WITH =,
     int4range(grade_from, grade_to, '[]') WITH &&,
     daterange(effective_from, effective_to, '[)') WITH &&)
);
SELECT hr.attach_standard_triggers('hr.medical_eligibility_rules');

-- The rule for the employee's grade (from the issued pay fixation valid on p_date) that
-- is valid on p_date; NULL when there is none. No access check: called only by the
-- SECURITY DEFINER functions below, which check the caller first. No grant.
CREATE FUNCTION hr.medical_rule_core(p_employee_id uuid, p_claim_type_id uuid, p_date date)
RETURNS hr.medical_eligibility_rules
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  SELECT r.*
    FROM hr.pay_fixations f
    JOIN hr.pay_grades g ON g.id = f.pay_grade_id
    JOIN hr.medical_eligibility_rules r
      ON r.claim_type_id = p_claim_type_id
     AND g.grade_no BETWEEN r.grade_from AND r.grade_to
     AND r.effective_from <= p_date
     AND (r.effective_to IS NULL OR p_date < r.effective_to)
   WHERE f.employee_id = p_employee_id
     AND f.status = 'issued'
     AND f.effective_from <= p_date
     AND (f.effective_to IS NULL OR p_date < f.effective_to)
   LIMIT 1
$$;

-- Public form: the caller must be the employee, or have medical_claims view (or edit /
-- approve) with the employee's office in scope.
CREATE FUNCTION hr.medical_rule_for(p_employee_id uuid, p_claim_type_id uuid, p_date date)
RETURNS hr.medical_eligibility_rules
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_office uuid;
  v_rule   hr.medical_eligibility_rules;
BEGIN
  SELECT coalesce(e.current_office_id, e.appointed_office_id) INTO v_office
    FROM hr.employees e WHERE e.id = p_employee_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Employee % does not exist', p_employee_id
      USING ERRCODE = 'no_data_found';
  END IF;
  IF p_employee_id IS DISTINCT FROM hr.current_employee_id()
     AND NOT ((hr.has_permission('medical_claims', 'view') OR hr.has_permission('medical_claims', 'edit')
               OR hr.has_permission('medical_claims', 'approve'))
              AND hr.can_see_office(v_office)) THEN
    RAISE EXCEPTION 'Reading a medical rule needs medical_claims view and the employee''s office in your scope'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  v_rule := hr.medical_rule_core(p_employee_id, p_claim_type_id, p_date);
  IF v_rule.id IS NULL THEN
    RETURN NULL;
  END IF;
  RETURN v_rule;
END
$$;

-- =====================================================================================
-- C. Claims
-- =====================================================================================

CREATE TABLE hr.medical_claims (
  id                    uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  claim_no              TEXT        NOT NULL UNIQUE,
  employee_id           uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  claim_type_id         uuid        NOT NULL REFERENCES hr.medical_claim_types (id) ON DELETE RESTRICT,
  patient_kind          TEXT        NOT NULL
                          CHECK (patient_kind IN ('self', 'spouse', 'child', 'parent', 'other')),
  patient_name          TEXT        NOT NULL,
  treatment_from        DATE        NOT NULL,
  treatment_to          DATE        NOT NULL,
  hospital_name         TEXT        NULL,
  diagnosis_text        TEXT        NULL,
  fiscal_year           SMALLINT    NOT NULL,
  claimed_amount_poisha BIGINT      NOT NULL CHECK (claimed_amount_poisha > 0),
  eligible_amount_poisha BIGINT     NULL CHECK (eligible_amount_poisha >= 0),
  calc_note             TEXT        NULL,
  passed_amount_poisha  BIGINT      NULL CHECK (passed_amount_poisha >= 0),
  deduction_reason      TEXT        NULL,
  status                TEXT        NOT NULL DEFAULT 'submitted'
                          CHECK (status IN ('submitted', 'checked', 'approved', 'rejected', 'paid', 'withdrawn')),
  submitted_by          uuid        NOT NULL DEFAULT hr.current_user_id()
                          REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  checked_by            uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  checked_at            timestamptz NULL,
  approved_by           uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  approved_at           timestamptz NULL,
  reject_reason         TEXT        NULL,
  paid_on               DATE        NULL,
  paid_via              TEXT        NULL CHECK (paid_via IN ('payroll', 'bank', 'cash')),
  payment_ref           TEXT        NULL,
  currency_code         CHAR(3)     NOT NULL DEFAULT 'BDT',
  created_at            timestamptz NOT NULL DEFAULT now(),
  updated_at            timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT medical_claims_treatment_dates_ck CHECK (treatment_to >= treatment_from),
  CONSTRAINT medical_claims_treatment_not_future_ck CHECK (treatment_from <= current_date),
  CONSTRAINT medical_claims_rejected_reason_ck
    CHECK (status <> 'rejected' OR nullif(btrim(reject_reason), '') IS NOT NULL),
  CONSTRAINT medical_claims_paid_details_ck
    CHECK (status <> 'paid' OR (paid_on IS NOT NULL AND paid_via IS NOT NULL)),
  CONSTRAINT medical_claims_passed_not_above_eligible_ck
    CHECK (passed_amount_poisha IS NULL OR eligible_amount_poisha IS NULL
           OR passed_amount_poisha <= eligible_amount_poisha),
  CONSTRAINT medical_claims_deduction_reason_ck
    CHECK (passed_amount_poisha IS NULL OR eligible_amount_poisha IS NULL
           OR passed_amount_poisha >= eligible_amount_poisha
           OR nullif(btrim(deduction_reason), '') IS NOT NULL)
);
-- Also serves the employee_id foreign key; used by the yearly totals.
CREATE INDEX medical_claims_employee_type_fy_idx ON hr.medical_claims (employee_id, claim_type_id, fiscal_year);
CREATE INDEX medical_claims_claim_type_id_idx    ON hr.medical_claims (claim_type_id);
CREATE INDEX medical_claims_submitted_by_idx     ON hr.medical_claims (submitted_by);
CREATE INDEX medical_claims_checked_by_idx       ON hr.medical_claims (checked_by);
CREATE INDEX medical_claims_approved_by_idx      ON hr.medical_claims (approved_by);
CREATE INDEX medical_claims_status_idx           ON hr.medical_claims (status);
SELECT hr.attach_standard_triggers('hr.medical_claims');

CREATE TABLE hr.medical_claim_documents (
  id          uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  claim_id    uuid        NOT NULL REFERENCES hr.medical_claims (id) ON DELETE RESTRICT,
  document_id uuid        NOT NULL REFERENCES hr.documents (id) ON DELETE RESTRICT,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now(),
  -- Also serves the claim_id foreign key.
  CONSTRAINT medical_claim_documents_claim_document_uq UNIQUE (claim_id, document_id)
);
CREATE INDEX medical_claim_documents_document_id_idx ON hr.medical_claim_documents (document_id);
SELECT hr.attach_standard_triggers('hr.medical_claim_documents');

-- Eligible amount of one claim, from the rule valid for the employee's grade on
-- treatment_from. The one place the amount is computed (spec 16 functional rule 1).
-- Errors (23514) when: no rule; service since joining_date shorter than the rule needs;
-- the patient is not covered; the yearly claim count is already reached.
-- eligible = claimed x reimburse_bps / 10000 (rounded down), then the per-claim cap,
-- then the yearly cap minus approved + paid amounts of the same employee and type in the
-- fiscal year (never below 0). calc_note lists each step and each cap applied.
-- Takes a transaction lock on (employee, type, fiscal year), so two calculations at the
-- same time cannot both use the same remaining yearly amount.
-- The caller must be the claim's employee or the submitter, or have medical_claims
-- view / edit / approve with the employee's office in scope. EXECUTE to rakub_app
-- (the claim trigger calls it).
CREATE FUNCTION hr.medical_claim_eligibility(p_claim_id uuid,
                                             OUT eligible_poisha bigint, OUT calc_note text)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_c         hr.medical_claims%ROWTYPE;
  v_office    uuid;
  v_joined    date;
  v_rule      hr.medical_eligibility_rules;
  v_months    integer;
  v_count     integer;
  v_used      bigint;
  v_left      bigint;
  v_amt       bigint;
  v_notes     text[] := '{}';
BEGIN
  SELECT * INTO v_c FROM hr.medical_claims WHERE id = p_claim_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Medical claim % does not exist', p_claim_id
      USING ERRCODE = 'no_data_found';
  END IF;
  SELECT coalesce(e.current_office_id, e.appointed_office_id), e.joining_date INTO v_office, v_joined
    FROM hr.employees e WHERE e.id = v_c.employee_id;

  -- No app user (a seed script run by the owner): no caller to check.
  IF hr.current_user_id() IS NOT NULL THEN
    IF v_c.employee_id IS DISTINCT FROM hr.current_employee_id()
       AND v_c.submitted_by IS DISTINCT FROM hr.current_user_id()
       AND NOT ((hr.has_permission('medical_claims', 'view') OR hr.has_permission('medical_claims', 'edit')
                 OR hr.has_permission('medical_claims', 'approve'))
                AND hr.can_see_office(v_office)) THEN
      RAISE EXCEPTION 'Calculating medical claim % needs medical_claims view and the employee''s office in your scope', v_c.claim_no
        USING ERRCODE = 'insufficient_privilege';
    END IF;
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(
    'medical:' || v_c.employee_id || ':' || v_c.claim_type_id || ':' || v_c.fiscal_year, 0));

  v_rule := hr.medical_rule_core(v_c.employee_id, v_c.claim_type_id, v_c.treatment_from);
  IF v_rule.id IS NULL THEN
    RAISE EXCEPTION 'Medical claim %: no eligibility rule for this claim type and the employee''s grade on %',
      v_c.claim_no, v_c.treatment_from
      USING ERRCODE = 'check_violation';
  END IF;

  v_months := (extract(year FROM age(v_c.treatment_from, v_joined)) * 12
               + extract(month FROM age(v_c.treatment_from, v_joined)))::integer;
  IF v_months < v_rule.min_service_months THEN
    RAISE EXCEPTION 'Medical claim %: % months of service on %, the rule needs at least %',
      v_c.claim_no, v_months, v_c.treatment_from, v_rule.min_service_months
      USING ERRCODE = 'check_violation';
  END IF;

  IF v_c.patient_kind = 'self' AND v_rule.covers = 'family' THEN
    RAISE EXCEPTION 'Medical claim %: the rule covers family members only, not the employee', v_c.claim_no
      USING ERRCODE = 'check_violation';
  ELSIF v_c.patient_kind <> 'self' AND v_rule.covers = 'self' THEN
    RAISE EXCEPTION 'Medical claim %: the rule covers the employee only, not a % patient', v_c.claim_no, v_c.patient_kind
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT count(*)::integer, coalesce(sum(coalesce(x.passed_amount_poisha, x.eligible_amount_poisha)), 0)
    INTO v_count, v_used
    FROM hr.medical_claims x
   WHERE x.employee_id = v_c.employee_id
     AND x.claim_type_id = v_c.claim_type_id
     AND x.fiscal_year = v_c.fiscal_year
     AND x.status IN ('approved', 'paid')
     AND x.id <> v_c.id;

  IF v_rule.max_claims_per_year IS NOT NULL AND v_count >= v_rule.max_claims_per_year THEN
    RAISE EXCEPTION 'Medical claim %: % approved or paid claims of this type in fiscal year % already reach the limit of %',
      v_c.claim_no, v_count, v_c.fiscal_year, v_rule.max_claims_per_year
      USING ERRCODE = 'check_violation';
  END IF;

  v_amt := v_c.claimed_amount_poisha * v_rule.reimburse_bps / 10000;
  v_notes := v_notes || format('claimed %s x %s bps = %s', v_c.claimed_amount_poisha, v_rule.reimburse_bps, v_amt);

  IF v_rule.max_per_claim_poisha IS NOT NULL AND v_amt > v_rule.max_per_claim_poisha THEN
    v_amt := v_rule.max_per_claim_poisha;
    v_notes := v_notes || format('per-claim cap %s applied', v_rule.max_per_claim_poisha);
  END IF;

  IF v_rule.max_per_year_poisha IS NOT NULL THEN
    v_left := greatest(v_rule.max_per_year_poisha - v_used, 0);
    IF v_amt > v_left THEN
      v_amt := v_left;
      v_notes := v_notes || format('yearly cap %s applied (%s already approved or paid in fiscal year %s, %s left)',
                                   v_rule.max_per_year_poisha, v_used, v_c.fiscal_year, v_left);
    END IF;
  END IF;

  eligible_poisha := v_amt;
  calc_note := array_to_string(v_notes, '; ') || format('; eligible %s poisha', v_amt);
END
$$;

-- Writes eligible_amount_poisha and calc_note of a submitted claim (a preview before
-- checking; checking recalculates) and returns the amount. Same access as above.
CREATE FUNCTION hr.calculate_medical_claim(p_claim_id uuid) RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_status text;
  v_amt    bigint;
  v_note   text;
BEGIN
  SELECT status INTO v_status FROM hr.medical_claims WHERE id = p_claim_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Medical claim % does not exist', p_claim_id
      USING ERRCODE = 'no_data_found';
  END IF;
  IF v_status <> 'submitted' THEN
    RAISE EXCEPTION 'Medical claim % is %; only a submitted claim can be calculated', p_claim_id, v_status
      USING ERRCODE = 'check_violation';
  END IF;
  SELECT m.eligible_poisha, m.calc_note INTO v_amt, v_note FROM hr.medical_claim_eligibility(p_claim_id) m;
  UPDATE hr.medical_claims
     SET eligible_amount_poisha = v_amt, calc_note = v_note
   WHERE id = p_claim_id;
  RETURN v_amt;
END
$$;

-- Insert: submitted, no workflow data, submitted_by = current user; own claim, or create
-- on medical_claims (the policy also needs the employee visible). claim_no from the
-- sequence when empty; fiscal_year from treatment_from; a type that needs a hospital
-- needs hospital_name.
-- Update: see the header for who may take each step. Claim details never change; each
-- step may change only its own columns. rejected, paid and withdrawn never change.
CREATE FUNCTION hr.check_medical_claim() RETURNS trigger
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

  -- Update ------------------------------------------------------------------------------
  IF OLD.status IN ('rejected', 'paid', 'withdrawn') THEN
    RAISE EXCEPTION 'Medical claim % is %; it can no longer change', OLD.claim_no, OLD.status
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.status = OLD.status THEN
    -- Only the calculation function (system) may refresh the preview of a submitted claim.
    v_allowed := CASE WHEN v_system AND OLD.status = 'submitted'
                      THEN ARRAY['eligible_amount_poisha', 'calc_note'] ELSE ARRAY[]::text[] END;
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

CREATE TRIGGER trg_20_medical_claim BEFORE INSERT OR UPDATE ON hr.medical_claims
  FOR EACH ROW EXECUTE FUNCTION hr.check_medical_claim();

-- A claim document must be a document of the claim's employee; documents are added
-- only while the claim is submitted or checked; the link never changes.
CREATE FUNCTION hr.check_medical_claim_document() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_claim_emp uuid;
  v_status    text;
  v_doc_emp   uuid;
BEGIN
  IF TG_OP = 'UPDATE' THEN
    IF NEW.claim_id IS DISTINCT FROM OLD.claim_id OR NEW.document_id IS DISTINCT FROM OLD.document_id THEN
      RAISE EXCEPTION 'A medical claim document link cannot change'
        USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
  END IF;
  SELECT c.employee_id, c.status INTO v_claim_emp, v_status FROM hr.medical_claims c WHERE c.id = NEW.claim_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Medical claim % does not exist or is not visible', NEW.claim_id
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF v_status NOT IN ('submitted', 'checked') THEN
    RAISE EXCEPTION 'Documents can be added only to a submitted or checked medical claim (this one is %)', v_status
      USING ERRCODE = 'check_violation';
  END IF;
  SELECT d.employee_id INTO v_doc_emp FROM hr.documents d WHERE d.id = NEW.document_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Document % does not exist or is not visible', NEW.document_id
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF v_doc_emp IS DISTINCT FROM v_claim_emp THEN
    RAISE EXCEPTION 'A medical claim document must belong to the claim''s employee'
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_medical_claim_document BEFORE INSERT OR UPDATE ON hr.medical_claim_documents
  FOR EACH ROW EXECUTE FUNCTION hr.check_medical_claim_document();

-- =====================================================================================
-- D. Achievements and rewards
-- =====================================================================================

CREATE TABLE hr.achievements (
  id                   uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id          uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  achievement_kind     TEXT        NOT NULL CHECK (achievement_kind IN ('special_achievement', 'reward')),
  subject              TEXT        NOT NULL,
  details              TEXT        NULL,
  achievement_date     DATE        NOT NULL,
  office_id            uuid        NOT NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  reward_amount_poisha BIGINT      NULL CHECK (reward_amount_poisha > 0),
  order_no             TEXT        NULL,
  order_date           DATE        NULL,
  document_id          uuid        NULL REFERENCES hr.documents (id) ON DELETE RESTRICT,
  status               TEXT        NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'issued', 'cancelled')),
  created_by           uuid        NOT NULL DEFAULT hr.current_user_id()
                         REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  issued_by            uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  issued_at            timestamptz NULL,
  currency_code        CHAR(3)     NOT NULL DEFAULT 'BDT',
  created_at           timestamptz NOT NULL DEFAULT now(),
  updated_at           timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT achievements_reward_amount_ck
    CHECK (reward_amount_poisha IS NULL OR achievement_kind = 'reward')
);
CREATE INDEX achievements_employee_id_idx ON hr.achievements (employee_id, achievement_date);
CREATE INDEX achievements_office_id_idx   ON hr.achievements (office_id);
CREATE INDEX achievements_document_id_idx ON hr.achievements (document_id);
CREATE INDEX achievements_created_by_idx  ON hr.achievements (created_by);
CREATE INDEX achievements_issued_by_idx   ON hr.achievements (issued_by);
SELECT hr.attach_standard_triggers('hr.achievements');

-- Insert: draft, created_by = current user, create on rewards. office_id = the
-- employee's posting office on achievement_date (set on insert and when the employee or
-- date changes). Transitions: draft -> issued (approve on rewards, not the creator),
-- draft -> cancelled (edit on rewards, or the creator). issued and cancelled never
-- change. A draft is changed with create or edit on rewards.
CREATE FUNCTION hr.check_achievement() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system boolean := current_user = 'rakub_owner';
  v_me     uuid    := hr.current_user_id();
  v_office uuid;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'draft' OR NEW.issued_by IS NOT NULL OR NEW.issued_at IS NOT NULL THEN
      RAISE EXCEPTION 'A new achievement must start as draft without issue data'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system THEN
      IF NEW.created_by IS DISTINCT FROM v_me THEN
        RAISE EXCEPTION 'created_by must be the current user'
          USING ERRCODE = 'check_violation';
      END IF;
      IF NOT hr.has_permission('rewards', 'create') THEN
        RAISE EXCEPTION 'Recording an achievement needs create on rewards'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
    END IF;
  ELSE
    IF OLD.status IN ('issued', 'cancelled') THEN
      RAISE EXCEPTION 'Achievement % is %; it can no longer change', OLD.id, OLD.status
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.created_by IS DISTINCT FROM OLD.created_by THEN
      RAISE EXCEPTION 'created_by of an achievement cannot change'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT (NEW.status = 'issued')
       AND (NEW.issued_by IS DISTINCT FROM OLD.issued_by OR NEW.issued_at IS DISTINCT FROM OLD.issued_at) THEN
      RAISE EXCEPTION 'issued_by and issued_at are set only by issuing'
        USING ERRCODE = 'check_violation';
    END IF;

    IF NEW.status = 'issued' THEN
      IF NOT v_system THEN
        IF NOT hr.has_permission('rewards', 'approve') THEN
          RAISE EXCEPTION 'Issuing an achievement needs approve on rewards'
            USING ERRCODE = 'insufficient_privilege';
        END IF;
        IF v_me IS NOT DISTINCT FROM OLD.created_by THEN
          RAISE EXCEPTION 'The maker cannot issue their own achievement (%)', OLD.id
            USING ERRCODE = 'check_violation';
        END IF;
      END IF;
      NEW.issued_by := v_me;
      NEW.issued_at := now();
    ELSIF NEW.status = 'cancelled' THEN
      IF NOT v_system AND NOT hr.has_permission('rewards', 'edit') AND v_me IS DISTINCT FROM OLD.created_by THEN
        RAISE EXCEPTION 'Cancelling an achievement needs edit on rewards, or being its creator'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
    ELSIF NOT v_system AND NOT (hr.has_permission('rewards', 'create') OR hr.has_permission('rewards', 'edit')) THEN
      RAISE EXCEPTION 'Changing an achievement needs create or edit on rewards'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
  END IF;

  IF TG_OP = 'INSERT' OR NEW.employee_id IS DISTINCT FROM OLD.employee_id
     OR NEW.achievement_date IS DISTINCT FROM OLD.achievement_date THEN
    SELECT p.office_id INTO v_office
      FROM hr.employee_postings p
     WHERE p.employee_id = NEW.employee_id
       AND p.effective_from <= NEW.achievement_date
       AND (p.effective_to IS NULL OR NEW.achievement_date < p.effective_to)
     ORDER BY p.effective_from DESC
     LIMIT 1;
    IF v_office IS NULL THEN
      RAISE EXCEPTION 'The employee has no posting on % (achievement office cannot be set)', NEW.achievement_date
        USING ERRCODE = 'check_violation';
    END IF;
    NEW.office_id := v_office;
  ELSIF NEW.office_id IS DISTINCT FROM OLD.office_id THEN
    RAISE EXCEPTION 'office_id of an achievement is set from the posting and cannot be changed directly'
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_achievement BEFORE INSERT OR UPDATE ON hr.achievements
  FOR EACH ROW EXECUTE FUNCTION hr.check_achievement();

-- Service book: as in 013, plus 'achievement' rows for issued achievements.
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
    UNION ALL
    -- Achievements and rewards (issued)
    SELECT a.employee_id, a.achievement_date, 'achievement',
           'Reward: ' || a.subject
           || CASE WHEN a.reward_amount_poisha IS NULL THEN ''
                   ELSE ', Tk ' || to_char(a.reward_amount_poisha / 100, 'FM999,999,999,999,990')
                        || CASE WHEN a.reward_amount_poisha % 100 = 0 THEN ''
                                ELSE '.' || lpad((a.reward_amount_poisha % 100)::text, 2, '0') END
              END,
           ao.name_en, NULL, NULL, NULL, a.order_no, a.details, 85
      FROM hr.achievements a
      JOIN hr.offices ao ON ao.id = a.office_id
     WHERE a.status = 'issued'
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

-- Same body as in 013; recreated with the view.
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
-- E. Views (security_invoker: the RLS of the tables decides what each user sees)
-- =====================================================================================

-- One row per claim. office = the employee's posting office on treatment_from.
CREATE VIEW hr.v_medical_claim_register WITH (security_invoker = true) AS
SELECT c.id                       AS claim_id,
       c.claim_no,
       c.employee_id,
       e.employee_no,
       nm.name_en                 AS employee_name_en,
       nm.name_bn                 AS employee_name_bn,
       pst.office_id,
       o.name_en                  AS office_name,
       c.claim_type_id,
       t.claim_type_code,
       t.name_en                  AS claim_type_name_en,
       c.patient_kind,
       c.patient_name,
       c.hospital_name,
       c.treatment_from,
       c.treatment_to,
       c.fiscal_year,
       c.claimed_amount_poisha,
       'Tk ' || to_char(c.claimed_amount_poisha / 100, 'FM999,999,999,999,990')
         || CASE WHEN c.claimed_amount_poisha % 100 = 0 THEN ''
                 ELSE '.' || lpad((c.claimed_amount_poisha % 100)::text, 2, '0') END AS claimed_taka,
       c.eligible_amount_poisha,
       CASE WHEN c.eligible_amount_poisha IS NULL THEN NULL
            ELSE 'Tk ' || to_char(c.eligible_amount_poisha / 100, 'FM999,999,999,999,990')
                 || CASE WHEN c.eligible_amount_poisha % 100 = 0 THEN ''
                         ELSE '.' || lpad((c.eligible_amount_poisha % 100)::text, 2, '0') END
       END                        AS eligible_taka,
       c.passed_amount_poisha,
       CASE WHEN c.passed_amount_poisha IS NULL THEN NULL
            ELSE 'Tk ' || to_char(c.passed_amount_poisha / 100, 'FM999,999,999,999,990')
                 || CASE WHEN c.passed_amount_poisha % 100 = 0 THEN ''
                         ELSE '.' || lpad((c.passed_amount_poisha % 100)::text, 2, '0') END
       END                        AS passed_taka,
       c.status,
       c.paid_on,
       c.paid_via
  FROM hr.medical_claims c
  JOIN hr.employees e           ON e.id = c.employee_id
  JOIN hr.medical_claim_types t ON t.id = c.claim_type_id
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = e.id
        AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to)
  LEFT JOIN LATERAL (
    SELECT p.office_id
      FROM hr.employee_postings p
     WHERE p.employee_id = c.employee_id
       AND p.effective_from <= c.treatment_from
       AND (p.effective_to IS NULL OR c.treatment_from < p.effective_to)
     ORDER BY p.effective_from DESC
     LIMIT 1
  ) pst ON true
  LEFT JOIN hr.offices o ON o.id = pst.office_id;

-- Per employee, claim type and fiscal year: approved and paid claims only.
CREATE VIEW hr.v_medical_claims_by_year WITH (security_invoker = true) AS
SELECT c.employee_id,
       e.employee_no,
       c.claim_type_id,
       t.claim_type_code,
       t.name_en                                        AS claim_type_name_en,
       c.fiscal_year,
       count(*)::integer                                AS claims,
       sum(c.claimed_amount_poisha)::bigint             AS claimed_total_poisha,
       sum(coalesce(c.passed_amount_poisha, 0))::bigint AS passed_total_poisha,
       'Tk ' || to_char(sum(c.claimed_amount_poisha) / 100, 'FM999,999,999,999,990')
         || CASE WHEN sum(c.claimed_amount_poisha) % 100 = 0 THEN ''
                 ELSE '.' || lpad((sum(c.claimed_amount_poisha) % 100)::text, 2, '0') END AS claimed_total_taka,
       'Tk ' || to_char(sum(coalesce(c.passed_amount_poisha, 0)) / 100, 'FM999,999,999,999,990')
         || CASE WHEN sum(coalesce(c.passed_amount_poisha, 0)) % 100 = 0 THEN ''
                 ELSE '.' || lpad((sum(coalesce(c.passed_amount_poisha, 0)) % 100)::text, 2, '0') END AS passed_total_taka
  FROM hr.medical_claims c
  JOIN hr.employees e           ON e.id = c.employee_id
  JOIN hr.medical_claim_types t ON t.id = c.claim_type_id
 WHERE c.status IN ('approved', 'paid')
 GROUP BY c.employee_id, e.employee_no, c.claim_type_id, t.claim_type_code, t.name_en, c.fiscal_year;

-- Issued achievements and rewards.
CREATE VIEW hr.v_achievements WITH (security_invoker = true) AS
SELECT a.id                   AS achievement_id,
       a.employee_id,
       e.employee_no,
       nm.name_en             AS employee_name_en,
       nm.name_bn             AS employee_name_bn,
       a.office_id,
       o.name_en              AS office_name,
       a.achievement_kind,
       a.subject,
       a.details,
       a.achievement_date,
       a.reward_amount_poisha,
       CASE WHEN a.reward_amount_poisha IS NULL THEN NULL
            ELSE 'Tk ' || to_char(a.reward_amount_poisha / 100, 'FM999,999,999,999,990')
                 || CASE WHEN a.reward_amount_poisha % 100 = 0 THEN ''
                         ELSE '.' || lpad((a.reward_amount_poisha % 100)::text, 2, '0') END
       END                    AS reward_amount_taka,
       a.order_no,
       a.order_date
  FROM hr.achievements a
  JOIN hr.employees e ON e.id = a.employee_id
  JOIN hr.offices   o ON o.id = a.office_id
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = e.id
        AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to)
 WHERE a.status = 'issued';

-- =====================================================================================
-- F. Row-level security
-- =====================================================================================

ALTER TABLE hr.medical_claim_types       ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.medical_claim_types       FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.medical_eligibility_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.medical_eligibility_rules FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.medical_claims            ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.medical_claims            FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.medical_claim_documents   ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.medical_claim_documents   FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.achievements              ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.achievements              FORCE ROW LEVEL SECURITY;

CREATE POLICY owner_all ON hr.medical_claim_types       FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.medical_eligibility_rules FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.medical_claims            FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.medical_claim_documents   FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.achievements              FOR ALL TO rakub_owner USING (true) WITH CHECK (true);

-- Claim types: readable by everyone signed in; writes need edit on medical_claims.
CREATE POLICY medical_claim_types_select ON hr.medical_claim_types FOR SELECT TO rakub_app, rakub_report
  USING (true);
CREATE POLICY medical_claim_types_insert ON hr.medical_claim_types FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('medical_claims', 'edit')));
CREATE POLICY medical_claim_types_update ON hr.medical_claim_types FOR UPDATE TO rakub_app, rakub_report
  USING      ((SELECT hr.has_permission('medical_claims', 'edit')))
  WITH CHECK ((SELECT hr.has_permission('medical_claims', 'edit')));

-- Rules: view to read; edit to write.
CREATE POLICY medical_eligibility_rules_select ON hr.medical_eligibility_rules FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('medical_claims', 'view')));
CREATE POLICY medical_eligibility_rules_insert ON hr.medical_eligibility_rules FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('medical_claims', 'edit')));
CREATE POLICY medical_eligibility_rules_update ON hr.medical_eligibility_rules FOR UPDATE TO rakub_app, rakub_report
  USING      ((SELECT hr.has_permission('medical_claims', 'edit')))
  WITH CHECK ((SELECT hr.has_permission('medical_claims', 'edit')));

-- Claims: view with the employee visible, or own claims. Without view a user sees no
-- claims, even of employees they can see. Insert: own, or create with the employee
-- visible. Update: edit or approve with the employee visible, own claims, or claims the
-- user submitted (the trigger decides which step each may take).
CREATE POLICY medical_claims_select ON hr.medical_claims FOR SELECT TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('medical_claims', 'view')) AND hr.can_see_employee(employee_id))
         OR employee_id = (SELECT hr.current_employee_id()));
CREATE POLICY medical_claims_insert ON hr.medical_claims FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (employee_id = (SELECT hr.current_employee_id())
              OR ((SELECT hr.has_permission('medical_claims', 'create')) AND hr.can_see_employee(employee_id)));
CREATE POLICY medical_claims_update ON hr.medical_claims FOR UPDATE TO rakub_app, rakub_report
  USING (employee_id = (SELECT hr.current_employee_id())
         OR submitted_by = (SELECT hr.current_user_id())
         OR (((SELECT hr.has_permission('medical_claims', 'edit'))
              OR (SELECT hr.has_permission('medical_claims', 'approve')))
             AND hr.can_see_employee(employee_id)))
  WITH CHECK (employee_id = (SELECT hr.current_employee_id())
              OR submitted_by = (SELECT hr.current_user_id())
              OR (((SELECT hr.has_permission('medical_claims', 'edit'))
                   OR (SELECT hr.has_permission('medical_claims', 'approve')))
                  AND hr.can_see_employee(employee_id)));

-- Claim documents: follow the claim. Added by the claim's employee, its submitter, or
-- with create or edit on medical_claims. No update policy (links never change).
CREATE POLICY medical_claim_documents_select ON hr.medical_claim_documents FOR SELECT TO rakub_app, rakub_report
  USING (EXISTS (SELECT 1 FROM hr.medical_claims c WHERE c.id = medical_claim_documents.claim_id));
CREATE POLICY medical_claim_documents_insert ON hr.medical_claim_documents FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (EXISTS (SELECT 1 FROM hr.medical_claims c
                       WHERE c.id = medical_claim_documents.claim_id
                         AND (c.employee_id = (SELECT hr.current_employee_id())
                              OR c.submitted_by = (SELECT hr.current_user_id())
                              OR (SELECT hr.has_permission('medical_claims', 'create'))
                              OR (SELECT hr.has_permission('medical_claims', 'edit')))));

-- Achievements: view with the employee visible, or own issued rows. Writes need rewards
-- permissions with the employee visible (the trigger decides which step each may take).
CREATE POLICY achievements_select ON hr.achievements FOR SELECT TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('rewards', 'view')) AND hr.can_see_employee(employee_id))
         OR (employee_id = (SELECT hr.current_employee_id()) AND status = 'issued'));
CREATE POLICY achievements_insert ON hr.achievements FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('rewards', 'create')) AND hr.can_see_employee(employee_id));
CREATE POLICY achievements_update ON hr.achievements FOR UPDATE TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('rewards', 'create')) OR (SELECT hr.has_permission('rewards', 'edit'))
          OR (SELECT hr.has_permission('rewards', 'approve')))
         AND hr.can_see_employee(employee_id))
  WITH CHECK (((SELECT hr.has_permission('rewards', 'create')) OR (SELECT hr.has_permission('rewards', 'edit'))
               OR (SELECT hr.has_permission('rewards', 'approve')))
              AND hr.can_see_employee(employee_id));

-- =====================================================================================
-- Grants
-- =====================================================================================

-- Default privileges gave rakub_app INSERT and UPDATE on the views too; they are read-only.
REVOKE INSERT, UPDATE ON hr.v_medical_claim_register, hr.v_medical_claims_by_year, hr.v_achievements
  FROM rakub_app;
GRANT SELECT ON hr.v_medical_claim_register, hr.v_medical_claims_by_year, hr.v_achievements
  TO rakub_app, rakub_report;

GRANT EXECUTE ON FUNCTION hr.medical_rule_for(uuid, uuid, date)    TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.medical_claim_eligibility(uuid)       TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.calculate_medical_claim(uuid)         TO rakub_app;
-- hr.medical_rule_core: no grant (called only by the SECURITY DEFINER functions above).
-- Trigger functions: no grants.

SELECT hr.assert_rls_conventions();

COMMIT;
