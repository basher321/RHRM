-- 027_salary_bonus_tax.sql
-- Step 22: salary statement, lunch subsidy, T.A. bills, bonuses and income tax, on the
-- step 21 payroll engine. There is no spec file for step 22; the contract is the tests
-- t191-t200 (with the object names spec 40 uses) and the report catalogue of step 23.
--
--   A. Engine changes: run employees keep working / attended days; sensitive_reveals
--      may log a whole-run reveal (employee_id NULL).
--   B. Salary statement (hr.v_salary_statement, hr.salary_statement_with_accounts) and
--      lunch subsidy (component LUNCH_SUBSIDY = ATTENDED_DAYS x LUNCH_RATE; the rate is
--      the parameter lunch_subsidy_per_day_poisha; hr.v_lunch_subsidy).
--   C. T.A. bills: DA rates by grade, bills and lines, submit -> check -> approve by three
--      different users; approval recovers open T.A. advances and creates a ta_bill
--      payable for the rest, paid through payroll.
--   D. Bonuses: bonus types (multiple of basic, minimum service, once per fiscal year, or
--      input amounts) and hr.create_bonus_run; bonus lines are system lines of a run whose
--      component_codes name the bonus component.
--   E. Income tax: tax years, slabs, rules, employee profiles, hr.tax_on_income,
--      hr.compute_annual_tax (projected yearly tax and monthly TDS), the INCOME_TAX line
--      of a run with its saved hr.tax_computations, hr.close_tax_year and the reports.
--   F. hr.pay_run_compute is replaced: LUNCH_RATE variable, day counts, INCOME_TAX and
--      bonus lines. Everything else is unchanged from step 21.
-- All amounts and rules are PROVISIONAL until RAKUB confirms them (seed 022).

BEGIN;

-- =====================================================================================
-- A. Engine changes
-- =====================================================================================

ALTER TABLE hr.pay_run_employees
  ADD COLUMN working_days  SMALLINT NOT NULL DEFAULT 0 CHECK (working_days >= 0),
  ADD COLUMN attended_days SMALLINT NOT NULL DEFAULT 0 CHECK (attended_days >= 0);

-- A reveal of a whole run's account numbers is logged once, without an employee.
ALTER TABLE hr.sensitive_reveals ALTER COLUMN employee_id DROP NOT NULL;

-- Half-up rounding of a non-negative ratio to a whole number of poisha.
CREATE FUNCTION hr.half_up_div(p_num numeric, p_den numeric) RETURNS bigint
LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE
SET search_path = hr, pg_temp
AS $$
  SELECT round(p_num / p_den)::bigint
$$;

-- =====================================================================================
-- B. Salary statement and lunch subsidy
-- =====================================================================================

-- One row per run employee: the bank account is shown masked (bank name and the last 4
-- digits of the account valid at the end of the period); comments = the hold reason.
CREATE VIEW hr.v_salary_statement WITH (security_invoker = true) AS
SELECT r.id                    AS run_id,
       r.run_no,
       r.status                AS run_status,
       c.period_key,
       c.period_end,
       c.pay_date,
       row_number() OVER (PARTITION BY r.id ORDER BY o.name_en, e.employee_no)::integer AS sl_no,
       re.id                   AS run_employee_id,
       re.employee_id,
       e.employee_no,
       nm.name_en,
       d.name_en               AS designation,
       re.office_id,
       o.name_en               AS office_name,
       CASE WHEN ba.account_last4 IS NOT NULL THEN ba.bank_name || ' ****' || ba.account_last4 END AS account,
       re.gross_poisha,
       re.deductions_poisha,
       re.net_poisha,
       re.held,
       re.hold_reason          AS comments,
       re.currency_code
  FROM hr.pay_run_employees re
  JOIN hr.pay_runs r         ON r.id = re.run_id
  JOIN hr.pay_calendars c    ON c.id = r.calendar_id
  JOIN hr.employees e        ON e.id = re.employee_id
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = e.id
        AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to)
  LEFT JOIN hr.designations d ON d.id = re.designation_id
  LEFT JOIN hr.offices o      ON o.id = re.office_id
  LEFT JOIN LATERAL (SELECT b.bank_name, b.account_last4
                       FROM hr.employee_bank_accounts b
                      WHERE b.employee_id = re.employee_id AND b.effective_from <= c.period_end
                        AND (b.effective_to IS NULL OR c.period_end < b.effective_to)
                      ORDER BY b.effective_from DESC LIMIT 1) ba ON true;

-- The statement with full account numbers, for the bank: approve on payroll_runs and the
-- run's office scope (or all offices) in the caller's scope; finalised runs only. One
-- hr.sensitive_reveals row per call (employee_id NULL, 'salary_statement_accounts').
-- Needs app.enc_key. The numbers are never logged.
CREATE FUNCTION hr.salary_statement_with_accounts(p_run_id uuid)
RETURNS TABLE (sl_no integer, employee_id uuid, employee_no text, name_en text, designation text,
               office_name text, bank_name text, branch_name text, routing_no text, account_no text,
               net_poisha bigint, held boolean, comments text)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_run hr.pay_runs%ROWTYPE;
  v_key text := current_setting('app.enc_key', true);
BEGIN
  IF NOT hr.has_permission('payroll_runs', 'approve') THEN
    RAISE EXCEPTION 'Full account numbers need approve on payroll_runs'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT * INTO v_run FROM hr.pay_runs r WHERE r.id = p_run_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Pay run % does not exist', p_run_id USING ERRCODE = 'no_data_found';
  END IF;
  IF NOT (hr.has_all_offices() OR (v_run.office_scope_id IS NOT NULL AND hr.can_see_office(v_run.office_scope_id))) THEN
    RAISE EXCEPTION 'Pay run % is outside your office scope', v_run.run_no
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF v_run.status <> 'finalised' THEN
    RAISE EXCEPTION 'Pay run % is %; full account numbers are given only for a finalised run', v_run.run_no, v_run.status
      USING ERRCODE = 'check_violation';
  END IF;
  IF coalesce(v_key, '') = '' THEN
    RAISE EXCEPTION 'app.enc_key is not set' USING ERRCODE = 'invalid_parameter_value';
  END IF;

  INSERT INTO hr.sensitive_reveals (user_id, employee_id, field_name)
  VALUES (hr.current_user_id(), NULL, 'salary_statement_accounts');

  RETURN QUERY
  SELECT row_number() OVER (ORDER BY o.name_en, e.employee_no)::integer,
         re.employee_id, e.employee_no, nm.name_en, d.name_en, o.name_en,
         ba.bank_name, ba.branch_name, ba.routing_no,
         hr.pgp_sym_decrypt(ba.account_no_enc, v_key),
         re.net_poisha, re.held, re.hold_reason
    FROM hr.pay_run_employees re
    JOIN hr.pay_calendars c ON c.id = v_run.calendar_id
    JOIN hr.employees e     ON e.id = re.employee_id
    LEFT JOIN hr.employee_names nm
           ON nm.employee_id = e.id AND nm.effective_from <= current_date
          AND (nm.effective_to IS NULL OR current_date < nm.effective_to)
    LEFT JOIN hr.designations d ON d.id = re.designation_id
    LEFT JOIN hr.offices o      ON o.id = re.office_id
    LEFT JOIN LATERAL (SELECT b.bank_name, b.branch_name, b.routing_no, b.account_no_enc
                         FROM hr.employee_bank_accounts b
                        WHERE b.employee_id = re.employee_id AND b.effective_from <= c.period_end
                          AND (b.effective_to IS NULL OR c.period_end < b.effective_to)
                        ORDER BY b.effective_from DESC LIMIT 1) ba ON true
   WHERE re.run_id = p_run_id
   ORDER BY 1;
END
$$;

-- Lunch subsidy per run employee (rows with a LUNCH_SUBSIDY line).
CREATE VIEW hr.v_lunch_subsidy WITH (security_invoker = true) AS
SELECT r.id              AS run_id,
       r.run_no,
       r.status          AS run_status,
       c.period_key,
       c.period_end,
       row_number() OVER (PARTITION BY r.id ORDER BY o.name_en, e.employee_no)::integer AS sl_no,
       re.employee_id,
       e.employee_no,
       nm.name_en,
       d.name_en         AS designation,
       re.office_id,
       o.name_en         AS office_name,
       re.working_days,
       re.attended_days,
       l.amount_poisha,
       l.currency_code
  FROM hr.pay_run_employees re
  JOIN hr.pay_runs r        ON r.id = re.run_id
  JOIN hr.pay_calendars c   ON c.id = r.calendar_id
  JOIN hr.pay_run_lines l   ON l.run_employee_id = re.id
  JOIN hr.pay_components pc ON pc.id = l.component_id AND pc.component_code = 'LUNCH_SUBSIDY'
  JOIN hr.employees e       ON e.id = re.employee_id
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = e.id AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to)
  LEFT JOIN hr.designations d ON d.id = re.designation_id
  LEFT JOIN hr.offices o      ON o.id = re.office_id;

-- =====================================================================================
-- C. T.A. bills
-- =====================================================================================

