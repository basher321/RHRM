# 37 - PF, superannuation, welfare, medical and loan APIs
#      (Annex-II items 11, 15, 16 a-d, 17, 18, 19, 20)

Purpose
Expose the provident fund, superannuation, welfare fund, medical claims and loans
from database steps 16, 18, 19 and 20 through the shared list and workflow patterns,
with HR, finance and self-service routes.

Scope
Exactly these files:
1. backend/app/routers/pf.py, superannuation.py, welfare.py, medical.py, loans.py,
   me_benefits.py; matching services and schemas.
2. Changes to backend/app/main.py.
3. backend/tests/test_b87 ... test_b100.
No database migration (if a plan finds a missing database function, stop and ask).
No PDFs (report step).

Contract

A. Provident fund (resource provident_fund) - pf.py
  Accounts: GET /pf/accounts (list pattern over hr.v_pf_index_register; filters alphabet,
  office_tree, status), GET /pf/accounts/{id} (with hr.v_pf_statement), POST {employee_id,
  alphabet, folio_no?, opened_on, first_posting_office_id}, PATCH (folio_no, remarks).
  Rates: GET /pf/accounts/{id}/rates, POST {rate_bps, effective_from} (closes the open
  row the day before).
  Charts: GET /pf/charts (?office, ?half_key, ?status), GET /pf/charts/{id} (lines with
  totals), POST {office_id, half_key}, POST /pf/charts/{id}/lines (bulk: list of lines),
  PATCH /pf/chart-lines/{id}; actions submit, return {note}, resubmit, post.
  POST /pf/charts/{id}/prefill - fills lines for every active account whose employee was
  posted at that office in the half-year, with months, basic and rate from the database
  (current 0 and arrear 0 are not assumed: current = basic x rate x months / 10000,
  rounded half up); the user reviews before submitting.
  Ledger: GET /pf/accounts/{id}/ledger (hr.v_pf_ledger, running balance), POST
  /pf/accounts/{id}/ledger/opening and /adjustment {entry_side, amount_poisha,
  entry_date, remarks} (approve).
  Liens: GET /pf/accounts/{id}/liens, POST {amount_poisha, reason, marked_on}, action
  release {released_on}.
  Interest: GET /pf/interest-runs, POST {fiscal_year} (rates copied from parameters),
  PATCH (rates while draft), actions calculate (hr.calculate_pf_interest), post, cancel;
  GET /pf/interest-runs/{id}/lines (list pattern).
  Balancing: GET /pf/balancing-register?office=&alphabet=&half_key=.
  Advances: GET /pf/advances (list pattern), GET /pf/advances/{id}, POST
  /pf/accounts/{id}/advances {advance_kind, applied_on, purpose, requested_poisha,
  installments?}, GET /pf/accounts/{id}/advance-eligibility?kind=&as_of= ->
  hr.pf_advance_eligible; actions approve {approved_poisha, installments?}, reject
  {reason}, cancel, disburse {disbursed_on}.
  Final settlement: POST /pf/accounts/{id}/final-settlement {settlement_date} ->
  hr.propose_pf_final_settlement; GET /pf/final-settlements (list pattern), GET
  /pf/final-settlements/{id} (with payees); actions approve, pay {paid_on, payment_ref},
  cancel; PUT /pf/final-settlements/{id}/grant-letter {document_id}.
  GET /pf/payments (hr.v_pf_payments; date-wise PF payment list).

B. Superannuation (resource superannuation) - superannuation.py
  PRL sanctions: GET /prl-sanctions (hr.v_prl_sanction_register), POST {employee_id,
  despatch_date}, actions issue, cancel; PUT /prl-sanctions/{id}/letter {document_id}.
  Leave encashment payment: GET /leave-encashments/register
  (hr.v_leave_encashment_register), action pay {despatch_no?, despatch_date, paid_on,
  payment_ref, paying_office_id} on /leave/encashments/{id}.
  Pension slabs: GET /pension-slabs, POST, PATCH (superannuation 'approve').
  Retirement cases: GET /retirement-cases (list pattern), GET /retirement-cases/{id}
  (with deductions and payees), POST {employee_id, case_kind, paying_office_id} ->
  hr.propose_retirement_case, POST /retirement-cases/{id}/recalculate (draft only),
  POST /retirement-cases/{id}/deductions {deduction_kind, amount_poisha, reference,
  remarks} (draft only); actions approve, gratuity-paid {gratuity_paid_on,
  gratuity_payment_ref}, cancel.
  Registers: GET /superannuation/gratuity-register, /pension-register,
  /gratuity-provision.

C. Welfare fund (resource welfare_fund) - welfare.py
  Schemes: GET /welfare/schemes, POST, PATCH (welfare_fund 'edit').
  Applications: GET /welfare/applications (list pattern), GET /{id}, POST (HR),
  actions approve, reject {reason}, pay {paid_on, payment_ref}, withdraw.
  Monthly: POST /welfare/monthly/generate {month} -> hr.generate_welfare_monthly;
  GET /welfare/monthly?month=; POST /welfare/monthly/{id}/pay {paid_on, payment_ref}.
  Fund: GET /welfare/fund-ledger (has_all_offices), GET /welfare/fund-balance?as_of=.
  GET /welfare/register (hr.v_welfare_register).

