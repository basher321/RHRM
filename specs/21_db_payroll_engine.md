# 21 - Payroll engine (source spec item 24 a-m and receivables / payables)

Purpose
A rule-based payroll engine: payrolls for officers and staff, pay entities, pay
components with dated versions and safe formulas, pay groups linked by eligibility,
pay cycles, calendars and runs with reset and re-run before final, payslips, and the
receivables and payables lists; finalising a run posts PF, loan, welfare, medical and
reward effects promised by earlier steps.

Scope
Exactly these files:
1. db/migrations/021_payroll_engine.sql - everything in Contract; ends with
   SELECT hr.assert_rls_conventions().
2. db/seed/021_payroll.sql - payrolls 'officers' and 'staff', cycle 'monthly' (normal),
   'off_cycle' and 'bonus', and the starter components and groups listed in Seed.
   All amounts and formulas provisional. Safe to run twice.
3. db/seed/sample/121_sample_payroll.sql - SAMPLE calendars for the last 3 months, an
   employee bank account for each sample employee, and one finalised officers run and
   one finalised staff run. Safe to run twice.
4. db/tests/t179..t190 - one file per acceptance criterion.
No salary statement, lunch subsidy, TA bill, bonuses or income tax rules (step 22).

Contract
All tables: uuid id PK, created_at, updated_at where rows change, standard triggers
(no audit trigger on hr.pay_run_lines - high volume; runs are audited instead),
default privileges (no DELETE), RLS per CLAUDE.md. Resource: payroll_runs. Money in
poisha BIGINT; rates bps; formulas evaluate in NUMERIC and each result is rounded
to whole poisha by the component's rounding rule - never float.

A. Payrolls and pay entities (24.a, 24.h, 24.k)
  hr.payrolls: payroll_code TEXT UNIQUE, name_en TEXT NOT NULL,
  staff_categories TEXT[] NOT NULL (subset of executive, officer, staff),
  class_codes TEXT[] NULL (NULL = all classes), is_active, sort_order.
  Seed: officers (executive, officer), staff (staff).
  hr.payroll_for(p_employee_id uuid, p_date DATE) RETURNS uuid - the one active payroll
  whose staff_categories contains the employee's designation category (and class when
  set); error 'employee matches N payrolls' when not exactly one.
  hr.pay_entities: entity_code TEXT UNIQUE, name_en TEXT NOT NULL,
  entity_kind TEXT NOT NULL CHECK (entity_kind IN ('disbursing_office','cost_centre','bank')),
  office_id uuid NULL, is_active.
  hr.employee_pay_entities: employee_id, pay_entity_id, effective_from, effective_to;
  EXCLUDE overlap per employee and entity_kind (store entity_kind on the row).
  hr.employee_bank_accounts: employee_id NOT NULL, bank_name TEXT NOT NULL,
  branch_name TEXT NULL, account_no_enc BYTEA NOT NULL, account_last4 CHAR(4) NOT NULL,
  routing_no TEXT NULL, effective_from, effective_to; EXCLUDE overlap per employee.
  hr.set_bank_account(p_employee_id, p_bank, p_branch, p_account_no, p_routing,
  p_from DATE) encrypts like hr.set_employee_secret (app.enc_key required).

B. Pay components (24.c-f, 24.j, 24.m)
  hr.pay_components: component_code TEXT UNIQUE NOT NULL CHECK (component_code ~ '^[A-Z][A-Z0-9_]{1,29}$'),
  name_en TEXT NOT NULL, name_bn TEXT NULL,
  component_kind TEXT NOT NULL CHECK (component_kind IN ('earning','deduction','employer','info')),
  is_taxable BOOLEAN NOT NULL DEFAULT false, payslip_order SMALLINT NOT NULL DEFAULT 100,
  is_active BOOLEAN NOT NULL DEFAULT true  -- 'delete' = deactivate
  hr.pay_component_versions: component_id NOT NULL, effective_from, effective_to
  (EXCLUDE overlap per component),
  calc_type TEXT NOT NULL CHECK (calc_type IN ('fixed','percent_of','formula','input')),
  fixed_poisha BIGINT NULL, rate_bps INTEGER NULL, base_component_code TEXT NULL,
  formula TEXT NULL, processing_order SMALLINT NOT NULL,
  frequency TEXT NOT NULL DEFAULT 'monthly' CHECK (frequency IN ('monthly','quarterly',
     'half_yearly','yearly','one_time')), pay_months SMALLINT[] NULL (for non-monthly),
  rounding_mode TEXT NOT NULL DEFAULT 'half_up' CHECK (rounding_mode IN ('half_up','up','down')),
  rounding_step_poisha BIGINT NOT NULL DEFAULT 1 CHECK (> 0)  -- 100 = whole taka
  proration TEXT NOT NULL DEFAULT 'paid_days' CHECK (proration IN ('none','calendar_days','paid_days')),
  override_level TEXT NOT NULL DEFAULT 'none' CHECK (override_level IN ('none','group','employee')),
  min_poisha BIGINT NULL, max_poisha BIGINT NULL.
  CHECKs by calc_type: fixed -> fixed_poisha; percent_of -> rate_bps and
  base_component_code; formula -> formula; input -> none of them (amount comes from
  hr.pay_run_inputs).
  Saving a version validates its formula (C) and rebuilds hr.pay_component_dependencies
  (component_id, depends_on_code); a dependency cycle or a dependency whose
  processing_order is not lower is rejected.