-- Daily allowance per day for a range of pay grades. No overlapping grade ranges in
-- overlapping periods.
CREATE TABLE hr.ta_da_rates (
  id                uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  grade_from        SMALLINT    NOT NULL CHECK (grade_from >= 1),
  grade_to          SMALLINT    NOT NULL,
  da_per_day_poisha BIGINT      NOT NULL CHECK (da_per_day_poisha >= 0),
  effective_from    DATE        NOT NULL,
  effective_to      DATE        NULL,
  currency_code     CHAR(3)     NOT NULL DEFAULT 'BDT',
  created_at        timestamptz NOT NULL DEFAULT now(),
  updated_at        timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT ta_da_rates_grades_ck CHECK (grade_to >= grade_from),
  CONSTRAINT ta_da_rates_dates_ck  CHECK (effective_to IS NULL OR effective_to > effective_from),
  CONSTRAINT ta_da_rates_no_overlap EXCLUDE USING gist
    (int4range(grade_from, grade_to, '[]') WITH &&, daterange(effective_from, effective_to, '[)') WITH &&)
);
SELECT hr.attach_standard_triggers('hr.ta_da_rates');

CREATE TABLE hr.ta_bills (
  id                     uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  bill_no                TEXT        NOT NULL UNIQUE,
  employee_id            uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  office_id              uuid        NOT NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  purpose                TEXT        NOT NULL CHECK (btrim(purpose) <> ''),
  training_nomination_id uuid        NULL REFERENCES hr.training_nominations (id) ON DELETE RESTRICT,
  status                 TEXT        NOT NULL DEFAULT 'draft'
                           CHECK (status IN ('draft', 'submitted', 'checked', 'approved', 'rejected', 'withdrawn')),
  amount_claimed_poisha  BIGINT      NOT NULL DEFAULT 0 CHECK (amount_claimed_poisha >= 0),
  amount_approved_poisha BIGINT      NULL CHECK (amount_approved_poisha >= 0),
  advance_recovered_poisha BIGINT    NOT NULL DEFAULT 0 CHECK (advance_recovered_poisha >= 0),
  payable_id             uuid        NULL REFERENCES hr.employee_payables (id) ON DELETE RESTRICT,
  comments               TEXT        NULL,
  reject_reason          TEXT        NULL,
  created_by             uuid        NOT NULL DEFAULT hr.current_user_id()
                           REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  submitted_by           uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  submitted_at           timestamptz NULL,
  checked_by             uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  checked_at             timestamptz NULL,
  approved_by            uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  approved_at            timestamptz NULL,
  currency_code          CHAR(3)     NOT NULL DEFAULT 'BDT',
  created_at             timestamptz NOT NULL DEFAULT now(),
  updated_at             timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ta_bills_employee_id_idx            ON hr.ta_bills (employee_id, status);
CREATE INDEX ta_bills_office_id_idx              ON hr.ta_bills (office_id);
CREATE INDEX ta_bills_training_nomination_id_idx ON hr.ta_bills (training_nomination_id);
CREATE INDEX ta_bills_payable_id_idx             ON hr.ta_bills (payable_id);
CREATE INDEX ta_bills_created_by_idx             ON hr.ta_bills (created_by);
CREATE INDEX ta_bills_submitted_by_idx           ON hr.ta_bills (submitted_by);
CREATE INDEX ta_bills_checked_by_idx             ON hr.ta_bills (checked_by);
CREATE INDEX ta_bills_approved_by_idx            ON hr.ta_bills (approved_by);
SELECT hr.attach_standard_triggers('hr.ta_bills');

CREATE TABLE hr.ta_bill_lines (
  id                uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  bill_id           uuid        NOT NULL REFERENCES hr.ta_bills (id) ON DELETE RESTRICT,
  journey_date      DATE        NOT NULL,
  from_place        TEXT        NOT NULL CHECK (btrim(from_place) <> ''),
  to_place          TEXT        NOT NULL CHECK (btrim(to_place) <> ''),
  travel_mode       TEXT        NOT NULL
                      CHECK (travel_mode IN ('bus', 'train', 'air', 'launch', 'car', 'rickshaw', 'other')),
  fare_poisha       BIGINT      NOT NULL DEFAULT 0 CHECK (fare_poisha >= 0),
  da_days_x100      INTEGER     NOT NULL DEFAULT 0 CHECK (da_days_x100 >= 0),
  da_rate_poisha    BIGINT      NOT NULL DEFAULT 0 CHECK (da_rate_poisha >= 0),
  other_poisha      BIGINT      NOT NULL DEFAULT 0 CHECK (other_poisha >= 0),
  line_total_poisha BIGINT      NOT NULL DEFAULT 0 CHECK (line_total_poisha >= 0),
  remarks           TEXT        NULL,
  currency_code     CHAR(3)     NOT NULL DEFAULT 'BDT',
  created_at        timestamptz NOT NULL DEFAULT now(),
  updated_at        timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX ta_bill_lines_bill_id_idx ON hr.ta_bill_lines (bill_id, journey_date);
SELECT hr.attach_standard_triggers('hr.ta_bill_lines');

-- Pay grade of an employee on a date (issued pay fixation), for DA rates.
CREATE FUNCTION hr.grade_on(p_employee_id uuid, p_date date) RETURNS smallint
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  SELECT g.grade_no
    FROM hr.pay_fixations f JOIN hr.pay_grades g ON g.id = f.pay_grade_id
   WHERE f.employee_id = p_employee_id AND f.status = 'issued'
     AND f.effective_from <= p_date AND (f.effective_to IS NULL OR p_date < f.effective_to)
   ORDER BY f.effective_from DESC
   LIMIT 1
$$;

-- DA rate for an employee's grade on a journey date; raises when there is none.
CREATE FUNCTION hr.ta_da_rate_for(p_employee_id uuid, p_date date) RETURNS bigint
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_grade smallint := hr.grade_on(p_employee_id, p_date);
  v_rate  bigint;
BEGIN
  SELECT r.da_per_day_poisha INTO v_rate
    FROM hr.ta_da_rates r
   WHERE v_grade BETWEEN r.grade_from AND r.grade_to
     AND r.effective_from <= p_date AND (r.effective_to IS NULL OR p_date < r.effective_to);
  IF v_rate IS NULL THEN
    RAISE EXCEPTION 'There is no DA rate for grade % on % (no DA rate)', coalesce(v_grade::text, '(none)'), p_date
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN v_rate;
END
$$;

-- Posting office of an employee on a date (the bill's office).
CREATE FUNCTION hr.office_on(p_employee_id uuid, p_date date) RETURNS uuid
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  SELECT coalesce(
           (SELECT p.office_id FROM hr.employee_postings p
             WHERE p.employee_id = p_employee_id AND p.effective_from <= p_date
               AND (p.effective_to IS NULL OR p_date < p.effective_to)
             ORDER BY p.effective_from DESC LIMIT 1),
           (SELECT coalesce(e.current_office_id, e.appointed_office_id) FROM hr.employees e WHERE e.id = p_employee_id))
$$;

-- Recomputes a bill's claimed amount from its lines (as the system).
CREATE FUNCTION hr.ta_bill_refresh_total(p_bill_id uuid) RETURNS void
LANGUAGE sql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  UPDATE hr.ta_bills b
     SET amount_claimed_poisha = coalesce((SELECT sum(l.line_total_poisha) FROM hr.ta_bill_lines l
                                            WHERE l.bill_id = b.id), 0)
   WHERE b.id = p_bill_id
$$;

-- Bills. Insert: draft, created_by = the current user, the employee's own bill or create
-- on salary_allowances; bill_no 'TA-NNNNNN'; office = the employee's posting today.
-- Steps (each by a different user):
--   draft -> submitted      the employee or a user with create / edit; needs a line
--   submitted -> checked    edit on salary_allowances, not the submitter
--   checked -> approved     approve on salary_allowances, neither the submitter nor the
--                           checker; amount_approved (default the claimed amount) may not
--                           exceed the claim, and a lower amount needs comments
--   submitted / checked -> rejected   edit or approve, with a reason
--   draft / submitted -> withdrawn    the employee or the creator
-- A draft's purpose may change; amount_claimed only by the system (from the lines).
-- Approved, rejected and withdrawn bills never change.
CREATE FUNCTION hr.check_ta_bill() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system boolean := current_user = 'rakub_owner';
  v_me     uuid    := hr.current_user_id();
  v_own    boolean;
  v_move   text;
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

CREATE TRIGGER trg_20_ta_bill BEFORE INSERT OR UPDATE ON hr.ta_bills
  FOR EACH ROW EXECUTE FUNCTION hr.check_ta_bill();

-- Approval effects (as the system): open approved T.A. advances of the employee are
-- recovered from the approved amount (oldest first); the rest becomes an approved
-- 'ta_bill' payable paid through payroll (source_ref = the bill number).
CREATE FUNCTION hr.ta_bill_approve_effects() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_left bigint;
  v_take bigint;
  v_rec  bigint := 0;
  v_pay  uuid;
  r      record;
BEGIN
  IF NOT (OLD.status = 'checked' AND NEW.status = 'approved') THEN
    RETURN NULL;
  END IF;
  v_left := NEW.amount_approved_poisha;
  FOR r IN SELECT x.id, x.amount_poisha - x.recovered_poisha AS open_amt
             FROM hr.employee_receivables x
            WHERE x.employee_id = NEW.employee_id AND x.receivable_kind = 'advance_ta' AND x.status = 'approved'
            ORDER BY x.start_month, x.created_at
  LOOP
    EXIT WHEN v_left <= 0;
    v_take := least(v_left, r.open_amt);
    UPDATE hr.employee_receivables
       SET recovered_poisha = recovered_poisha + v_take,
           status = CASE WHEN recovered_poisha + v_take >= amount_poisha THEN 'recovered' ELSE status END
     WHERE id = r.id;
    v_left := v_left - v_take;
    v_rec  := v_rec + v_take;
  END LOOP;
  IF v_left > 0 THEN
    INSERT INTO hr.employee_payables (employee_id, payable_kind, amount_poisha, pay_via, source_ref, reason)
    VALUES (NEW.employee_id, 'ta_bill', v_left, 'payroll', NEW.bill_no, 'T.A. bill ' || NEW.bill_no)
    RETURNING id INTO v_pay;
    UPDATE hr.employee_payables SET status = 'approved' WHERE id = v_pay;
  END IF;
  UPDATE hr.ta_bills SET payable_id = v_pay, advance_recovered_poisha = v_rec WHERE id = NEW.id;
  RETURN NULL;
END
$$;

CREATE TRIGGER trg_40_ta_bill_approve AFTER UPDATE ON hr.ta_bills
  FOR EACH ROW EXECUTE FUNCTION hr.ta_bill_approve_effects();

-- Lines: only on a draft bill; the DA rate comes from the employee's grade on the
-- journey date (a rate must exist); line total = fare + other + DA days x rate.
CREATE FUNCTION hr.check_ta_bill_line() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_bill hr.ta_bills%ROWTYPE;
BEGIN
  SELECT * INTO v_bill FROM hr.ta_bills b WHERE b.id = NEW.bill_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'T.A. bill % does not exist or is not visible', NEW.bill_id USING ERRCODE = 'foreign_key_violation';
  END IF;
  IF v_bill.status <> 'draft' THEN
    RAISE EXCEPTION 'Lines of T.A. bill % change only while it is a draft', v_bill.bill_no
      USING ERRCODE = 'check_violation';
  END IF;
  IF TG_OP = 'UPDATE' AND NEW.bill_id IS DISTINCT FROM OLD.bill_id THEN
    RAISE EXCEPTION 'A T.A. bill line cannot move to another bill' USING ERRCODE = 'check_violation';
  END IF;
  NEW.da_rate_poisha    := hr.ta_da_rate_for(v_bill.employee_id, NEW.journey_date);
  NEW.line_total_poisha := NEW.fare_poisha + NEW.other_poisha
                           + hr.half_up_div(NEW.da_days_x100::numeric * NEW.da_rate_poisha, 100);
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_ta_bill_line BEFORE INSERT OR UPDATE ON hr.ta_bill_lines
  FOR EACH ROW EXECUTE FUNCTION hr.check_ta_bill_line();

CREATE FUNCTION hr.ta_bill_line_total_effects() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
BEGIN
  PERFORM hr.ta_bill_refresh_total(NEW.bill_id);
  RETURN NULL;
END
$$;

CREATE TRIGGER trg_40_ta_bill_line_total AFTER INSERT OR UPDATE ON hr.ta_bill_lines
  FOR EACH ROW EXECUTE FUNCTION hr.ta_bill_line_total_effects();

-- Travelling bill report: one row per bill.
CREATE VIEW hr.v_travelling_bill_report WITH (security_invoker = true) AS
SELECT b.id                     AS bill_id,
       b.bill_no,
       b.employee_id,
       e.employee_no,
       nm.name_en,
       d.name_en                AS designation,
       b.office_id,
       o.name_en                AS office_name,
       b.purpose,
       (SELECT min(l.journey_date) FROM hr.ta_bill_lines l WHERE l.bill_id = b.id) AS first_journey_date,
       (SELECT max(l.journey_date) FROM hr.ta_bill_lines l WHERE l.bill_id = b.id) AS last_journey_date,
       b.status,
       b.amount_claimed_poisha,
       b.amount_approved_poisha,
       b.advance_recovered_poisha,
       b.comments,
       b.submitted_at,
       b.approved_at,
       b.currency_code
  FROM hr.ta_bills b
  JOIN hr.employees e ON e.id = b.employee_id
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = e.id AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to)
  LEFT JOIN hr.designations d ON d.id = e.current_designation_id
  LEFT JOIN hr.offices o      ON o.id = b.office_id;

-- =====================================================================================
-- D. Bonuses
-- =====================================================================================

CREATE TABLE hr.bonus_types (
  id                   uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  bonus_code           TEXT        NOT NULL UNIQUE CHECK (bonus_code ~ '^[a-z][a-z0-9_]*$'),
  name_en              TEXT        NOT NULL,
  name_bn              TEXT        NULL,
  component_code       TEXT        NOT NULL UNIQUE REFERENCES hr.pay_components (component_code) ON DELETE RESTRICT,
  amount_basis         TEXT        NOT NULL CHECK (amount_basis IN ('basic_multiple', 'input')),
  basic_multiple_bps   INTEGER     NULL CHECK (basic_multiple_bps >= 0),
  min_service_months   SMALLINT    NOT NULL DEFAULT 0 CHECK (min_service_months >= 0),
  once_per_fiscal_year BOOLEAN     NOT NULL DEFAULT false,
  is_active            BOOLEAN     NOT NULL DEFAULT true,
  created_at           timestamptz NOT NULL DEFAULT now(),
  updated_at           timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT bonus_types_basis_ck
    CHECK ((amount_basis = 'basic_multiple') = (basic_multiple_bps IS NOT NULL))
);
SELECT hr.attach_standard_triggers('hr.bonus_types');

-- A draft bonus run: a calendar of the 'bonus' cycle for the month of the pay date
-- (period_key given; reused when it exists) and a run whose component_codes is the
-- bonus component. Needs create on payroll_runs and the office scope (or all offices).
CREATE FUNCTION hr.create_bonus_run(p_payroll_id uuid, p_bonus_code text, p_period_key text, p_pay_date date,
                                    p_office_scope_id uuid DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_type  hr.bonus_types%ROWTYPE;
  v_cycle uuid;
  v_cal   uuid;
  v_run   uuid;
BEGIN
  IF NOT (hr.has_permission('payroll_runs', 'create') OR hr.has_permission('payroll_runs', 'edit')) THEN
    RAISE EXCEPTION 'Creating a bonus run needs create on payroll_runs' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NOT (hr.has_all_offices() OR (p_office_scope_id IS NOT NULL AND hr.can_see_office(p_office_scope_id))) THEN
    RAISE EXCEPTION 'The bonus run''s office scope must be in yours' USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT * INTO v_type FROM hr.bonus_types t WHERE t.bonus_code = p_bonus_code AND t.is_active;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Unknown or inactive bonus type %', p_bonus_code USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF coalesce(btrim(p_period_key), '') = '' OR p_pay_date IS NULL THEN
    RAISE EXCEPTION 'A bonus run needs a period key and a pay date' USING ERRCODE = 'invalid_parameter_value';
  END IF;
  SELECT cy.id INTO v_cycle FROM hr.pay_cycles cy
   WHERE cy.cycle_kind = 'bonus' AND cy.is_active
   ORDER BY (cy.cycle_code = 'bonus') DESC, cy.cycle_code
   LIMIT 1;
  IF v_cycle IS NULL THEN
    RAISE EXCEPTION 'There is no active bonus pay cycle' USING ERRCODE = 'no_data_found';
  END IF;
  SELECT c.id INTO v_cal FROM hr.pay_calendars c WHERE c.cycle_id = v_cycle AND c.period_key = p_period_key;
  IF v_cal IS NULL THEN
    INSERT INTO hr.pay_calendars (cycle_id, period_key, period_start, period_end, pay_date)
    VALUES (v_cycle, p_period_key, date_trunc('month', p_pay_date)::date,
            (date_trunc('month', p_pay_date) + interval '1 month - 1 day')::date, p_pay_date)
    RETURNING id INTO v_cal;
  END IF;
  INSERT INTO hr.pay_runs (payroll_id, calendar_id, office_scope_id, component_codes)
  VALUES (p_payroll_id, v_cal, p_office_scope_id, ARRAY[v_type.component_code])
  RETURNING id INTO v_run;
  RETURN v_run;
END
$$;

-- Bonus and LFA payments of finalised runs (amount > 0).
CREATE VIEW hr.v_bonus_list WITH (security_invoker = true) AS
SELECT r.id              AS run_id,
       r.run_no,
       c.period_key,
       c.pay_date,
       hr.fiscal_year_of(c.pay_date) AS fiscal_year,
       bt.bonus_code,
       bt.name_en        AS bonus_name_en,
       re.employee_id,
       e.employee_no,
       nm.name_en,
       d.name_en         AS designation,
       re.office_id,
       o.name_en         AS office_name,
       re.basic_poisha,
       l.amount_poisha,
       l.currency_code
  FROM hr.pay_run_lines l
  JOIN hr.pay_components pc   ON pc.id = l.component_id
  JOIN hr.bonus_types bt      ON bt.component_code = pc.component_code
  JOIN hr.pay_run_employees re ON re.id = l.run_employee_id
  JOIN hr.pay_runs r          ON r.id = re.run_id AND r.status = 'finalised'
  JOIN hr.pay_calendars c     ON c.id = r.calendar_id
  JOIN hr.employees e         ON e.id = re.employee_id
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = e.id AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to)
  LEFT JOIN hr.designations d ON d.id = re.designation_id
  LEFT JOIN hr.offices o      ON o.id = re.office_id
 WHERE l.amount_poisha > 0;

CREATE VIEW hr.v_lfa_list WITH (security_invoker = true) AS
SELECT v.run_id, v.run_no, v.period_key, v.pay_date, v.fiscal_year, v.employee_id, v.employee_no, v.name_en,
       v.designation, v.office_id, v.office_name, v.basic_poisha, v.amount_poisha, v.currency_code
  FROM hr.v_bonus_list v
 WHERE v.bonus_code = 'lfa';

-- =====================================================================================
-- E. Income tax
-- =====================================================================================

CREATE TABLE hr.tax_years (
  id          uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  fiscal_year SMALLINT    NOT NULL UNIQUE CHECK (fiscal_year BETWEEN 2000 AND 2200),
  status      TEXT        NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'closed')),
  closed_by   uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  closed_at   timestamptz NULL,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT tax_years_closed_ck CHECK ((status = 'closed') = (closed_at IS NOT NULL))
);
CREATE INDEX tax_years_closed_by_idx ON hr.tax_years (closed_by);
SELECT hr.attach_standard_triggers('hr.tax_years');

