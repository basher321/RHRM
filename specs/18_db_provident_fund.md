# 18 - Provident fund (M16, M17, M18)

Purpose
Keep each employee's provident fund: the index register, half-yearly contributions
from branch charts, an append-only ledger, the yearly 30 June interest run, the
balancing register, advances with recovery, liens, and the final settlement paid to
the employee or the nominees.

Scope
Exactly these files:
1. db/migrations/018_provident_fund.sql - everything in Contract; ends with
   SELECT hr.assert_rls_conventions().
2. db/seed/018_pf.sql - parameters below. Safe to run twice.
3. db/seed/sample/118_sample_pf.sql - SAMPLE PF accounts for sample employees, an
   opening balance, charts for the last 3 half-years (posted), one interest run
   (posted), one refundable advance with some recovery and one final settlement.
   Safe to run twice.
4. db/tests/t151..t160 - one file per acceptance criterion.
No payroll (step 21) and no pension or gratuity (step 19).

Contract
All tables: uuid id PK, created_at, updated_at where rows change, standard triggers,
default privileges (no DELETE), RLS per CLAUDE.md. Resource: provident_fund. Money in
poisha BIGINT, rates in bps, integer arithmetic, rounding half up to whole poisha.

Half-year keys: 'YYYY-JD' = 1 Jul to 31 Dec of YYYY; 'YYYY-JJ' = 1 Jan to 30 Jun of
YYYY. hr.pf_half_key(p_date DATE) RETURNS TEXT; hr.pf_half_range(p_key TEXT) RETURNS
daterange.

Parameters (financial, effective 2000-01-01): pf_interest_balance_bps = 1300,
pf_interest_jul_dec_bps = 920, pf_interest_jan_jun_bps = 277,
pf_refundable_max_installments = 48, pf_max_open_refundable = 1 (all CONFIRM WITH RAKUB).
(pf_contribution_min_bps / max_bps already exist from step 01.)

A. hr.pf_accounts
  employee_id NOT NULL UNIQUE, alphabet CHAR(1) NOT NULL CHECK (alphabet ~ '^[A-Z]$'),
  index_no TEXT NOT NULL UNIQUE (trigger: alphabet || '-' || hr.next_number('pf_index_no')
  when empty), folio_no TEXT NULL, opened_on DATE NOT NULL,
  first_posting_office_id NOT NULL -> hr.offices,
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active','stopped','settled')),
  stopped_on DATE NULL, settled_on DATE NULL, remarks TEXT NULL.
  hr.pf_contribution_rates: account_id NOT NULL, rate_bps INTEGER NOT NULL,
  effective_from, effective_to; EXCLUDE overlap per account; trigger: rate between
  pf_contribution_min_bps and pf_contribution_max_bps.

B. Branch charts (half-yearly)
  hr.pf_charts: office_id NOT NULL, half_key TEXT NOT NULL CHECK (half_key ~ '^[0-9]{4}-(JD|JJ)$'),
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','submitted','posted','returned')),
  created_by uuid NOT NULL DEFAULT hr.current_user_id(), submitted_at timestamptz NULL,
  posted_by uuid NULL, posted_at timestamptz NULL, return_note TEXT NULL,
  UNIQUE (office_id, half_key).
  hr.pf_chart_lines: chart_id NOT NULL, account_id NOT NULL,
  months SMALLINT NOT NULL CHECK (months BETWEEN 1 AND 6),
  basic_poisha BIGINT NOT NULL CHECK (> 0), rate_bps INTEGER NOT NULL,
  current_poisha BIGINT NOT NULL CHECK (>= 0), arrear_poisha BIGINT NOT NULL DEFAULT 0 CHECK (>= 0),
  advance_recovery_poisha BIGINT NOT NULL DEFAULT 0 CHECK (>= 0), advance_id uuid NULL,
  total_poisha BIGINT GENERATED ALWAYS AS (current_poisha + arrear_poisha) STORED,
  grand_total_poisha BIGINT GENERATED ALWAYS AS (current_poisha + arrear_poisha + advance_recovery_poisha) STORED,
  UNIQUE (chart_id, account_id).
  Rules: lines change only while the chart is draft or returned; rate_bps must equal
  the account's rate valid in that half; months after the employee's PRL start date
  are not allowed (months x first day must fall before prl_start_date); advance
  recovery needs advance_id of an open refundable advance of the same account.
  Transitions: draft->submitted, submitted->returned (note required),
  returned->submitted, submitted->posted. Posting needs provident_fund 'approve' by a
  user other than created_by, only after the half-year has ended, and writes ledger
  credits: 'contribution' (current), 'arrear', 'advance_recovery' - entry_date = last
  day of the half-year, office_id = chart office. posted never changes.