C. Formula language (24.c, 24.e, 24.m)
  hr.formula_variables (seeded, read-only for rakub_app): variable_code, description.
  Seed: BASIC, PERSONAL_PAY, GRADE_NO, DAYS_IN_PERIOD, PAID_DAYS, LWP_DAYS,
  HALF_PAY_DAYS, WORKING_DAYS, ATTENDED_DAYS, SUBSISTENCE_BPS, IS_SUSPENDED,
  PF_RATE_BPS, SERVICE_YEARS, AGE_YEARS, IS_FEMALE, OFFICE_LEVEL_HO (1/0),
  PERIOD_MONTH.
  hr.validate_formula(p_formula TEXT) RETURNS TEXT[] (referenced identifiers) - a
  tokenizer that allows only: integer and decimal literals, + - * / ( ) , < <= > >= =
  <>, AND, OR, NOT, the functions MIN, MAX, ROUND, FLOOR, CEIL, IF, and identifiers that
  are seeded variables or active component codes. Anything else (quotes, ;, --, other
  words) raises 'invalid formula: <token>'. Parentheses must balance.
  hr.eval_formula(p_formula TEXT, p_values jsonb) RETURNS NUMERIC - validates, maps
  MIN->LEAST, MAX->GREATEST, IF(c,a,b)->CASE WHEN c THEN a ELSE b END,
  ROUND/FLOOR/CEIL(x, step) -> hr.round_to(x, step, mode), substitutes each identifier
  with its numeric value as a literal, and evaluates with EXECUTE. Division by zero
  gives a clear error naming the formula. Values are in poisha for money and plain
  numbers otherwise.

D. Pay groups and assignments (24.g, 24.m override levels)
  hr.pay_groups: group_code TEXT UNIQUE, name_en, payroll_id NOT NULL, is_active.
  hr.pay_group_rules (eligibility; all set conditions must match):
  group_id NOT NULL, grade_from SMALLINT NULL, grade_to SMALLINT NULL,
  class_codes TEXT[] NULL, office_levels TEXT[] NULL, gender TEXT NULL,
  designation_codes TEXT[] NULL, effective_from, effective_to.
  hr.pay_group_components: group_id, component_id, override_fixed_poisha BIGINT NULL,
  override_rate_bps INTEGER NULL (allowed only when the version's override_level is
  'group' or 'employee'), UNIQUE (group_id, component_id).
  hr.employee_pay_components: employee_id, component_id, override_fixed_poisha NULL,
  override_rate_bps NULL, effective_from, effective_to, reason TEXT NOT NULL;
  EXCLUDE overlap per employee and component; allowed only when override_level is
  'employee' or the component is not in any of the employee's groups (an addition).
  hr.employee_components_on(p_employee_id uuid, p_date DATE) RETURNS TABLE
  (component_id, source, override_fixed_poisha, override_rate_bps) - group components
  of every eligible group of the employee's payroll plus individual rows; employee
  override wins over group override.