-- Slabs per fiscal year and taxpayer category, applied in slab_order; the last slab has
-- no width (the rest of the income).
CREATE TABLE hr.tax_slabs (
  id                uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  fiscal_year       SMALLINT    NOT NULL REFERENCES hr.tax_years (fiscal_year) ON DELETE RESTRICT,
  taxpayer_category TEXT        NOT NULL
                      CHECK (taxpayer_category IN ('general', 'female_senior', 'disabled', 'freedom_fighter',
                                                   'third_gender')),
  slab_order        SMALLINT    NOT NULL CHECK (slab_order >= 1),
  slab_width_poisha BIGINT      NULL CHECK (slab_width_poisha > 0),
  rate_bps          INTEGER     NOT NULL CHECK (rate_bps BETWEEN 0 AND 10000),
  currency_code     CHAR(3)     NOT NULL DEFAULT 'BDT',
  created_at        timestamptz NOT NULL DEFAULT now(),
  updated_at        timestamptz NOT NULL DEFAULT now(),
  -- Also serves the fiscal_year foreign key.
  CONSTRAINT tax_slabs_order_uq UNIQUE (fiscal_year, taxpayer_category, slab_order)
);
SELECT hr.attach_standard_triggers('hr.tax_slabs');

CREATE TABLE hr.tax_rules (
  id                        uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  fiscal_year               SMALLINT    NOT NULL UNIQUE REFERENCES hr.tax_years (fiscal_year) ON DELETE RESTRICT,
  exempt_bps                INTEGER     NOT NULL CHECK (exempt_bps BETWEEN 0 AND 10000),
  exempt_cap_poisha         BIGINT      NOT NULL CHECK (exempt_cap_poisha >= 0),
  rebate_income_bps         INTEGER     NOT NULL CHECK (rebate_income_bps BETWEEN 0 AND 10000),
  rebate_investment_bps     INTEGER     NOT NULL CHECK (rebate_investment_bps BETWEEN 0 AND 10000),
  rebate_cap_poisha         BIGINT      NOT NULL CHECK (rebate_cap_poisha >= 0),
  min_tax_city_corp_poisha  BIGINT      NOT NULL CHECK (min_tax_city_corp_poisha >= 0),
  min_tax_other_city_poisha BIGINT      NOT NULL CHECK (min_tax_other_city_poisha >= 0),
  min_tax_other_area_poisha BIGINT      NOT NULL CHECK (min_tax_other_area_poisha >= 0),
  currency_code             CHAR(3)     NOT NULL DEFAULT 'BDT',
  created_at                timestamptz NOT NULL DEFAULT now(),
  updated_at                timestamptz NOT NULL DEFAULT now()
);
SELECT hr.attach_standard_triggers('hr.tax_rules');

