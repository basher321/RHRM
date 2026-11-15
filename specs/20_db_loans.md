# 20 - Employee loans (M21; source spec item 20 a-e, reports m and s)

Purpose
Record employee loans - house building, motorcycle, computer and others - from
application (with ceiling) to sanction, disbursement, monthly interest, repayment
and closure, with the loan accounting ledger and balance statement the specification
asks for, and link outstanding loans to retirement settlement.

Scope
Exactly these files:
1. db/migrations/020_loans.sql - everything in Contract; ends with
   SELECT hr.assert_rls_conventions().
2. db/seed/020_loans.sql - the 4 loan types (provisional figures) and number sequences
   loan_application_no (prefix 'LAP-', pad 6) and loan_no (prefix 'LN-', pad 6).
   Safe to run twice.
3. db/seed/sample/120_sample_loans.sql - SAMPLE applications, sanctioned and disbursed
   loans with some repayments and interest, one closed loan. Safe to run twice.
4. db/tests/t171..t178 - one file per acceptance criterion.
No guarantor, collateral, write-off or rescheduling (not in the source specification).
Payroll deduction of installments is step 21.

Contract
All tables: uuid id PK, created_at, updated_at where rows change, standard triggers,
default privileges (no DELETE), RLS per CLAUDE.md. Resource: loans. Money in poisha,
rates in bps, integer arithmetic, rounding half up to whole poisha unless stated.

A. Loan types (spec 20) - master; readable by all signed-in roles; writes need loans 'edit'
  hr.loan_types: loan_type_code TEXT UNIQUE, name_en TEXT NOT NULL, name_bn TEXT NULL,
  default_interest_bps INTEGER NOT NULL CHECK (BETWEEN 0 AND 5000),
  ceiling_poisha BIGINT NOT NULL CHECK (> 0),
  ceiling_basic_months SMALLINT NULL CHECK (> 0),
  max_installments SMALLINT NOT NULL CHECK (> 0),
  requires_confirmation BOOLEAN NOT NULL DEFAULT true,
  is_provisional BOOLEAN NOT NULL DEFAULT true, is_active, sort_order.
  Seed (all provisional): house_building (ceiling Tk 20,00,000, 120 installments,
  interest 500 bps), motorcycle (Tk 2,00,000, 60, 500 bps), computer (Tk 1,00,000,
  36, 500 bps), other (Tk 1,00,000, 36, 500 bps); ceiling_basic_months NULL.
  hr.loan_ceiling(p_employee_id uuid, p_loan_type_id uuid, p_as_of DATE) RETURNS BIGINT
  = ceiling_poisha, or least(ceiling_poisha, basic x ceiling_basic_months) when set
  (basic from hr.pay_on).

B. Applications (spec 20.a)
  hr.loan_applications: application_no TEXT UNIQUE NOT NULL (from sequence when empty),
  employee_id NOT NULL, loan_type_id NOT NULL, applied_on DATE NOT NULL,
  designation_id, office_id, date_of_birth, confirmation_date, retirement_date,
  basic_poisha, ceiling_poisha (all snapshot columns NOT NULL except
  confirmation_date, set by trigger on insert from the employee record, hr.pay_on and
  hr.loan_ceiling),
  requested_amount_poisha BIGINT NOT NULL CHECK (> 0),
  requested_installments SMALLINT NOT NULL CHECK (> 0),
  others_text TEXT NULL (spec "Others"),
  status TEXT NOT NULL DEFAULT 'submitted' CHECK (status IN ('submitted','sanctioned',
     'rejected','withdrawn')),
  submitted_by uuid NOT NULL DEFAULT hr.current_user_id(), decided_by uuid NULL,
  decided_at timestamptz NULL, reject_reason TEXT NULL.
  Rules: employee status kind 'active'; when the type requires_confirmation,
  confirmation_date must be set and <= applied_on; requested_amount <= ceiling;
  requested_installments <= max_installments; at most one application or loan of the
  same type per employee that is not rejected, withdrawn or closed.
  An employee may submit and withdraw their own application. rejected needs reason.