C. Ledger
  hr.pf_ledger: account_id NOT NULL, entry_date DATE NOT NULL, half_key TEXT NOT NULL,
  entry_kind TEXT NOT NULL CHECK (entry_kind IN ('opening','contribution','arrear',
     'interest','advance','advance_recovery','final_interest','final_payment',
     'adjustment','reversal')),
  entry_side TEXT NOT NULL CHECK (entry_side IN ('credit','debit')),
  amount_poisha BIGINT NOT NULL CHECK (amount_poisha > 0),
  office_id uuid NULL, chart_line_id uuid NULL, advance_id uuid NULL,
  interest_line_id uuid NULL, settlement_id uuid NULL, remarks TEXT NULL,
  created_by uuid NOT NULL DEFAULT hr.current_user_id().
  Append-only (UPDATE rejected). 'opening' and 'adjustment' need provident_fund
  'approve' and remarks. A debit may never make the balance negative.
  hr.pf_balance(p_account_id uuid, p_as_of DATE DEFAULT current_date) RETURNS BIGINT.
  hr.pf_liens: account_id NOT NULL, amount_poisha BIGINT NOT NULL CHECK (> 0),
  reason TEXT NOT NULL, marked_on DATE NOT NULL, released_on DATE NULL,
  CHECK (released_on IS NULL OR released_on >= marked_on).
  hr.pf_available(p_account_id uuid, p_as_of DATE) RETURNS BIGINT = balance minus
  unreleased liens (never below 0).

D. Interest run (30 June)
  hr.pf_interest_runs: fiscal_year SMALLINT NOT NULL UNIQUE,
  balance_rate_bps, jul_dec_rate_bps, jan_jun_rate_bps INTEGER NOT NULL (copied from
  the parameters when created, editable while draft),
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','posted','cancelled')),
  created_by uuid NOT NULL DEFAULT hr.current_user_id(), posted_by uuid NULL, posted_at timestamptz NULL.
  hr.pf_interest_lines: run_id NOT NULL, account_id NOT NULL,
  opening_balance_poisha BIGINT NOT NULL (balance on 30 June of the previous FY, after
  that year's interest), jul_dec_subscription_poisha BIGINT NOT NULL,
  jan_jun_subscription_poisha BIGINT NOT NULL, interest_poisha BIGINT NOT NULL,
  UNIQUE (run_id, account_id).
  hr.calculate_pf_interest(p_run_id uuid) RETURNS INTEGER - for every account active or
  stopped at any time in the fiscal year: subscription = contribution + arrear
  credits of that half-year; interest_poisha = round_half_up((opening x balance_rate
  + jul_dec x jul_dec_rate + jan_jun x jan_jun_rate) / 10000). Replaces existing lines
  of a draft run. Needs provident_fund 'edit'.
  Posting (provident_fund 'approve', not created_by; only after 30 June of the fiscal
  year) writes one 'interest' credit per line dated 30 June. One posted run per year.

E. Advances (M17)
  hr.pf_advances: account_id NOT NULL, advance_kind TEXT NOT NULL CHECK (advance_kind IN
  ('refundable','refundable_medical_house','non_refundable')),
  applied_on DATE NOT NULL, purpose TEXT NOT NULL,
  requested_poisha BIGINT NOT NULL CHECK (> 0), eligible_poisha BIGINT NULL,
  approved_poisha BIGINT NULL, installments SMALLINT NULL, installment_poisha BIGINT NULL,
  disbursed_on DATE NULL, recovered_poisha BIGINT NOT NULL DEFAULT 0,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','approved','disbursed',
     'closed','rejected','cancelled')),
  created_by uuid NOT NULL DEFAULT hr.current_user_id(), approved_by uuid NULL,
  approved_at timestamptz NULL, reject_reason TEXT NULL.
  hr.pf_advance_eligible(p_account_id uuid, p_kind TEXT, p_as_of DATE) RETURNS BIGINT:
  available = hr.pf_available; refundable -> least(3 x basic from hr.pay_on, 50% of
  available); refundable_medical_house and non_refundable -> 80% of available.
  Rules: approved_poisha <= eligible_poisha and approved_poisha <= requested_poisha;
  refundable kinds need installments
  (1..pf_refundable_max_installments) and installment_poisha = ceil(approved /
  installments); at most pf_max_open_refundable refundable advances in status approved
  or disbursed per account; account must be active.
  Transitions: draft->approved (provident_fund 'approve', not created_by; computes
  eligible), draft->rejected (reason), draft->cancelled, approved->disbursed (writes an
  'advance' debit of approved_poisha on disbursed_on), approved->cancelled,
  disbursed->closed (system: when recovered_poisha reaches approved_poisha for
  refundable kinds; immediately on disbursement for non_refundable).
  recovered_poisha is updated by posted chart lines (and later by payroll) and never
  exceeds approved_poisha.