CREATE TABLE hr.employee_tax_profiles (
  id                         uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id                uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  fiscal_year                SMALLINT    NOT NULL REFERENCES hr.tax_years (fiscal_year) ON DELETE RESTRICT,
  taxpayer_category          TEXT        NOT NULL DEFAULT 'general'
                               CHECK (taxpayer_category IN ('general', 'female_senior', 'disabled', 'freedom_fighter',
                                                            'third_gender')),
  area                       TEXT        NOT NULL DEFAULT 'other_area'
                               CHECK (area IN ('city_corp', 'other_city', 'other_area')),
  declared_investment_poisha BIGINT      NOT NULL DEFAULT 0 CHECK (declared_investment_poisha >= 0),
  other_income_poisha        BIGINT      NOT NULL DEFAULT 0 CHECK (other_income_poisha >= 0),
  currency_code              CHAR(3)     NOT NULL DEFAULT 'BDT',
  created_at                 timestamptz NOT NULL DEFAULT now(),
  updated_at                 timestamptz NOT NULL DEFAULT now(),
  -- Also serves the employee_id foreign key.
  CONSTRAINT employee_tax_profiles_uq UNIQUE (employee_id, fiscal_year)
);
CREATE INDEX employee_tax_profiles_fiscal_year_idx ON hr.employee_tax_profiles (fiscal_year);
SELECT hr.attach_standard_triggers('hr.employee_tax_profiles');

-- The tax figures of one employee for one pay run (written by the calculation).
-- High volume: no triggers (the runs are audited).
CREATE TABLE hr.tax_computations (
  id                      uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  run_id                  uuid        NULL REFERENCES hr.pay_runs (id) ON DELETE RESTRICT,
  employee_id             uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  fiscal_year             SMALLINT    NOT NULL,
  period_end              DATE        NOT NULL,
  months_left             SMALLINT    NOT NULL CHECK (months_left BETWEEN 0 AND 12),
  taxpayer_category       TEXT        NOT NULL,
  area                    TEXT        NOT NULL,
  taxable_to_date_poisha  BIGINT      NOT NULL,
  current_taxable_poisha  BIGINT      NOT NULL,
  taxable_salary_poisha   BIGINT      NOT NULL,
  exemption_poisha        BIGINT      NOT NULL,
  other_income_poisha     BIGINT      NOT NULL,
  taxable_income_poisha   BIGINT      NOT NULL,
  gross_tax_poisha        BIGINT      NOT NULL,
  rebate_poisha           BIGINT      NOT NULL,
  net_tax_poisha          BIGINT      NOT NULL,
  deducted_to_date_poisha BIGINT      NOT NULL,
  monthly_tds_poisha      BIGINT      NOT NULL,
  currency_code           CHAR(3)     NOT NULL DEFAULT 'BDT',
  created_at              timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT tax_computations_run_employee_uq UNIQUE (run_id, employee_id)
);
CREATE INDEX tax_computations_employee_idx ON hr.tax_computations (employee_id, fiscal_year, period_end);

-- A closed tax year never reopens and is closed only by hr.close_tax_year; its slabs and
-- rules never change. Profiles of a closed year never change either.
CREATE FUNCTION hr.check_tax_year() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'open' THEN
      RAISE EXCEPTION 'A new tax year starts open' USING ERRCODE = 'check_violation';
    END IF;
    IF current_user <> 'rakub_owner' AND NOT hr.has_permission('income_tax', 'approve') THEN
      RAISE EXCEPTION 'Adding a tax year needs approve on income_tax' USING ERRCODE = 'insufficient_privilege';
    END IF;
    RETURN NEW;
  END IF;
  IF NEW.fiscal_year IS DISTINCT FROM OLD.fiscal_year THEN
    RAISE EXCEPTION 'The fiscal year of a tax year cannot change' USING ERRCODE = 'check_violation';
  END IF;
  IF OLD.status = 'closed' THEN
    RAISE EXCEPTION 'Tax year % is closed; it cannot change', OLD.fiscal_year USING ERRCODE = 'check_violation';
  END IF;
  IF NEW.status = 'closed' AND current_user <> 'rakub_owner' THEN
    RAISE EXCEPTION 'A tax year is closed with hr.close_tax_year' USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_tax_year BEFORE INSERT OR UPDATE ON hr.tax_years
  FOR EACH ROW EXECUTE FUNCTION hr.check_tax_year();

CREATE FUNCTION hr.check_tax_year_detail() RETURNS trigger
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
  IF TG_TABLE_NAME = 'employee_tax_profiles' AND TG_OP = 'UPDATE'
     AND NEW.employee_id IS DISTINCT FROM OLD.employee_id THEN
    RAISE EXCEPTION 'The employee of a tax profile cannot change' USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_tax_slab BEFORE INSERT OR UPDATE ON hr.tax_slabs
  FOR EACH ROW EXECUTE FUNCTION hr.check_tax_year_detail();