E. Cycles, calendars and runs (24.a, 24.b, 24.i, 24.k, 24.l)
  hr.pay_cycles: cycle_code TEXT UNIQUE, cycle_kind TEXT NOT NULL CHECK (cycle_kind IN
  ('normal','off_cycle','bonus')), name_en, is_active.
  hr.pay_calendars: cycle_id NOT NULL, period_key TEXT NOT NULL (e.g. '2026-11',
  'EIDF-2026'), period_start DATE NOT NULL, period_end DATE NOT NULL, pay_date DATE NOT NULL,
  is_closed BOOLEAN NOT NULL DEFAULT false, UNIQUE (cycle_id, period_key);
  normal-cycle periods of the same cycle never overlap.
  hr.pay_runs: run_no TEXT UNIQUE (sequence 'pay_run_no', prefix 'PR-', pad 6),
  payroll_id NOT NULL, calendar_id NOT NULL, office_scope_id uuid NULL (NULL = all
  offices; decentralised runs use an office subtree), component_codes TEXT[] NULL
  (off-cycle/bonus runs: only these components),
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','calculated',
     'approved','finalised','cancelled')), attempt_no SMALLINT NOT NULL DEFAULT 0,
  created_by, calculated_at, approved_by, approved_at, finalised_by, finalised_at.
  At most one non-cancelled run per (payroll, calendar, office scope); scopes of runs for
  the same payroll and calendar must not overlap (an employee is never in two runs).
  Transitions: draft->calculated (hr.calculate_pay_run), calculated->draft
  (hr.reset_pay_run: deletes the run's result rows - the one DELETE rakub_owner
  functions may do, on result tables only - attempt_no + 1), calculated->approved
  (payroll_runs 'approve', not created_by), approved->draft (reset, approve again
  later), approved->finalised ('approve', not created_by; locks results and posts H),
  draft->cancelled. finalised never changes.
  hr.pay_run_inputs: run_id, employee_id, component_id, amount_poisha BIGINT NOT NULL
  (values for 'input' components, e.g. arrears), UNIQUE (run_id, employee_id, component_id);
  editable only while the run is draft or calculated.

F. Calculation and results
  hr.pay_run_employees: run_id, employee_id, office_id, designation_id, grade_no,
  basic_poisha, paid_days_x100, days_in_period, held BOOLEAN, hold_reason TEXT NULL,
  gross_poisha, deductions_poisha, net_poisha, employer_poisha, bank_last4 CHAR(4) NULL,
  UNIQUE (run_id, employee_id).
  hr.pay_run_lines: run_employee_id, component_id, component_version_id,
  amount_poisha BIGINT NOT NULL CHECK (>= 0), calc_note TEXT NULL, source_ref TEXT NULL,
  UNIQUE (run_employee_id, component_id).
  hr.calculate_pay_run(p_run_id uuid) RETURNS INTEGER - needs payroll_runs 'edit';
  for each employee whose payroll_for(period_end) = the run's payroll, office in scope,
  with a posting and an issued pay fixation in the period and status kind active,
  suspended or prl at any time in the period:
   - variables: BASIC from hr.pay_on(period_end) (for PRL: basic at prl start);
     DAYS_IN_PERIOD; PAID_DAYS = days in service in the period minus LWP_DAYS minus
     half of HALF_PAY_DAYS (from hr.v_monthly_unpaid_leave), x100 internally;
     SUBSISTENCE_BPS / IS_SUSPENDED from an issued suspension in the period;
     ATTENDED_DAYS and WORKING_DAYS from hr.v_monthly_attendance; PF_RATE_BPS from
     hr.pf_contribution_rates (0 after PRL start); others as named.
   - components from hr.employee_components_on, filtered by frequency/pay_months and,
     for off-cycle/bonus runs, by component_codes; calculated in processing_order;
     each result: version calc_type (with overrides), proration ('calendar_days' or
     'paid_days' scales by days / DAYS_IN_PERIOD), min/max clamp, then rounding.
     Suspended employees: earnings that reference BASIC are computed on
     BASIC x SUBSISTENCE_BPS / 10000.
   - system lines added after components: LOAN_<type> installments for disbursed loans
     (installment, or the balance if smaller); PF_ADV_REC for open refundable PF advances;
     RECV_<kind> receivable installments (G); PAYB_<kind> payables marked pay_via
     'payroll' (G); MEDICAL_CLAIM for approved claims with paid_via 'payroll';
     REWARD for issued rewards with an amount not yet paid. These system component
     codes are seeded as components with calc_type 'input' and kind earning/deduction.
   - net = gross - deductions; if net < 0 the employee is held with reason
     'negative net'; employees with no current bank account are held with reason
     'no bank account'.
  Returns employees processed; sets status calculated and calculated_at.
  hr.recalculate_components(p_run_id uuid, p_component_codes TEXT[]) RETURNS INTEGER -
  only for draft or calculated runs; recomputes the given components and every
  component that depends on them (transitively, via hr.pay_component_dependencies) for
  all employees of the run, leaving all other lines untouched; then updates totals.

