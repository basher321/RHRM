# 19 - Superannuation (M19) and employee welfare fund (M20)

Purpose
Handle end-of-service benefits - PRL sanction, leave encashment payment, gratuity and
pension (self and family) with deductions - and the employee welfare fund's
scholarships and donations, each with maker-checker approval, despatch details and
a payment record.

Scope
Exactly these files:
1. db/migrations/019_superannuation_welfare.sql - everything in Contract; ends with
   SELECT hr.assert_rls_conventions().
2. db/seed/019_superannuation_welfare.sql - parameters, the single provisional
   pension slab, welfare schemes, number sequence despatch_no (prefix 'DSP-', pad 6).
   Safe to run twice.
3. db/seed/sample/119_sample_benefits.sql - SAMPLE PRL sanctions, one retirement case,
   one family pension case, scholarships and a monthly donation. Safe to run twice.
4. db/tests/t161..t170 - one file per acceptance criterion.
No bonuses (step 21), no monthly pensioner payroll, no loans (step 20).

Contract
All tables: uuid id PK, created_at, updated_at, standard triggers, default privileges
(no DELETE), RLS per CLAUDE.md. Resources: superannuation (M19), welfare_fund (M20).
Money in poisha, rates in bps, integer arithmetic, rounding half up to whole poisha.
Every approvable record has created_by (default current user), approved_by,
approved_at, and is approved by a user with 'approve' other than created_by.
despatch_no defaults to hr.next_number('despatch_no').

Parameters (financial, effective 2000-01-01; all CONFIRM WITH RAKUB):
pension_commutation_bps = 5000, gratuity_per_taka = 230 (integer),
pension_medical_allowance_poisha = 250000, prl_sanction_window_months = 6.

A. PRL sanction
  hr.prl_sanctions: employee_id NOT NULL UNIQUE, despatch_no TEXT UNIQUE NOT NULL,
  despatch_date DATE NOT NULL, prl_from DATE NOT NULL, prl_to DATE NOT NULL,
  last_designation_id, last_office_id (snapshot, set by trigger), letter_document_id,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','issued','cancelled')),
  created_by, approved_by, approved_at.
  Rules: prl_from = employee.prl_start_date; prl_to = employee.retirement_date;
  despatch_date >= prl_from - prl_sanction_window_months; employee status kind active,
  suspended or prl.
  On issue: if the employee has no approved PRL leave application, create one with
  status 'approved' for prl_from..prl_to (system row, approved_by = issuing user)
  without a balance check.

B. Leave encashment payment
  ALTER hr.leave_encashments ADD despatch_no TEXT NULL UNIQUE, ADD despatch_date DATE NULL,
  ADD paid_on DATE NULL, ADD payment_ref TEXT NULL, ADD paying_office_id uuid NULL,
  and extend status with 'paid' (approved -> paid needs despatch_no, paid_on,
  payment_ref and superannuation 'approve').
  View hr.v_leave_encashment_register: despatch no and date, name, last designation and
  posting, basic, months due (days_x100 / 3000 shown as text with 2 decimals), amount,
  status.

C. Pension slabs
  hr.pension_service_slabs: min_years SMALLINT NOT NULL, max_years SMALLINT NULL,
  gross_pension_bps INTEGER NOT NULL CHECK (BETWEEN 1 AND 10000),
  is_provisional BOOLEAN NOT NULL DEFAULT true, effective_from, effective_to;
  EXCLUDE: year ranges (int4range, NULL max = unbounded) and date ranges never both
  overlap. Seed: min_years 25, max NULL, 9000 bps, effective 2000-01-01, provisional.