CREATE TRIGGER trg_20_tax_rule BEFORE INSERT OR UPDATE ON hr.tax_rules
  FOR EACH ROW EXECUTE FUNCTION hr.check_tax_year_detail();
CREATE TRIGGER trg_20_employee_tax_profile BEFORE INSERT OR UPDATE ON hr.employee_tax_profiles
  FOR EACH ROW EXECUTE FUNCTION hr.check_tax_year_detail();

-- Tax on an income by the year's slabs: sum of (part of the income in each slab x rate),
-- rounded half up to whole poisha. Raises P0002 when the year and category have no slabs.
CREATE FUNCTION hr.tax_on_income(p_fiscal_year smallint, p_category text, p_income_poisha bigint) RETURNS bigint
LANGUAGE plpgsql STABLE
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_left numeric := greatest(coalesce(p_income_poisha, 0), 0);
  v_sum  numeric := 0;
  v_part numeric;
  v_n    integer := 0;
  s      record;
BEGIN
  FOR s IN SELECT t.slab_width_poisha, t.rate_bps FROM hr.tax_slabs t
            WHERE t.fiscal_year = p_fiscal_year AND t.taxpayer_category = p_category
            ORDER BY t.slab_order
  LOOP
    v_n := v_n + 1;
    EXIT WHEN v_left <= 0;
    v_part := CASE WHEN s.slab_width_poisha IS NULL THEN v_left ELSE least(v_left, s.slab_width_poisha) END;
    v_sum  := v_sum + v_part * s.rate_bps;
    v_left := v_left - v_part;
  END LOOP;
  IF v_n = 0 THEN
    RAISE EXCEPTION 'There are no tax slabs for fiscal year % category % (no tax slabs)', p_fiscal_year, p_category
      USING ERRCODE = 'no_data_found';
  END IF;
  RETURN hr.half_up_div(v_sum, 10000);
END
$$;

-- The yearly figures from a taxable salary: exemption (share of the salary, capped),
-- taxable income (+ other income), gross tax by the slabs, rebate (least of the income
-- share, the investment share and the cap), net tax (raised to the area's minimum tax
-- when there is any gross tax). Raises P0002 when the year has no rules.
CREATE FUNCTION hr.tax_year_figures(p_fiscal_year smallint, p_category text, p_area text,
                                    p_taxable_salary_poisha bigint, p_other_income_poisha bigint,
                                    p_investment_poisha bigint,
                                    OUT exemption_poisha bigint, OUT taxable_income_poisha bigint,
                                    OUT gross_tax_poisha bigint, OUT rebate_poisha bigint, OUT net_tax_poisha bigint)
LANGUAGE plpgsql STABLE
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_rule hr.tax_rules%ROWTYPE;
BEGIN
  SELECT * INTO v_rule FROM hr.tax_rules r WHERE r.fiscal_year = p_fiscal_year;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'There are no tax rules for fiscal year % (no tax rules)', p_fiscal_year
      USING ERRCODE = 'no_data_found';
  END IF;
  exemption_poisha      := least(hr.half_up_div(p_taxable_salary_poisha::numeric * v_rule.exempt_bps, 10000),
                                 v_rule.exempt_cap_poisha);
  taxable_income_poisha := greatest(p_taxable_salary_poisha - exemption_poisha + coalesce(p_other_income_poisha, 0), 0);
  gross_tax_poisha      := hr.tax_on_income(p_fiscal_year, p_category, taxable_income_poisha);
  rebate_poisha         := least(hr.half_up_div(taxable_income_poisha::numeric * v_rule.rebate_income_bps, 10000),
                                 hr.half_up_div(coalesce(p_investment_poisha, 0)::numeric * v_rule.rebate_investment_bps, 10000),
                                 v_rule.rebate_cap_poisha);
  net_tax_poisha        := greatest(gross_tax_poisha - rebate_poisha, 0);
  IF gross_tax_poisha > 0 THEN
    net_tax_poisha := greatest(net_tax_poisha,
                               CASE p_area WHEN 'city_corp'  THEN v_rule.min_tax_city_corp_poisha
                                           WHEN 'other_city' THEN v_rule.min_tax_other_city_poisha
                                           ELSE v_rule.min_tax_other_area_poisha END);
  END IF;
END
$$;

-- Taxable earnings and INCOME_TAX deducted for an employee in the finalised runs of a
-- fiscal year: normal runs of earlier months, and other runs up to the period end.
CREATE FUNCTION hr.tax_to_date(p_employee_id uuid, p_fiscal_year smallint, p_period_end date,
                               OUT taxable_poisha bigint, OUT deducted_poisha bigint)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  SELECT coalesce(sum(l.amount_poisha) FILTER (WHERE pc.is_taxable AND pc.component_kind = 'earning'), 0)::bigint,
         coalesce(sum(l.amount_poisha) FILTER (WHERE pc.component_code = 'INCOME_TAX'), 0)::bigint
    FROM hr.pay_run_employees re
    JOIN hr.pay_runs r        ON r.id = re.run_id AND r.status = 'finalised'
    JOIN hr.pay_calendars c   ON c.id = r.calendar_id
    JOIN hr.pay_cycles cy     ON cy.id = c.cycle_id
    JOIN hr.pay_run_lines l   ON l.run_employee_id = re.id
    JOIN hr.pay_components pc ON pc.id = l.component_id
   WHERE re.employee_id = p_employee_id
     AND c.period_end >= make_date(p_fiscal_year, 7, 1)
     AND CASE WHEN cy.cycle_kind = 'normal' THEN c.period_end < date_trunc('month', p_period_end)::date
              ELSE c.period_end <= p_period_end END
$$;

-- The projected yearly tax for an employee at a period end, with the current month's
-- taxable earnings repeated for the months left (this month to June). No access check
-- (callers check); not granted.
CREATE FUNCTION hr.tax_compute(p_employee_id uuid, p_fiscal_year smallint, p_period_end date,
                               p_current_taxable_poisha bigint) RETURNS hr.tax_computations
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v      hr.tax_computations;
  v_prof hr.employee_tax_profiles%ROWTYPE;
  v_td   record;
  v_f    record;
BEGIN
  SELECT * INTO v_prof FROM hr.employee_tax_profiles p
   WHERE p.employee_id = p_employee_id AND p.fiscal_year = p_fiscal_year;
  v.employee_id            := p_employee_id;
  v.fiscal_year            := p_fiscal_year;
  v.period_end             := p_period_end;
  v.taxpayer_category      := coalesce(v_prof.taxpayer_category, 'general');
  v.area                   := coalesce(v_prof.area, 'other_area');
  v.other_income_poisha    := coalesce(v_prof.other_income_poisha, 0);
  v.months_left            := greatest(least(12 - ((extract(year FROM p_period_end)::int * 12 + extract(month FROM p_period_end)::int)
                                                  - (p_fiscal_year * 12 + 7)), 12), 1);
  SELECT * INTO v_td FROM hr.tax_to_date(p_employee_id, p_fiscal_year, p_period_end);
  v.taxable_to_date_poisha  := v_td.taxable_poisha;
  v.deducted_to_date_poisha := v_td.deducted_poisha;
  v.current_taxable_poisha  := coalesce(p_current_taxable_poisha, 0);
  v.taxable_salary_poisha   := v.taxable_to_date_poisha + v.current_taxable_poisha * v.months_left;
  SELECT * INTO v_f FROM hr.tax_year_figures(p_fiscal_year, v.taxpayer_category, v.area, v.taxable_salary_poisha,
                                             v.other_income_poisha, coalesce(v_prof.declared_investment_poisha, 0));
  v.exemption_poisha      := v_f.exemption_poisha;
  v.taxable_income_poisha := v_f.taxable_income_poisha;
  v.gross_tax_poisha      := v_f.gross_tax_poisha;
  v.rebate_poisha         := v_f.rebate_poisha;
  v.net_tax_poisha        := v_f.net_tax_poisha;
  -- Rounded up to whole taka.
  v.monthly_tds_poisha    := greatest(ceil((v.net_tax_poisha - v.deducted_to_date_poisha)::numeric
                                           / (v.months_left * 100)) * 100, 0)::bigint;
  v.currency_code         := 'BDT';
  RETURN v;
END
$$;

-- The same for callers: view on income_tax or payroll_runs, or the employee's own.
CREATE FUNCTION hr.compute_annual_tax(p_employee_id uuid, p_fiscal_year smallint, p_period_end date,
                                      p_current_taxable_poisha bigint) RETURNS hr.tax_computations
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
BEGIN
  IF NOT (hr.has_permission('income_tax', 'view') OR hr.has_permission('payroll_runs', 'view')
          OR p_employee_id IS NOT DISTINCT FROM hr.current_employee_id()) THEN
    RAISE EXCEPTION 'A tax computation needs view on income_tax' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN hr.tax_compute(p_employee_id, p_fiscal_year, p_period_end, p_current_taxable_poisha);
END
$$;