G. Receivables and payables (24, last line)
  hr.employee_receivables: employee_id, receivable_kind TEXT NOT NULL CHECK
  (receivable_kind IN ('advance_salary','advance_ta','advance_misc',
   'audit_objection_claim','disciplinary_claim','income_tax_claim')),
  amount_poisha BIGINT NOT NULL CHECK (> 0), recovered_poisha BIGINT NOT NULL DEFAULT 0,
  installment_poisha BIGINT NOT NULL CHECK (> 0), start_month DATE NOT NULL,
  source_ref TEXT NULL (e.g. observation or charge sheet id), reason TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','approved','recovered','cancelled')),
  created_by, approved_by, approved_at. recovered <= amount; 'recovered' set by system.
  hr.employee_payables: employee_id, payable_kind TEXT NOT NULL CHECK (payable_kind IN
  ('salary','ta_bill','misc','audit_objection_disposal','income_tax')),
  amount_poisha BIGINT NOT NULL CHECK (> 0), pay_via TEXT NOT NULL CHECK (pay_via IN ('payroll','bank','cash')),
  source_ref TEXT NULL, reason TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','approved','paid','cancelled')),
  created_by, approved_by, approved_at, paid_on DATE NULL, paid_run_id uuid NULL.
  Approval (payroll_runs 'approve', not created_by) for both.

H. Finalisation postings (promised by earlier steps)
  On approved->finalised, in one transaction, for non-held employees:
   - PF: PF_EMP line -> hr.pf_ledger 'contribution' credit dated period_end (office =
     run employee office); PF_ADV_REC -> 'advance_recovery' credit and the advance's
     recovered_poisha.
   - Loans: each LOAN_* line -> hr.record_loan_repayment(source 'payroll', reference run_no).
   - Welfare: WELFARE line -> hr.welfare_fund_ledger 'contribution' credit.
   - Medical: MEDICAL_CLAIM lines -> those claims to 'paid', paid_via 'payroll',
     paid_on = pay_date, payment_ref = run_no.
   - Rewards: REWARD lines are recorded in hr.reward_payments (achievement_id UNIQUE,
     run_id, paid_on) so a reward is never paid twice.
   - Receivables: RECV_* add to recovered_poisha (status 'recovered' when full).
   - Payables: PAYB_* -> status 'paid', paid_on = pay_date, paid_run_id.
  The calendar's is_closed becomes true when every run for it is finalised.

I. Views (security_invoker)
  hr.v_payslip: run, period, employee, designation, office, bank last4, each line
  (component name, kind, amount as taka text) in payslip_order, totals.
  hr.v_pay_run_summary: per run: employees, held, gross, deductions, net, employer,
  per component totals.
  hr.v_pay_run_exceptions: held employees with reasons, new joiners and leavers in the
  period, employees with a pay change since the previous finalised run.
  hr.v_pay_component_catalogue: components with their current version, formula and
  dependencies.

J. Access
  Payroll definitions, components, versions, groups, cycles, calendars: readable with
  payroll_runs 'view'; writes need payroll_runs 'edit' (components and versions) or
  'approve' (activating a new version that is effective in an open period).
  Runs, run employees, lines: SELECT with payroll_runs 'view' and (has_all_offices()
  or can_see_office(run employee office)); an employee sees own run_employee and lines
  only when the run is finalised.
  Bank accounts, receivables, payables: SELECT with payroll_runs 'view' and
  can_see_employee, or own rows.

Seed (provisional; RAKUB confirms every amount and rule)
  Components (code, kind, calc, order): BASIC (earning, formula 'BASIC', 10),
  PERSONAL_PAY (earning, formula 'PERSONAL_PAY', 11), HOUSE_RENT (earning, formula
  'ROUND(BASIC * 45 / 100, 100)', 20, override_level employee), MEDICAL_ALLOW
  (earning, fixed 150000, 20), CONVEYANCE (earning, fixed 0, 20, override_level
  employee), EDUCATION_ALLOW (earning, input, 20), ARREAR (earning, input, 30),
  PF_EMP (deduction, formula 'ROUND(BASIC * PF_RATE_BPS / 10000, 1)', 50, proration
  none), WELFARE (deduction, fixed 10000, 50), GROUP_INSURANCE (deduction, fixed 5000,
  50), REVENUE_STAMP (deduction, fixed 1000, 50, proration none), plus the system codes
  in F. BASIC, PERSONAL_PAY and HOUSE_RENT prorate by paid_days.
  Groups: officers_all and staff_all (all grades) containing every component above.