D. Retirement benefit cases
  hr.retirement_cases: employee_id NOT NULL UNIQUE,
  case_kind TEXT NOT NULL CHECK (case_kind IN ('retirement','voluntary_retirement',
     'death_in_service','death_after_retirement','other')),
  pension_kind TEXT NOT NULL CHECK (pension_kind IN ('self','family')),
  service_from DATE NOT NULL, service_to DATE NOT NULL,
  qualifying_years_x100 INTEGER NOT NULL, last_basic_poisha BIGINT NOT NULL,
  gross_pension_bps INTEGER NOT NULL, gross_pension_poisha BIGINT NOT NULL,
  commuted_pension_poisha BIGINT NOT NULL, gratuity_gross_poisha BIGINT NOT NULL,
  gratuity_deductions_poisha BIGINT NOT NULL DEFAULT 0,
  gratuity_net_poisha BIGINT NOT NULL CHECK (gratuity_net_poisha >= 0),
  monthly_pension_poisha BIGINT NOT NULL, medical_allowance_poisha BIGINT NOT NULL,
  pension_effective_from DATE NOT NULL, paying_office_id NOT NULL -> hr.offices,
  gratuity_despatch_no TEXT NULL UNIQUE, gratuity_despatch_date DATE NULL,
  pension_despatch_no TEXT NULL UNIQUE, pension_despatch_date DATE NULL,
  gratuity_paid_on DATE NULL, gratuity_payment_ref TEXT NULL,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','approved',
     'gratuity_paid','cancelled')),
  created_by, approved_by, approved_at, remarks TEXT NULL.
  hr.propose_retirement_case(p_employee_id uuid, p_case_kind TEXT, p_paying_office_id
  uuid) RETURNS uuid:
   - needs an issued separation (or deceased status for death cases); pension_kind
     'family' for death cases, else 'self';
   - service_from = joining_date; service_to = the day before the separation's
     effective_date (for death: date of death);
   - qualifying_years_x100 = whole months of service x 100 / 12 (rounded down);
   - last_basic = basic from hr.pay_on(service_to);
   - gross_pension_bps from the slab whose range contains floor(qualifying years),
     valid on service_to; clear error 'no pension slab for N years' when none;
   - gross_pension = last_basic x gross_pension_bps / 10000;
   - commuted = gross_pension x pension_commutation_bps / 10000;
   - gratuity_gross = commuted x gratuity_per_taka;
   - monthly_pension = gross_pension - commuted;
   - medical_allowance = pension_medical_allowance_poisha;
   - pension_effective_from = service_to + 1;
   - deduction lines (E) are created automatically, then gratuity_net = gross - deductions.
  Transitions: draft->approved (superannuation 'approve', not created_by; despatch nos
  set), draft->cancelled, approved->gratuity_paid (gratuity_paid_on and
  gratuity_payment_ref required). approved and later never change except that move.
  Recalculating is only possible while draft (hr.recalculate_retirement_case).

E. Deductions
  hr.retirement_case_deductions: case_id NOT NULL, deduction_kind TEXT NOT NULL CHECK
  (deduction_kind IN ('audit_liability','loan','pf_advance','other')),
  amount_poisha BIGINT NOT NULL CHECK (> 0), reference TEXT NOT NULL, remarks TEXT NULL.
  Automatic on propose: one 'audit_liability' line per hr.observation_persons row of the
  employee with outstanding liability (liability - recovered > 0). Manual lines may be
  added while the case is draft. Deductions never exceed gratuity_gross (the net
  CHECK enforces it).

F. Payees (family cases)
  hr.retirement_case_payees: case_id NOT NULL, benefit TEXT NOT NULL CHECK (benefit IN
  ('gratuity','pension')), nominee_id uuid NULL, payee_name TEXT NOT NULL,
  share_bps INTEGER NOT NULL, amount_poisha BIGINT NOT NULL CHECK (>= 0).
  For pension_kind 'family': payees from hr.current_nominees(employee, 'gratuity',
  service_to) for gratuity_net and from 'pension' for monthly_pension, split by share,
  rounded down, remainder to the first payee so each benefit sums exactly; error if a
  required verified nominee declaration is missing. For 'self': one payee per benefit
  (the employee, 10000).

G. Welfare fund (M20)
  hr.welfare_schemes (master): scheme_code TEXT UNIQUE, name_en, name_bn,
  scheme_kind TEXT NOT NULL CHECK (scheme_kind IN ('scholarship','one_time_donation','monthly_donation')),
  exam_level_id uuid NULL -> hr.exam_levels (scholarships), min_gpa_x100 INTEGER NULL,
  amount_poisha BIGINT NOT NULL CHECK (> 0), max_months SMALLINT NULL (monthly),
  is_provisional BOOLEAN NOT NULL DEFAULT true, is_active, sort_order.
  Seed (provisional amounts): scholarship_psc, scholarship_jsc, scholarship_ssc,
  scholarship_hsc, scholarship_other, donation_sudden_death (one_time),
  donation_post_retirement (one_time), monthly_death_in_service (monthly, 60 months),
  monthly_post_retirement (monthly, 60 months). Amounts: scholarships Tk 3,000-6,000 by
  level, one-time Tk 1,00,000, monthly Tk 3,000 - all provisional.
  hr.welfare_applications: application_no (from despatch_no sequence), employee_id NOT NULL,
  scheme_id NOT NULL, beneficiary_name TEXT NOT NULL,
  beneficiary_relation TEXT NOT NULL CHECK (beneficiary_relation IN ('self','spouse','son','daughter','nominee','other')),
  exam_year SMALLINT NULL, gpa_x100 INTEGER NULL, institution TEXT NULL,
  event_date DATE NULL, amount_poisha BIGINT NOT NULL CHECK (> 0),
  month_from DATE NULL, month_to DATE NULL,
  status TEXT NOT NULL DEFAULT 'submitted' CHECK (status IN ('submitted','approved','rejected','paid','closed','withdrawn')),
  submitted_by, approved_by, approved_at, reject_reason, paid_on, payment_ref.
  Rules: scholarship needs exam_year, gpa_x100 >= min_gpa_x100, beneficiary son or
  daughter, one per (employee, beneficiary_name, scheme, exam_year);
  donations need event_date; death schemes need the employee deceased; post_retirement
  schemes need status kind separated with kind retired/self_retired;
  amount_poisha <= scheme amount; monthly needs month_from (1st of month), month_to =
  month_from + max_months - 1 month at most.
  Transitions: submitted->approved, submitted->rejected (reason), submitted->withdrawn,
  approved->paid (one-time and scholarship; paid_on, payment_ref), approved->closed
  (monthly, when the last scheduled month is paid). An employee may submit for their
  own children; approval by welfare_fund 'approve', not submitted_by.
  hr.welfare_monthly_payments: application_id NOT NULL, pay_month DATE NOT NULL
  (1st of month), amount_poisha BIGINT NOT NULL, paid_on DATE NULL, payment_ref TEXT NULL,
  UNIQUE (application_id, pay_month).
  hr.generate_welfare_monthly(p_month DATE) RETURNS INTEGER - one row per approved
  monthly application whose range covers p_month; idempotent.
  hr.welfare_fund_ledger (append-only): entry_date, entry_kind CHECK (entry_kind IN
  ('opening','contribution','payment','adjustment')), entry_side credit/debit,
  amount_poisha > 0, application_id NULL, monthly_payment_id NULL, remarks.
  Marking a scholarship/one-time application paid, or a monthly row paid, writes a
  'payment' debit. Contributions are credited by payroll (step 21).
  hr.welfare_fund_balance(p_as_of DATE) RETURNS BIGINT.