-- Closes a tax year: for every employee with finalised runs in the year, the yearly
-- figures from the actual taxable earnings; the difference to the tax deducted becomes
-- an approved 'income_tax' payable (over-deduction, paid through payroll) or an approved
-- 'income_tax_claim' receivable (under-deduction, recovered from July of the next year).
-- Needs approve on income_tax; the year must be open and have rules.
CREATE FUNCTION hr.close_tax_year(p_fiscal_year smallint)
RETURNS TABLE (employee_id uuid, employee_no text, taxable_salary bigint, exemption bigint, taxable_income bigint,
               gross_tax bigint, rebate bigint, net_tax bigint, deducted bigint, difference bigint,
               payable_id uuid, receivable_id uuid)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_year hr.tax_years%ROWTYPE;
  v_fy   text := hr.fiscal_year_label(p_fiscal_year);
  v_id   uuid;
  r      record;
  f      record;
BEGIN
  IF NOT hr.has_permission('income_tax', 'approve') THEN
    RAISE EXCEPTION 'Closing a tax year needs approve on income_tax' USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT * INTO v_year FROM hr.tax_years y WHERE y.fiscal_year = p_fiscal_year FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Tax year % does not exist', p_fiscal_year USING ERRCODE = 'no_data_found';
  END IF;
  IF v_year.status = 'closed' THEN
    RAISE EXCEPTION 'Tax year % is already closed', p_fiscal_year USING ERRCODE = 'check_violation';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.tax_rules t WHERE t.fiscal_year = p_fiscal_year) THEN
    RAISE EXCEPTION 'There are no tax rules for fiscal year % (no tax rules)', p_fiscal_year
      USING ERRCODE = 'no_data_found';
  END IF;

  FOR r IN
    SELECT re.employee_id AS emp, e.employee_no AS emp_no,
           coalesce(sum(l.amount_poisha) FILTER (WHERE pc.is_taxable AND pc.component_kind = 'earning'), 0)::bigint AS taxable,
           coalesce(sum(l.amount_poisha) FILTER (WHERE pc.component_code = 'INCOME_TAX'), 0)::bigint AS ded,
           coalesce(max(p.taxpayer_category), 'general') AS cat,
           coalesce(max(p.area), 'other_area') AS area,
           coalesce(max(p.other_income_poisha), 0) AS other_inc,
           coalesce(max(p.declared_investment_poisha), 0) AS invest
      FROM hr.pay_run_employees re
      JOIN hr.pay_runs rn       ON rn.id = re.run_id AND rn.status = 'finalised'
      JOIN hr.pay_calendars c   ON c.id = rn.calendar_id
      JOIN hr.pay_run_lines l   ON l.run_employee_id = re.id
      JOIN hr.pay_components pc ON pc.id = l.component_id
      JOIN hr.employees e       ON e.id = re.employee_id
      LEFT JOIN hr.employee_tax_profiles p ON p.employee_id = re.employee_id AND p.fiscal_year = p_fiscal_year
     WHERE NOT re.held
       AND c.period_end BETWEEN make_date(p_fiscal_year, 7, 1) AND make_date(p_fiscal_year + 1, 6, 30)
     GROUP BY re.employee_id, e.employee_no
     ORDER BY e.employee_no
  LOOP
    SELECT * INTO f FROM hr.tax_year_figures(p_fiscal_year, r.cat, r.area, r.taxable, r.other_inc, r.invest);
    employee_id    := r.emp;
    employee_no    := r.emp_no;
    taxable_salary := r.taxable;
    exemption      := f.exemption_poisha;
    taxable_income := f.taxable_income_poisha;
    gross_tax      := f.gross_tax_poisha;
    rebate         := f.rebate_poisha;
    net_tax        := f.net_tax_poisha;
    deducted       := r.ded;
    difference     := f.net_tax_poisha - r.ded;
    payable_id     := NULL;
    receivable_id  := NULL;
    IF difference < 0 THEN
      INSERT INTO hr.employee_payables (employee_id, payable_kind, amount_poisha, pay_via, source_ref, reason)
      VALUES (r.emp, 'income_tax', -difference, 'payroll', 'TAX-' || p_fiscal_year,
              'Income tax over-deducted in FY ' || v_fy)
      RETURNING id INTO v_id;
      UPDATE hr.employee_payables SET status = 'approved' WHERE id = v_id;
      payable_id := v_id;
    ELSIF difference > 0 THEN
      INSERT INTO hr.employee_receivables (employee_id, receivable_kind, amount_poisha, installment_poisha,
                                           start_month, source_ref, reason)
      VALUES (r.emp, 'income_tax_claim', difference, difference, make_date(p_fiscal_year + 1, 7, 1),
              'TAX-' || p_fiscal_year, 'Income tax under-deducted in FY ' || v_fy)
      RETURNING id INTO v_id;
      UPDATE hr.employee_receivables SET status = 'approved' WHERE id = v_id;
      receivable_id := v_id;
    END IF;
    RETURN NEXT;
  END LOOP;

  UPDATE hr.tax_years SET status = 'closed', closed_by = hr.current_user_id(), closed_at = now()
   WHERE fiscal_year = p_fiscal_year;
END
$$;

-- Tax reports ---------------------------------------------------------------------------

-- Month-wise INCOME_TAX of finalised runs, with the run's taxable earnings and, when
-- saved, the projection used.
CREATE VIEW hr.v_monthly_tax_history WITH (security_invoker = true) AS
SELECT re.employee_id,
       e.employee_no,
       nm.name_en,
       hr.fiscal_year_of(c.period_end) AS fiscal_year,
       r.id                    AS run_id,
       r.run_no,
       c.period_key,
       c.period_end,
       c.pay_date,
       (SELECT coalesce(sum(l2.amount_poisha), 0) FROM hr.pay_run_lines l2
          JOIN hr.pay_components p2 ON p2.id = l2.component_id
         WHERE l2.run_employee_id = re.id AND p2.is_taxable AND p2.component_kind = 'earning')::bigint AS taxable_poisha,
       l.amount_poisha         AS tax_deducted_poisha,
       tc.months_left,
       tc.taxable_income_poisha AS projected_taxable_income_poisha,
       tc.net_tax_poisha        AS projected_net_tax_poisha,
       l.currency_code
  FROM hr.pay_run_employees re
  JOIN hr.pay_runs r        ON r.id = re.run_id AND r.status = 'finalised'
  JOIN hr.pay_calendars c   ON c.id = r.calendar_id
  JOIN hr.pay_run_lines l   ON l.run_employee_id = re.id
  JOIN hr.pay_components pc ON pc.id = l.component_id AND pc.component_code = 'INCOME_TAX'
  JOIN hr.employees e       ON e.id = re.employee_id
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = e.id AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to)
  LEFT JOIN hr.tax_computations tc ON tc.run_id = r.id AND tc.employee_id = re.employee_id;

-- Yearly tax certificate: tax deducted per employee and fiscal year from finalised runs,
-- with the month-wise amounts.
CREATE VIEW hr.v_yearly_tax_certificate WITH (security_invoker = true) AS
SELECT h.employee_id,
       h.employee_no,
       max(h.name_en)                    AS name_en,
       max(d.name_en)                    AS designation,
       max(o.name_en)                    AS office_name,
       max(e.etin_last4)                 AS etin_last4,
       h.fiscal_year,
       hr.fiscal_year_label(h.fiscal_year) AS fiscal_year_label,
       sum(h.taxable_poisha)::bigint      AS total_taxable_poisha,
       sum(h.tax_deducted_poisha)::bigint AS total_tax_deducted_poisha,
       jsonb_agg(jsonb_build_object('period_key', h.period_key, 'pay_date', h.pay_date, 'run_no', h.run_no,
                                    'amount_poisha', h.tax_deducted_poisha)
                 ORDER BY h.period_end, h.run_no) AS monthly_deductions,
       'BDT'::char(3)                    AS currency_code
  FROM hr.v_monthly_tax_history h
  JOIN hr.employees e ON e.id = h.employee_id
  LEFT JOIN hr.designations d ON d.id = e.current_designation_id
  LEFT JOIN hr.offices o      ON o.id = e.current_office_id
 GROUP BY h.employee_id, h.employee_no, h.fiscal_year;

-- Tax assessment: the latest saved projection per employee and fiscal year, with the
-- profile.
CREATE VIEW hr.v_tax_assessment WITH (security_invoker = true) AS
SELECT DISTINCT ON (tc.employee_id, tc.fiscal_year)
       tc.employee_id,
       e.employee_no,
       nm.name_en,
       e.current_office_id     AS office_id,
       o.name_en               AS office_name,
       tc.fiscal_year,
       tc.period_end           AS assessed_at_period_end,
       tc.taxpayer_category,
       tc.area,
       tc.taxable_salary_poisha,
       tc.exemption_poisha,
       tc.other_income_poisha,
       tc.taxable_income_poisha,
       tc.gross_tax_poisha,
       tc.rebate_poisha,
       tc.net_tax_poisha,
       tc.deducted_to_date_poisha,
       tc.monthly_tds_poisha,
       tc.currency_code
  FROM hr.tax_computations tc
  JOIN hr.employees e ON e.id = tc.employee_id
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = e.id AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to)
  LEFT JOIN hr.offices o ON o.id = e.current_office_id
 WHERE tc.run_id IS NOT NULL
 ORDER BY tc.employee_id, tc.fiscal_year, tc.period_end DESC, tc.created_at DESC;