D. Loans (resource loans) - loans.py
  Types: GET /loans/types, POST, PATCH (loans 'edit').
  GET /employees/{id}/loan-ceiling?type=&as_of= -> hr.loan_ceiling.
  Applications: GET /loans/applications (list pattern), GET /{id}, POST (HR), actions
  reject {reason}, withdraw.
  Loans: GET /loans (hr.v_loan_balance_statement), GET /loans/{id}, POST
  /loans/applications/{id}/sanction-draft {sanction_date, sanctioned_amount_poisha,
  interest_bps?, installments, first_installment_month, others_text?} (creates the draft
  loan), PATCH (draft); actions sanction, disburse {disbursed_on}, cancel.
  GET /loans/{id}/statement (hr.v_loan_statement), GET /loans/{id}/sanction-letter
  (hr.v_loan_sanction_letter row), PUT /loans/{id}/letter {document_id}.
  POST /loans/{id}/repayments {date, amount_poisha, source ('cash' | 'bank'), reference}
  -> hr.record_loan_repayment.
  POST /loans/interest-run {month} -> hr.post_loan_interest.
  GET /loans/retired-liabilities (hr.v_retired_liabilities, both sources).

E. Medical claims (resource medical_claims) - medical.py
  Types and rules: GET /medical/claim-types, POST, PATCH; GET /medical/rules
  (?claim_type), POST, PATCH (close with effective_to) - medical_claims 'edit'.
  GET /employees/{id}/medical-rule?claim_type=&date= -> hr.medical_rule_for.
  Claims: GET /medical/claims (hr.v_medical_claim_register; list pattern), GET /{id}
  (with documents), POST (HR), POST /medical/claims/{id}/documents {document_id},
  GET /medical/claims/{id}/preview (hr.calculate_medical_claim while submitted, without
  saving - the database function is called inside a transaction that is rolled back);
  actions check, approve {passed_amount_poisha?, deduction_reason?}, reject {reason},
  pay {paid_on, paid_via, payment_ref?}, withdraw.
  GET /medical/claims-by-year (hr.v_medical_claims_by_year), GET
  /employees/{id}/medical-claims (link to employee history).

F. Self-service (me_benefits.py)
  GET /me/pf (account, statement, ledger), GET /me/pf/advance-eligibility?kind=,
  POST /me/pf/advances (own application, draft) and POST /me/pf/advances/{id}/cancel;
  GET /me/loans, POST /me/loans/applications (own), POST
  /me/loans/applications/{id}/withdraw; GET /me/medical-claims, POST /me/medical-claims
  (own; documents from Step 33 own uploads), POST /me/medical-claims/{id}/withdraw;
  GET /me/welfare, POST /me/welfare/applications (own scholarship for a son or daughter),
  POST /me/welfare/applications/{id}/withdraw; GET /me/benefits (PRL sanction,
  encashment, retirement case summary when present).
  Self-service creation uses the same database rules (the database checks that the
  applicant is the employee).

G. Backend tests (each builds its own data in a rolled-back transaction)
  test_b87_pf_index       open an account, index_no is returned, a second account for the
                          same employee gives 409 or 422.
  test_b88_pf_chart       create a chart, prefill, submit, return with a note, resubmit,
                          post by a second user; the ledger shows the credits.
  test_b89_pf_interest    an interest run on test data gives the expected interest for the
                          spec example (20097554 poisha); posting by the maker fails.
  test_b90_pf_advance     eligibility endpoint matches the database figures; approve above
                          eligible gives 422; disburse writes a debit.
  test_b91_pf_final       final settlement for a separated employee; approval leaves
                          balance 0; for a deceased employee payees follow nominee shares.
  test_b92_prl_encash     PRL sanction issued by a second user creates PRL leave; an
                          encashment is paid with despatch details and appears in the
                          register.
  test_b93_retirement     a retirement case with a test slab gives the expected gratuity
                          and pension; a manual deduction lowers net; approval and
                          gratuity-paid work.
  test_b94_welfare        a scholarship via /me for a daughter; approval by a second user;
                          payment writes a fund ledger debit; monthly generate is idempotent.
  test_b95_loan_flow      application via /me within ceiling, sanction draft, sanction by a
                          second user, disburse, interest run, repayment, balance statement.
  test_b96_loan_rules     above ceiling and past-retirement installments give the database
                          messages.
  test_b97_medical_flow   claim via /me, preview shows eligible amount with caps, check by
                          one user, approve by a third, pay.
  test_b98_medical_rules  spouse under a 'self' rule and hospitalisation without hospital
                          give 422; the checker cannot approve.
  test_b99_scope          a zone user sees only the zone's PF accounts, loans and claims; a
                          user without medical_claims view sees no claims.
  test_b100_self_only     a self-service user sees only their own PF, loans, claims and
                          welfare, and cannot approve anything.

Functional rules
- Every state change uses the shared action pattern with a version check.
- The API never recalculates money in Python; it calls the database functions.
- Employees can apply for their own advance, loan, claim or scholarship, and never decide.

Non-functional rules
- List pages in under 300 ms; PF interest calculate for 5,000 accounts in under 10 s
  through the API.

Acceptance criteria
- backend/tools/test.ps1 passes b01 to b100; ruff check passes.
- db/tools/run_tests.ps1 still passes t01 to t225.

Assumptions
- Steps 30-36 are done. Letters and grant letters as PDF come in the report step.