F. Final settlement (M18)
  hr.pf_final_settlements: account_id NOT NULL UNIQUE (one per account),
  reason TEXT NOT NULL CHECK (reason IN ('retirement','resignation','death','dismissal','other')),
  settlement_date DATE NOT NULL, balance_poisha BIGINT NOT NULL,
  interest_to_date_poisha BIGINT NOT NULL, outstanding_advance_poisha BIGINT NOT NULL,
  liability_poisha BIGINT NOT NULL DEFAULT 0, net_payable_poisha BIGINT NOT NULL CHECK (>= 0),
  payee_kind TEXT NOT NULL CHECK (payee_kind IN ('employee','nominees')),
  grant_letter_document_id uuid NULL,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','approved','paid','cancelled')),
  created_by uuid NOT NULL DEFAULT hr.current_user_id(), approved_by uuid NULL,
  approved_at timestamptz NULL, paid_on DATE NULL, payment_ref TEXT NULL.
  hr.pf_settlement_payees: settlement_id NOT NULL, nominee_id uuid NULL -> hr.nominees,
  payee_name TEXT NOT NULL, share_bps INTEGER NOT NULL, amount_poisha BIGINT NOT NULL CHECK (>= 0).
  hr.propose_pf_final_settlement(p_account_id uuid, p_settlement_date DATE) RETURNS uuid:
  employee must have an issued separation (status kind 'separated'); balance =
  hr.pf_balance on the date; interest_to_date = round_half_up(balance x
  pf_interest_balance_bps x days since the last 30 June / (10000 x 365));
  outstanding_advance = approved - recovered of open refundable advances;
  liability = outstanding liabilities of the employee from hr.observation_persons;
  net = max(0, balance + interest - advance - liability).
  reason 'death' -> payee_kind 'nominees': one payee per nominee from
  hr.current_nominees(employee, 'pf', settlement_date) with share_bps; amounts by
  share, rounded down, with any remainder added to the first payee so payees sum to
  net exactly; error if there is no verified PF nominee. Otherwise one payee: the
  employee, share 10000.
  Approve (provident_fund 'approve', not created_by): writes 'final_interest' credit,
  'reversal' debit for outstanding advance and liability as needed so that after a
  'final_payment' debit of net the balance is exactly 0; account status 'settled'.
  approved->paid needs paid_on and payment_ref.