-- Broad sheet: per employee and fiscal year, actual taxable earnings and tax deducted
-- (finalised runs) beside the latest projection.
CREATE VIEW hr.v_tax_broad_sheet WITH (security_invoker = true) AS
SELECT c.employee_id,
       c.employee_no,
       c.name_en,
       c.designation,
       c.office_name,
       c.fiscal_year,
       c.total_taxable_poisha,
       c.total_tax_deducted_poisha,
       a.taxable_income_poisha AS projected_taxable_income_poisha,
       a.net_tax_poisha        AS projected_net_tax_poisha,
       a.net_tax_poisha - c.total_tax_deducted_poisha AS projected_balance_poisha,
       c.currency_code
  FROM hr.v_yearly_tax_certificate c
  LEFT JOIN hr.v_tax_assessment a ON a.employee_id = c.employee_id AND a.fiscal_year = c.fiscal_year;


-- =====================================================================================
-- F. The calculation core, replaced (step 21 text plus the step 22 additions: the
--    LUNCH_RATE variable, working / attended days on the run employee, the INCOME_TAX
--    line with its saved computation, and bonus lines).
-- =====================================================================================

CREATE OR REPLACE FUNCTION hr.pay_run_compute(p_run_id uuid, p_only_codes text[]) RETURNS integer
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
  v_fy     smallint;
  v_lunch  bigint;
  v_tax_id uuid;
  v_tax    hr.tax_computations;
  tr       record;
  bt       record;
BEGIN
  SELECT * INTO v_run FROM hr.pay_runs WHERE id = p_run_id;
  SELECT * INTO v_cal FROM hr.pay_calendars WHERE id = v_run.calendar_id;
  v_month := extract(month FROM v_cal.period_end)::integer;
  v_fy    := hr.fiscal_year_of(v_cal.period_end);
  -- Lunch subsidy rate per attended day (0 when the parameter has no value).
  BEGIN
    v_lunch := coalesce(hr.param('lunch_subsidy_per_day_poisha', v_cal.period_end)::bigint, 0);
  EXCEPTION WHEN OTHERS THEN
    v_lunch := 0;
  END;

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
      'PERIOD_MONTH',    v_month,
      'LUNCH_RATE',      v_lunch);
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
            WHERE (v_codes IS NULL OR code = ANY (v_codes)) AND code <> 'INCOME_TAX'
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

  -- Income tax (step 22): monthly TDS from the projected yearly tax on this month's
  -- taxable earnings; the computation is saved. A year without tax rules gives 0 with a
  -- note and no computation.
  SELECT pc.id INTO v_tax_id FROM hr.pay_components pc WHERE pc.component_code = 'INCOME_TAX';
  IF v_tax_id IS NOT NULL AND EXISTS (SELECT 1 FROM _pc p WHERE p.component_id = v_tax_id)
     AND (v_codes IS NULL OR 'INCOME_TAX' = ANY (v_codes)
          OR EXISTS (SELECT 1 FROM hr.pay_components pc WHERE pc.is_taxable AND pc.component_code = ANY (v_codes))) THEN
    FOR tr IN
      SELECT t.re_id, t.employee_id,
             (SELECT p.version_id FROM _pc p WHERE p.re_id = t.re_id AND p.component_id = v_tax_id) AS version_id,
             coalesce((SELECT sum(j.value::numeric)
                         FROM jsonb_each_text(t.lines) j
                         JOIN hr.pay_components pc ON pc.component_code = j.key
                        WHERE pc.is_taxable AND pc.component_kind = 'earning'), 0)::bigint AS cur
        FROM _pr t
       WHERE EXISTS (SELECT 1 FROM _pc p WHERE p.re_id = t.re_id AND p.component_id = v_tax_id)
    LOOP
      DELETE FROM hr.tax_computations x WHERE x.run_id = p_run_id AND x.employee_id = tr.employee_id;
      BEGIN
        v_tax := hr.tax_compute(tr.employee_id, v_fy, v_cal.period_end, tr.cur);
        INSERT INTO hr.tax_computations (run_id, employee_id, fiscal_year, period_end, months_left, taxpayer_category,
                                         area, taxable_to_date_poisha, current_taxable_poisha, taxable_salary_poisha,
                                         exemption_poisha, other_income_poisha, taxable_income_poisha, gross_tax_poisha,
                                         rebate_poisha, net_tax_poisha, deducted_to_date_poisha, monthly_tds_poisha)
        VALUES (p_run_id, tr.employee_id, v_tax.fiscal_year, v_tax.period_end, v_tax.months_left,
                v_tax.taxpayer_category, v_tax.area, v_tax.taxable_to_date_poisha, v_tax.current_taxable_poisha,
                v_tax.taxable_salary_poisha, v_tax.exemption_poisha, v_tax.other_income_poisha,
                v_tax.taxable_income_poisha, v_tax.gross_tax_poisha, v_tax.rebate_poisha, v_tax.net_tax_poisha,
                v_tax.deducted_to_date_poisha, v_tax.monthly_tds_poisha);
        INSERT INTO _res (re_id, component_id, version_id, amount, note)
        VALUES (tr.re_id, v_tax_id, tr.version_id, v_tax.monthly_tds_poisha,
                format('income tax: yearly %s, deducted %s, %s month(s) left',
                       v_tax.net_tax_poisha, v_tax.deducted_to_date_poisha, v_tax.months_left));
      EXCEPTION WHEN no_data_found THEN
        INSERT INTO _res (re_id, component_id, version_id, amount, note)
        VALUES (tr.re_id, v_tax_id, tr.version_id, 0, SQLERRM);
      END;
    END LOOP;
    UPDATE _pr t SET lines = t.lines || jsonb_build_object('INCOME_TAX', r.amount)
      FROM _res r WHERE r.re_id = t.re_id AND r.component_id = v_tax_id;
  END IF;

  -- System lines (full calculation only) -----------------------------------------------
  IF v_full THEN
    -- Bonuses (step 22): for each bonus type named in the run's component_codes, a line
    -- per employee: a multiple of basic when the whole months of service reach the
    -- minimum and (for once-a-year types) nothing was paid in the fiscal year of the pay
    -- date; or the run's input amounts.
    FOR bt IN SELECT b.*, pc.id AS component_id
                FROM hr.bonus_types b JOIN hr.pay_components pc ON pc.component_code = b.component_code
               WHERE b.is_active AND v_run.component_codes IS NOT NULL AND b.component_code = ANY (v_run.component_codes)
    LOOP
      INSERT INTO _res (re_id, component_id, version_id, amount, note)
      SELECT t.re_id, bt.component_id, NULL,
             CASE WHEN bt.amount_basis = 'input' THEN x.input_amt
                  WHEN x.months < bt.min_service_months OR x.paid_before THEN 0
                  ELSE hr.half_up_div(t.basic_poisha::numeric * bt.basic_multiple_bps, 10000) END,
             CASE WHEN bt.amount_basis = 'input' THEN 'bonus input'
                  WHEN x.months < bt.min_service_months
                    THEN format('service %s month(s), under %s', x.months, bt.min_service_months)
                  WHEN x.paid_before
                    THEN 'already paid in fiscal year ' || hr.fiscal_year_label(hr.fiscal_year_of(v_cal.pay_date))
                  ELSE format('%s bps of basic', bt.basic_multiple_bps) END
        FROM _pr t
       CROSS JOIN LATERAL (
         SELECT (extract(year FROM age(v_cal.period_end, t.joining_date)) * 12
                 + extract(month FROM age(v_cal.period_end, t.joining_date)))::integer AS months,
                bt.once_per_fiscal_year AND EXISTS (
                  SELECT 1 FROM hr.pay_run_lines l2
                    JOIN hr.pay_run_employees re2 ON re2.id = l2.run_employee_id
                    JOIN hr.pay_runs r2 ON r2.id = re2.run_id AND r2.status = 'finalised' AND r2.id <> p_run_id
                    JOIN hr.pay_calendars c2 ON c2.id = r2.calendar_id
                   WHERE re2.employee_id = t.employee_id AND l2.component_id = bt.component_id
                     AND l2.amount_poisha > 0
                     AND hr.fiscal_year_of(c2.pay_date) = hr.fiscal_year_of(v_cal.pay_date)) AS paid_before,
                coalesce((SELECT sum(i.amount_poisha) FROM hr.pay_run_inputs i
                           WHERE i.run_id = p_run_id AND i.employee_id = t.employee_id
                             AND i.component_id = bt.component_id), 0)::bigint AS input_amt) x;
    END LOOP;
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
                                      paid_days_x100, days_in_period, bank_last4, working_days, attended_days)
    SELECT t.re_id, p_run_id, t.employee_id, t.office_id, t.designation_id, t.grade_no, t.basic_poisha,
           t.paid_x100, t.days_in_period, t.bank_last4, t.working_days, t.attended_days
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

-- =====================================================================================
-- G. Row-level security
-- =====================================================================================

ALTER TABLE hr.ta_da_rates            ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.ta_da_rates FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.ta_bills               ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.ta_bills FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.ta_bill_lines          ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.ta_bill_lines FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.bonus_types            ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.bonus_types FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.tax_years              ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.tax_years FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.tax_slabs              ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.tax_slabs FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.tax_rules              ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.tax_rules FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_tax_profiles  ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_tax_profiles FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.tax_computations       ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.tax_computations FORCE ROW LEVEL SECURITY;