C. Sanction (spec 20.b)
  hr.loans: loan_no TEXT UNIQUE NOT NULL (from sequence when empty),
  application_id NOT NULL UNIQUE, employee_id NOT NULL, loan_type_id NOT NULL,
  sanction_date DATE NOT NULL, sanctioned_amount_poisha BIGINT NOT NULL CHECK (> 0),
  interest_bps INTEGER NOT NULL CHECK (BETWEEN 0 AND 5000),
  installments SMALLINT NOT NULL CHECK (> 0),
  installment_poisha BIGINT NOT NULL (trigger: ceil(sanctioned / installments)),
  first_installment_month DATE NOT NULL CHECK (extract(day FROM first_installment_month) = 1),
  last_installment_month DATE NOT NULL (trigger: first + installments - 1 months),
  others_text TEXT NULL (spec "others"), letter_document_id uuid NULL,
  disbursed_on DATE NULL,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','sanctioned',
     'disbursed','closed','cancelled')),
  created_by uuid NOT NULL DEFAULT hr.current_user_id(), sanctioned_by uuid NULL,
  sanctioned_at timestamptz NULL.
  Rules: sanctioned_amount <= the application's ceiling and requested amount;
  installments <= the type's max_installments; last_installment_month must be before
  the month of the employee's retirement_date; interest_bps defaults to the type's rate.
  Transitions: draft->sanctioned (loans 'approve', not created_by; the application
  becomes 'sanctioned'), draft->cancelled, sanctioned->disbursed (disbursed_on
  required, writes a 'disbursement' debit), sanctioned->cancelled,
  disbursed->closed (system, when the balance reaches 0). closed and cancelled never change.

D. Loan ledger (spec 20.c)
  hr.loan_ledger: loan_id NOT NULL, entry_date DATE NOT NULL, details TEXT NOT NULL,
  entry_kind TEXT NOT NULL CHECK (entry_kind IN ('disbursement','interest','repayment',
     'adjustment','final_settlement')),
  entry_side TEXT NOT NULL CHECK (entry_side IN ('debit','credit')),
  amount_poisha BIGINT NOT NULL CHECK (> 0), interest_bps INTEGER NOT NULL,
  period_key TEXT NULL ('YYYY-MM' for interest), source TEXT NULL CHECK (source IN
  ('payroll','cash','bank','final_settlement','system')), reference TEXT NULL,
  remarks TEXT NULL, created_by uuid NOT NULL DEFAULT hr.current_user_id().
  UNIQUE (loan_id, entry_kind, period_key) WHERE period_key IS NOT NULL.
  Append-only (UPDATE rejected). Debits: disbursement, interest. Credits: repayment,
  final_settlement. 'adjustment' needs loans 'approve' and remarks. A credit may never
  take the balance below 0. Entries only for loans in status disbursed.
  hr.loan_balance(p_loan_id uuid, p_as_of DATE DEFAULT current_date) RETURNS BIGINT
  (debits - credits).
  hr.post_loan_interest(p_month DATE) RETURNS INTEGER - p_month is the 1st of an ended
  month; for every disbursed loan with balance > 0 on the 1st of that month: interest
  = round_half_up(balance x interest_bps / 120000), entry dated the last day of the
  month, period_key 'YYYY-MM', details 'Interest for <Mon YYYY>'. Idempotent. Needs
  loans 'edit'.
  hr.record_loan_repayment(p_loan_id uuid, p_date DATE, p_amount_poisha BIGINT,
  p_source TEXT, p_reference TEXT) RETURNS uuid - a 'repayment' credit; closes the loan
  when the balance becomes 0. Needs loans 'edit'.