G. Views (security_invoker)
  hr.v_pf_index_register: index_no, name, father, mother/spouse, designation, DOB,
  joining date, first posting office, entry date, home district, comments.
  hr.v_pf_ledger: ledger rows with running balance per account, half_key and office.
  hr.v_pf_balancing_register: per office (from the ledger office_id), alphabet and
  half_key: folio, index_no, previous balance, contribution, advance, debit, credit,
  final balance, interest.
  hr.v_pf_statement: per account: balance, available, open advance, last interest.
  hr.v_pf_payments: disbursed advances and paid settlements with dates (spec
  "date-wise PF payment list").

H. Access
  Accounts, ledger, liens, advances, settlements, payees, interest lines: SELECT when
  (provident_fund 'view' and can_see_employee) or own account. Charts: SELECT when
  can_see_office(office_id) and provident_fund 'view'. Writes per the rules above.

Functional rules
- The ledger is append-only; every balance comes from it.
- Every amount is integer poisha; rates are bps; rounding is half up to whole poisha
  except where 'rounded down' or 'ceil' is stated.
- Charts, interest runs, advances and settlements are posted or approved by a second
  person.
- Contributions never cover months after the PRL start date.
- A settled account has balance 0 and accepts no further entries.
- Nothing is deleted.

Edge cases
- Rate 2600 bps -> rejected.
- Chart line with months covering a period after PRL -> rejected.
- Posting a chart for a half-year not yet ended -> rejected; posting twice -> rejected.
- Opening 15,20,000, Jul-Dec 28,200, Jan-Jun 28,200 taka at 1300/920/277 -> interest
  20097554 poisha (Tk 2,00,975.54).
- A second interest run for the same fiscal year -> rejected.
- Second open refundable advance -> rejected.
- Advance above eligible -> rejected.
- A debit that would make the balance negative -> rejected.
- Final settlement for an employee not separated -> rejected.
- Death settlement with no verified PF nominee -> rejected; with 60/40 nominees the
  payees sum exactly to net.
- Any ledger entry on a settled account -> rejected.

Non-functional rules
- hr.calculate_pf_interest for 5,000 accounts in under 5 s.

Acceptance criteria (run as rakub_app; tests build their own data inside
BEGIN ... ROLLBACK; app.user_id switches between maker and checker)
t151_index         index_no is 'R-NNNNN' style; one account per employee; rate 2600 fails.
t152_charts        Chart totals compute; posting by a second user after the half-year
                   writes contribution, arrear and advance_recovery credits; posting
                   twice fails; a line for months after PRL fails; posting before the
                   half-year ends fails.
t153_ledger        UPDATE on hr.pf_ledger fails; a debit beyond balance fails; a lien
                   reduces pf_available but not pf_balance.
t154_interest      The example above gives 20097554; posting writes one interest
                   credit on 30 June; a second run for the year fails; the maker cannot
                   post.
t155_balancing     v_pf_balancing_register shows previous balance, contribution,
                   interest and final balance correctly for one office and half-year.
t156_advance_calc  With basic Tk 54,410 and balance Tk 22,60,361: refundable eligible
                   = 16323000 poisha; medical/house = 180828880 poisha; a lien of
                   Tk 1,00,000 lowers both; a second open refundable advance fails;
                   approving above eligible fails.
t157_advance_flow  A second user approves; disbursement writes an 'advance' debit;
                   chart recoveries raise recovered_poisha; reaching approved closes it;
                   a non_refundable advance closes on disbursement.
t158_settlement    Proposing for an active employee fails; for a resigned one net =
                   balance + interest - advance - liability; approval leaves balance 0
                   and status 'settled'; a later ledger entry fails.
t159_death         For a deceased employee with nominees 60/40 the payees sum exactly to
                   net; with no verified PF nominee it fails.
t160_access        A self-service user sees own ledger only; a zone user sees accounts
                   of the zone only; a user without provident_fund 'view' sees none.
Each test prints 'OK tNN_name' when it passes and raises an error naming the test
when it fails.

Assumptions
- Steps 01-17 are applied and tests t01-t150 pass.
- Interest rates and what counts as subscription are provisional until RAKUB confirms.
- From step 21 the payroll run creates the chart lines automatically; branch charts
  remain for corrections and legacy periods.