H. Views (security_invoker)
  hr.v_prl_sanction_register, hr.v_gratuity_register (despatch, name, father, last
  designation and posting, total gratuity, total deduction, net, paying branch),
  hr.v_pension_register (despatch, name, father, last designation and posting, monthly
  pension, medical allowance, effective date, paying branch, self/family),
  hr.v_gratuity_provision (active employees: years of service, current basic and
  estimated gratuity if they retired today, using the same formula; blank when no slab),
  hr.v_welfare_register.

I. Access
  Superannuation tables: SELECT when (superannuation 'view' and can_see_employee) or
  own records. Welfare: SELECT when (welfare_fund 'view' and can_see_employee) or own;
  the fund ledger needs welfare_fund 'view' and has_all_offices().

Functional rules
- All benefit amounts are computed by functions from parameters, slabs and history.
- Maker and checker differ on every approval.
- Family benefits always split exactly by verified nominee shares.
- Approved and paid records never change.
- Nothing is deleted.

Edge cases
- PRL sanction 8 months before PRL -> rejected.
- Retirement case for an employee without an issued separation -> rejected.
- 18 years of service with only the 25+ slab -> error 'no pension slab for 18 years'.
- Last basic Tk 69,850 with a 25+ slab: gross 6286500, commuted 3143250, gratuity
  722947500, monthly pension 3143250 poisha.
- Deductions larger than gratuity -> rejected.
- Family case without verified gratuity or pension nominees -> rejected.
- Scholarship with GPA below the minimum, or for the same child, exam and year twice -> rejected.
- Death donation for a living employee -> rejected.
- generate_welfare_monthly run twice for a month -> no duplicates.

Non-functional rules
- hr.v_gratuity_provision for 5,000 employees in under 2 s.

Acceptance criteria (run as rakub_app; tests build their own data, including their
own pension slabs where needed, inside BEGIN ... ROLLBACK)
t161_prl_sanction  Too early fails; a second user issues it; an approved PRL leave
                   application is created; a second sanction fails.
t162_encash_pay    An approved encashment is paid with despatch details; the register
                   shows months due '18.00' for 540 days.
t163_service       service 1 Mar 1998 to 13 Feb 2032 gives qualifying_years_x100 = 3391
                   (407 whole months); an 18-year case fails with the slab error.
t164_pension_calc  The Tk 69,850 example gives the four figures above and medical
                   allowance 250000.
t165_deductions    An outstanding audit liability becomes a deduction line and lowers
                   gratuity_net; deductions above gratuity fail.
t166_family        A death-in-service case gets family pension; gratuity and pension
                   payees follow 60/40 nominee shares and sum exactly; with no verified
                   nominees it fails.
t167_case_flow     The maker cannot approve; approval sets despatch numbers; paying
                   without a payment_ref fails; an approved case cannot be recalculated.
t168_scholarship   An employee submits for a daughter; low GPA fails; a duplicate
                   fails; a second user approves; paying writes a fund ledger debit.
t169_donation      A monthly donation for a deceased employee over 3 months: generating
                   twice gives 3 rows only; paying all closes the application; a death
                   donation for a living employee fails.
t170_access        A self-service user sees own welfare applications and benefits only;
                   a zone user sees the zone's cases; the fund ledger is hidden from a
                   branch user.
Each test prints 'OK tNN_name' when it passes and raises an error naming the test
when it fails.

Assumptions
- Steps 01-18 are applied and tests t01-t160 pass.
- Pension slabs, commutation, gratuity rate, medical allowance and welfare amounts are
  provisional until RAKUB confirms; all are data or parameters.
- Loan deductions are added automatically once loans exist (step 20).
