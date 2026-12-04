-- 034_salary_bonus_tax_fixes.sql
-- Fixes to step 22 (027_salary_bonus_tax.sql), found by tests t193-t200:
--   1. hr.check_ta_bill: the approval effects (run as the system after a bill is
--      approved) set payable_id and advance_recovered_poisha on the approved bill; the
--      "approved bills never change" rule blocked that. The system may now set exactly
--      those two columns once, on a just-approved bill; everything else stays frozen.
--   2. hr.check_tax_year_detail: read NEW.employee_id only for employee_tax_profiles
--      (tax_slabs and tax_rules have no such column, so every insert failed).

BEGIN;

CREATE OR REPLACE FUNCTION hr.check_ta_bill() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system boolean := current_user = 'rakub_owner';
  v_me     uuid    := hr.current_user_id();
  v_own    boolean;
  v_move   text;
  v_chk    hr.ta_bills%ROWTYPE;
BEGIN
  v_own := NEW.employee_id IS NOT DISTINCT FROM hr.current_employee_id();
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'draft' OR NEW.amount_claimed_poisha <> 0 OR NEW.amount_approved_poisha IS NOT NULL
       OR NEW.submitted_by IS NOT NULL OR NEW.checked_by IS NOT NULL OR NEW.approved_by IS NOT NULL
       OR NEW.payable_id IS NOT NULL OR NEW.advance_recovered_poisha <> 0 THEN
      RAISE EXCEPTION 'A new T.A. bill starts as an empty draft' USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system THEN
      IF NEW.created_by IS DISTINCT FROM v_me THEN
        RAISE EXCEPTION 'created_by must be the current user' USING ERRCODE = 'check_violation';
      END IF;
      IF NOT (v_own OR hr.has_permission('salary_allowances', 'create')) THEN
        RAISE EXCEPTION 'A T.A. bill for another employee needs create on salary_allowances'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
    END IF;
    IF coalesce(NEW.bill_no, '') = '' THEN
      NEW.bill_no := hr.next_number('ta_bill_no');
    END IF;
    NEW.office_id := coalesce(NEW.office_id, hr.office_on(NEW.employee_id, current_date));
    RETURN NEW;
  END IF;

  IF OLD.status IN ('approved', 'rejected', 'withdrawn') THEN
    -- The approval effects (system) record the payable and recovered advance once.
    IF v_system AND OLD.status = 'approved' AND OLD.payable_id IS NULL AND OLD.advance_recovered_poisha = 0 THEN
      v_chk := NEW;
      v_chk.payable_id := OLD.payable_id;
      v_chk.advance_recovered_poisha := OLD.advance_recovered_poisha;
      v_chk.updated_at := OLD.updated_at;
      IF v_chk IS NOT DISTINCT FROM OLD THEN
        RETURN NEW;
      END IF;
    END IF;
    RAISE EXCEPTION 'T.A. bill % is %; it can no longer change', OLD.bill_no, OLD.status
      USING ERRCODE = 'check_violation';
  END IF;
  IF NEW.bill_no IS DISTINCT FROM OLD.bill_no OR NEW.employee_id IS DISTINCT FROM OLD.employee_id
     OR NEW.created_by IS DISTINCT FROM OLD.created_by OR NEW.office_id IS DISTINCT FROM OLD.office_id THEN
    RAISE EXCEPTION 'The number, employee, office and creator of T.A. bill % cannot change', OLD.bill_no
      USING ERRCODE = 'check_violation';
  END IF;
  IF NEW.amount_claimed_poisha IS DISTINCT FROM OLD.amount_claimed_poisha AND NOT v_system THEN
    RAISE EXCEPTION 'The claimed amount comes from the bill lines' USING ERRCODE = 'check_violation';
  END IF;
  IF (NEW.payable_id IS DISTINCT FROM OLD.payable_id
      OR NEW.advance_recovered_poisha IS DISTINCT FROM OLD.advance_recovered_poisha) AND NOT v_system THEN
    RAISE EXCEPTION 'Recoveries and payables of a T.A. bill are set by its approval'
      USING ERRCODE = 'check_violation';
  END IF;

  v_move := OLD.status || '>' || NEW.status;
  IF NEW.status = OLD.status THEN
    IF v_system THEN
      RETURN NEW;
    END IF;
    IF OLD.status <> 'draft' OR NEW.amount_approved_poisha IS DISTINCT FROM OLD.amount_approved_poisha THEN
      RAISE EXCEPTION 'T.A. bill % changes only by its steps', OLD.bill_no USING ERRCODE = 'check_violation';
    END IF;
    IF NOT (v_own OR v_me IS NOT DISTINCT FROM OLD.created_by OR hr.has_permission('salary_allowances', 'edit')) THEN
      RAISE EXCEPTION 'Changing T.A. bill % needs edit on salary_allowances', OLD.bill_no
        USING ERRCODE = 'insufficient_privilege';
    END IF;
  ELSIF v_move = 'draft>submitted' THEN
    IF NOT (v_own OR hr.has_permission('salary_allowances', 'create') OR hr.has_permission('salary_allowances', 'edit')) THEN
      RAISE EXCEPTION 'Submitting T.A. bill % needs create or edit on salary_allowances', OLD.bill_no
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM hr.ta_bill_lines l WHERE l.bill_id = OLD.id) THEN
      RAISE EXCEPTION 'T.A. bill % has no lines', OLD.bill_no USING ERRCODE = 'check_violation';
    END IF;
    NEW.submitted_by := v_me;
    NEW.submitted_at := now();
  ELSIF v_move = 'submitted>checked' THEN
    IF NOT hr.has_permission('salary_allowances', 'edit') THEN
      RAISE EXCEPTION 'Checking a T.A. bill needs edit on salary_allowances' USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF v_me IS NOT DISTINCT FROM OLD.submitted_by THEN
      RAISE EXCEPTION 'The submitter cannot check their own T.A. bill (%)', OLD.bill_no USING ERRCODE = 'check_violation';
    END IF;
    NEW.checked_by := v_me;
    NEW.checked_at := now();
  ELSIF v_move = 'checked>approved' THEN
    IF NOT hr.has_permission('salary_allowances', 'approve') THEN
      RAISE EXCEPTION 'Approving a T.A. bill needs approve on salary_allowances' USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF v_me IS NOT DISTINCT FROM OLD.submitted_by OR v_me IS NOT DISTINCT FROM OLD.checked_by THEN
      RAISE EXCEPTION 'The submitter or checker cannot approve T.A. bill %', OLD.bill_no USING ERRCODE = 'check_violation';
    END IF;
    NEW.amount_approved_poisha := coalesce(NEW.amount_approved_poisha, OLD.amount_claimed_poisha);
    IF NEW.amount_approved_poisha > OLD.amount_claimed_poisha THEN
      RAISE EXCEPTION 'Approved amount % exceeds amount claimed % (T.A. bill %)',
        NEW.amount_approved_poisha, OLD.amount_claimed_poisha, OLD.bill_no
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.amount_approved_poisha < OLD.amount_claimed_poisha AND coalesce(btrim(NEW.comments), '') = '' THEN
      RAISE EXCEPTION 'Approving less than claimed needs comments (T.A. bill %)', OLD.bill_no
        USING ERRCODE = 'check_violation';
    END IF;
    NEW.approved_by := v_me;
    NEW.approved_at := now();
  ELSIF v_move IN ('submitted>rejected', 'checked>rejected') THEN
    IF NOT (hr.has_permission('salary_allowances', 'edit') OR hr.has_permission('salary_allowances', 'approve')) THEN
      RAISE EXCEPTION 'Rejecting a T.A. bill needs edit or approve on salary_allowances'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF coalesce(btrim(NEW.reject_reason), '') = '' THEN
      RAISE EXCEPTION 'Rejecting T.A. bill % needs a reason', OLD.bill_no USING ERRCODE = 'check_violation';
    END IF;
  ELSIF v_move IN ('draft>withdrawn', 'submitted>withdrawn') THEN
    IF NOT (v_own OR v_me IS NOT DISTINCT FROM OLD.created_by) THEN
      RAISE EXCEPTION 'Only the employee or the creator can withdraw T.A. bill %', OLD.bill_no
        USING ERRCODE = 'insufficient_privilege';
    END IF;
  ELSE
    RAISE EXCEPTION 'A T.A. bill cannot go from % to %', OLD.status, NEW.status USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE OR REPLACE FUNCTION hr.check_tax_year_detail() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_fy smallint;