CREATE POLICY owner_all ON hr.ta_da_rates           FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.ta_bills              FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.ta_bill_lines         FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.bonus_types           FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.tax_years             FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.tax_slabs             FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.tax_rules             FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.employee_tax_profiles FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.tax_computations      FOR ALL TO rakub_owner USING (true) WITH CHECK (true);

-- DA rates: read by salary_allowances viewers and every employee; edit to write.
CREATE POLICY ta_da_rates_select ON hr.ta_da_rates FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('salary_allowances', 'view')) OR (SELECT hr.current_employee_id()) IS NOT NULL);
CREATE POLICY ta_da_rates_insert ON hr.ta_da_rates FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('salary_allowances', 'edit')));
CREATE POLICY ta_da_rates_update ON hr.ta_da_rates FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('salary_allowances', 'edit')))
  WITH CHECK ((SELECT hr.has_permission('salary_allowances', 'edit')));

-- Bills: the employee's own, or salary_allowances with the bill's office in scope (the
-- trigger decides which step each user may take).
CREATE POLICY ta_bills_select ON hr.ta_bills FOR SELECT TO rakub_app, rakub_report
  USING (employee_id = (SELECT hr.current_employee_id())
         OR ((SELECT hr.has_permission('salary_allowances', 'view'))
             AND ((SELECT hr.has_all_offices()) OR office_id = ANY ((SELECT hr.visible_office_ids())::uuid[]))));
CREATE POLICY ta_bills_insert ON hr.ta_bills FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (employee_id = (SELECT hr.current_employee_id())
              OR ((SELECT hr.has_permission('salary_allowances', 'create'))
                  AND ((SELECT hr.has_all_offices()) OR office_id = ANY ((SELECT hr.visible_office_ids())::uuid[]))));
CREATE POLICY ta_bills_update ON hr.ta_bills FOR UPDATE TO rakub_app, rakub_report
  USING (employee_id = (SELECT hr.current_employee_id())
         OR (((SELECT hr.has_permission('salary_allowances', 'create'))
              OR (SELECT hr.has_permission('salary_allowances', 'edit'))
              OR (SELECT hr.has_permission('salary_allowances', 'approve')))
             AND ((SELECT hr.has_all_offices()) OR office_id = ANY ((SELECT hr.visible_office_ids())::uuid[]))))
  WITH CHECK (employee_id = (SELECT hr.current_employee_id())
              OR (((SELECT hr.has_permission('salary_allowances', 'create'))
                   OR (SELECT hr.has_permission('salary_allowances', 'edit'))
                   OR (SELECT hr.has_permission('salary_allowances', 'approve')))
                  AND ((SELECT hr.has_all_offices()) OR office_id = ANY ((SELECT hr.visible_office_ids())::uuid[]))));

-- Lines follow their bill.
CREATE POLICY ta_bill_lines_select ON hr.ta_bill_lines FOR SELECT TO rakub_app, rakub_report
  USING (bill_id IN (SELECT b.id FROM hr.ta_bills b));
CREATE POLICY ta_bill_lines_insert ON hr.ta_bill_lines FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (bill_id IN (SELECT b.id FROM hr.ta_bills b));
CREATE POLICY ta_bill_lines_update ON hr.ta_bill_lines FOR UPDATE TO rakub_app, rakub_report
  USING (bill_id IN (SELECT b.id FROM hr.ta_bills b))
  WITH CHECK (bill_id IN (SELECT b.id FROM hr.ta_bills b));

-- Bonus types: payroll or salary viewers; salary_allowances edit to write.
CREATE POLICY bonus_types_select ON hr.bonus_types FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('salary_allowances', 'view')) OR (SELECT hr.has_permission('payroll_runs', 'view')));
CREATE POLICY bonus_types_insert ON hr.bonus_types FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('salary_allowances', 'edit')));
CREATE POLICY bonus_types_update ON hr.bonus_types FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('salary_allowances', 'edit')))
  WITH CHECK ((SELECT hr.has_permission('salary_allowances', 'edit')));

-- Tax tables: read by income_tax or payroll viewers and every employee; approve on
-- income_tax to write (the triggers also check).
CREATE POLICY tax_years_select ON hr.tax_years FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('income_tax', 'view')) OR (SELECT hr.has_permission('payroll_runs', 'view'))
         OR (SELECT hr.current_employee_id()) IS NOT NULL);
CREATE POLICY tax_years_insert ON hr.tax_years FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('income_tax', 'approve')));
CREATE POLICY tax_years_update ON hr.tax_years FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('income_tax', 'approve')))
  WITH CHECK ((SELECT hr.has_permission('income_tax', 'approve')));

CREATE POLICY tax_slabs_select ON hr.tax_slabs FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('income_tax', 'view')) OR (SELECT hr.has_permission('payroll_runs', 'view'))
         OR (SELECT hr.current_employee_id()) IS NOT NULL);
CREATE POLICY tax_slabs_insert ON hr.tax_slabs FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('income_tax', 'approve')));
CREATE POLICY tax_slabs_update ON hr.tax_slabs FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('income_tax', 'approve')))
  WITH CHECK ((SELECT hr.has_permission('income_tax', 'approve')));

CREATE POLICY tax_rules_select ON hr.tax_rules FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('income_tax', 'view')) OR (SELECT hr.has_permission('payroll_runs', 'view'))
         OR (SELECT hr.current_employee_id()) IS NOT NULL);
CREATE POLICY tax_rules_insert ON hr.tax_rules FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('income_tax', 'approve')));
CREATE POLICY tax_rules_update ON hr.tax_rules FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('income_tax', 'approve')))
  WITH CHECK ((SELECT hr.has_permission('income_tax', 'approve')));

-- Profiles: the employee's own, or income_tax with the employee visible.
CREATE POLICY employee_tax_profiles_select ON hr.employee_tax_profiles FOR SELECT TO rakub_app, rakub_report
  USING (employee_id = (SELECT hr.current_employee_id())
         OR ((SELECT hr.has_permission('income_tax', 'view')) AND employee_id IN (SELECT e.id FROM hr.employees e)));
CREATE POLICY employee_tax_profiles_insert ON hr.employee_tax_profiles FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (employee_id = (SELECT hr.current_employee_id())
              OR (((SELECT hr.has_permission('income_tax', 'create')) OR (SELECT hr.has_permission('income_tax', 'edit')))
                  AND employee_id IN (SELECT e.id FROM hr.employees e)));
CREATE POLICY employee_tax_profiles_update ON hr.employee_tax_profiles FOR UPDATE TO rakub_app, rakub_report
  USING (employee_id = (SELECT hr.current_employee_id())
         OR ((SELECT hr.has_permission('income_tax', 'edit')) AND employee_id IN (SELECT e.id FROM hr.employees e)))
  WITH CHECK (employee_id = (SELECT hr.current_employee_id())
              OR ((SELECT hr.has_permission('income_tax', 'edit')) AND employee_id IN (SELECT e.id FROM hr.employees e)));

-- Computations: read only (written by the calculation).
CREATE POLICY tax_computations_select ON hr.tax_computations FOR SELECT TO rakub_app, rakub_report
  USING (employee_id = (SELECT hr.current_employee_id())
         OR (((SELECT hr.has_permission('income_tax', 'view')) OR (SELECT hr.has_permission('payroll_runs', 'view')))
             AND employee_id IN (SELECT e.id FROM hr.employees e)));

-- =====================================================================================
-- Grants
-- =====================================================================================

REVOKE INSERT, UPDATE ON hr.tax_computations FROM rakub_app;
REVOKE INSERT, UPDATE ON hr.v_salary_statement, hr.v_lunch_subsidy, hr.v_travelling_bill_report, hr.v_bonus_list,
                         hr.v_lfa_list, hr.v_monthly_tax_history, hr.v_yearly_tax_certificate, hr.v_tax_assessment,
                         hr.v_tax_broad_sheet FROM rakub_app;
GRANT SELECT ON hr.v_salary_statement, hr.v_lunch_subsidy, hr.v_travelling_bill_report, hr.v_bonus_list,
                hr.v_lfa_list, hr.v_monthly_tax_history, hr.v_yearly_tax_certificate, hr.v_tax_assessment,
                hr.v_tax_broad_sheet TO rakub_app, rakub_report;

GRANT EXECUTE ON FUNCTION hr.half_up_div(numeric, numeric)                              TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.salary_statement_with_accounts(uuid)                       TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.grade_on(uuid, date)                                       TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.ta_da_rate_for(uuid, date)                                 TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.office_on(uuid, date)                                      TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.ta_bill_refresh_total(uuid)                                TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.create_bonus_run(uuid, text, text, date, uuid)             TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.tax_on_income(smallint, text, bigint)                      TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.tax_year_figures(smallint, text, text, bigint, bigint, bigint) TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.compute_annual_tax(uuid, smallint, date, bigint)           TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.close_tax_year(smallint)                                   TO rakub_app;

SELECT hr.assert_rls_conventions();

COMMIT;