E. Retirement link (spec report s; promised in step 19)
  CREATE OR REPLACE hr.propose_retirement_case so that, in addition to the existing
  lines, each loan of the employee in status disbursed with a balance > 0 on service_to
  adds a deduction line of kind 'loan' (reference = loan_no). Nothing else changes.
  When a retirement case moves to 'gratuity_paid', each 'loan' deduction line records a
  'final_settlement' credit of that amount on gratuity_paid_on (source
  'final_settlement'), which closes the loan when it reaches 0.

F. Views (security_invoker) (spec 20.c, 20.d, reports m and s)
  hr.v_loan_statement: per ledger row - loan_no, employee name, designation, office,
  date, details, rate of interest (as % text), debit, credit, running balance, remarks.
  hr.v_loan_balance_statement: per loan - loan_no, employee, type, sanctioned amount,
  disbursed_on, installments paid (repayment count) and remaining, principal
  recovered, interest charged, outstanding, last_installment_month, status.
  hr.v_loan_sanction_letter: name, designation, branch/office, sanction date, amount,
  installment, rate of interest, others - one row per sanctioned loan.
  CREATE OR REPLACE hr.v_retired_liabilities: keep all existing rows and columns and
  add rows for loans of employees with status kind 'prl' or 'separated' that have a
  balance > 0 (source 'loan', reference loan_no, outstanding = balance). Add a
  column source TEXT ('audit' for the existing rows).

G. Access
  Applications, loans, ledger: SELECT when (loans 'view' and can_see_employee) or own
  rows. Writes per the rules above.

Functional rules
- Every loan amount comes from the ledger; the ledger is append-only.
- Sanction is always by a second person.
- A loan never runs past the employee's retirement date.
- Interest posting is repeatable without duplicates.
- Nothing is deleted.

Edge cases
- An unconfirmed employee applying for a type that requires confirmation -> rejected.
- Requested amount above the ceiling -> rejected.
- A second open motorcycle loan -> rejected.
- Installments ending in or after the retirement month -> rejected.
- The creator sanctioning their own loan -> rejected.
- Balance Tk 1,20,000 at 1000 bps -> interest 100000 poisha for the month; a second run
  for the same month adds nothing.
- A repayment larger than the balance -> rejected.
- Ledger UPDATE -> rejected.

Non-functional rules
- hr.post_loan_interest for 5,000 loans in under 3 s.

Acceptance criteria (run as rakub_app; tests build their own data inside
BEGIN ... ROLLBACK; app.user_id switches between maker and checker)
t171_ceiling        loan_ceiling returns the type ceiling, or least(ceiling, basic x
                    months) when months are set; an unconfirmed employee cannot apply.
t172_application    Snapshot fields (designation, office, DOB, confirmation, retirement,
                    basic, ceiling) are filled; above ceiling fails; a second open
                    application of the same type fails; the employee can withdraw own.
t173_sanction       The maker cannot sanction; a checker can; installment_poisha =
                    ceil(amount / installments); installments past retirement fail.
t174_ledger         Disbursement writes a debit; v_loan_statement shows a running
                    balance and rate; UPDATE on the ledger fails.
t175_interest       The Tk 1,20,000 example gives 100000; a second run for the month adds
                    nothing; a month not yet ended is rejected.
t176_repayment      Repayments lower the balance; an overpayment fails; reaching 0
                    closes the loan; v_loan_balance_statement shows installments paid.
t177_retirement     An open loan becomes a 'loan' deduction in a new retirement case and
                    appears in v_retired_liabilities with source 'loan'; marking the case
                    gratuity_paid closes the loan.
t178_access         A self-service user sees own loans only and can apply; a zone user
                    sees the zone's loans only.
Each test prints 'OK tNN_name' when it passes and raises an error naming the test
when it fails.

Assumptions
- Steps 01-19 are applied and tests t01-t170 pass.
- Loan-type ceilings, rates and installment limits are provisional until RAKUB
  confirms; all are loan-type data.
- Monthly installment deduction through payroll is added in step 21.