Functional rules
- Components, rules and formulas are data; changing them never needs code.
- Every employee is in exactly one payroll per cycle and in at most one run per calendar.
- A run can be reset and recalculated any number of times until finalised; finalised
  runs never change.
- Recalculating a changed component touches only it and its dependents.
- Maker and checker differ for approval and finalisation.
- All money is integer poisha after rounding; no float anywhere.
- Nothing is deleted except a run's own result rows during reset.

Edge cases
- Formula with a quote, semicolon or unknown word -> 'invalid formula'.
- A component whose formula uses a component with a higher processing order, or a cycle
  between two components -> rejected.
- An employee matching both payrolls -> error naming 2.
- Two overlapping runs for the same payroll and calendar -> rejected.
- Joiner on the 16th of a 30-day month -> BASIC prorated 15/30.
- 3 days leave without pay in a 30-day month -> paid days 27.
- Suspended employee at 5000 bps -> BASIC line is half.
- No bank account -> held, not paid, nothing posted.
- Resetting a finalised run -> rejected.
- Changing HOUSE_RENT and recalculating it changes HOUSE_RENT (and any dependent) only;
  BASIC lines keep the same ids and amounts.
- A loan installment larger than the loan balance -> the balance is deducted.

Non-functional rules
- hr.calculate_pay_run for 5,000 employees with 15 components in under 60 s.
- hr.v_payslip for one employee in under 100 ms.

Acceptance criteria (run as rakub_app; tests build their own data inside
BEGIN ... ROLLBACK; app.user_id switches between maker, checker and employee)
t179_formula_check  A valid formula saves; one with a quote, ';', 'SELECT' or an unknown
                    name fails with 'invalid formula'; a dependency cycle fails.
t180_formula_eval   eval_formula('ROUND(BASIC * 45 / 100, 100)', BASIC 5441000) =
                    2448500; IF, MIN and MAX work; division by zero gives a clear error.
t181_versions       A new HOUSE_RENT version from 1 Dec is used for December and not for
                    November; deactivating a component removes it from new runs only;
                    an employee override on an override_level 'none' component fails.
t182_groups         An officer gets officers_all components and not staff ones; an
                    individual addition appears; an employee matching both payrolls
                    raises an error.
t183_runs           Calendars and runs create; an overlapping run fails; runs for two
                    zones of the same payroll and month coexist.
t184_calculation    One full-month officer with basic Tk 54,410 and PF rate 10%: BASIC
                    5441000, HOUSE_RENT 2448500, MEDICAL_ALLOW 150000, PF_EMP 544100,
                    gross, deductions and net add up; lines follow processing order.
t185_proration      A joiner on the 16th gets 15/30 of BASIC; 3 LWP days give paid days
                    27; a suspended employee at 5000 bps gets half BASIC.
t186_rerun          Reset clears results and raises attempt_no; recalculate_components
                    for HOUSE_RENT leaves BASIC line ids and amounts unchanged;
                    resetting a finalised run fails.
t187_approval       The maker cannot approve or finalise; a checker can; lines of a
                    finalised run cannot change.
t188_postings       Finalising posts a PF contribution credit, a loan repayment, a welfare
                    contribution, marks a payroll-paid medical claim 'paid' and records
                    a reward payment; a held employee gets none of these.
t189_recv_payables  A salary advance receivable is recovered in installments over two
                    runs and becomes 'recovered'; a TA payable with pay_via payroll is
                    paid in a run and becomes 'paid'.
t190_scale_access   With 5,000 generated employees calculate_pay_run finishes in under
                    60 s (print timing); an employee sees own payslip only after
                    finalisation; a zone user sees only the zone's run employees.
Each test prints 'OK tNN_name' when it passes and raises an error naming the test
when it fails.

Assumptions
- Steps 01-20 are applied and tests t01-t178 pass.
- Every seeded component amount, formula and group is provisional until RAKUB confirms.
- Salary statement, lunch subsidy, TA bill, bonuses and income tax are step 22 and use
  this engine.
- Bank transfer files and payslip PDFs are produced by the backend.