BEGIN
  FOREACH v_fy IN ARRAY ARRAY[NEW.fiscal_year, CASE WHEN TG_OP = 'UPDATE' THEN OLD.fiscal_year END] LOOP
    CONTINUE WHEN v_fy IS NULL;
    IF EXISTS (SELECT 1 FROM hr.tax_years y WHERE y.fiscal_year = v_fy AND y.status = 'closed') THEN
      RAISE EXCEPTION 'Tax year % is closed; its % cannot change', v_fy, replace(TG_TABLE_NAME, '_', ' ')
        USING ERRCODE = 'check_violation';
    END IF;
  END LOOP;
  IF TG_TABLE_NAME IN ('tax_slabs', 'tax_rules') AND current_user <> 'rakub_owner'
     AND NOT hr.has_permission('income_tax', 'approve') THEN
    RAISE EXCEPTION 'Changing tax % needs approve on income_tax', replace(TG_TABLE_NAME, 'tax_', '')
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  -- Nested: NEW.employee_id exists only on employee_tax_profiles.
  IF TG_TABLE_NAME = 'employee_tax_profiles' AND TG_OP = 'UPDATE' THEN
    IF NEW.employee_id IS DISTINCT FROM OLD.employee_id THEN
      RAISE EXCEPTION 'The employee of a tax profile cannot change' USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  RETURN NEW;
END
$$;

COMMIT;
