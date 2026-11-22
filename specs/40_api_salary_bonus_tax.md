# 40 - Salary statement, lunch subsidy, T.A. bills, bonuses and income tax API
#      (Annex-II items 21, 16 e, 22 and their reports)

Purpose
Expose database step 22 through the shared list and workflow patterns: salary
statement and lunch subsidy reports, T.A. bills with DA rates and self-service, bonus
runs on the Step 39 pay-run routes, and income tax tables, profiles, preview,
reports and year closing.

Scope
Exactly these files:
1. backend/app/routers/salary_reports.py, ta_bills.py, me_ta_bills.py, bonuses.py,
   income_tax.py, me_tax.py; matching services and schemas.
2. Changes to backend/app/main.py.
3. backend/tests/test_b125 ... test_b136.
No database migration (if a plan finds a missing database function, stop and ask).
No PDFs (step 41).

Contract

A. Salary statement and lunch subsidy (resource salary_allowances; payroll_runs for runs)
  GET /pay-runs/{id}/salary-statement (hr.v_salary_statement; list pattern; columns:
  Sl., name, designation, branch / office, account (masked), net, comments).
  POST /pay-runs/{id}/salary-statement/full-accounts (payroll_runs 'approve';
  need_enc_key; hr.salary_statement_with_accounts) - returns the same rows with full
  account numbers, Cache-Control no-store; the numbers are never logged.
  GET /pay-runs/{id}/lunch-subsidy (hr.v_lunch_subsidy; columns: Sl., name,
  designation, branch / office, total working days, attendance days, amount).

B. T.A. bills (salary_allowances) - ta_bills.py, me_ta_bills.py
  DA rates: GET /ta/da-rates, POST, PATCH (close with effective_to).
  Bills: GET /ta/bills (list pattern), GET /ta/bills/{id} (with lines, allowed_actions),
  POST (HR for an employee: purpose, exemption_id?, training_nomination_id?, lines),
  PATCH (draft), POST /ta/bills/{id}/lines, PATCH /ta-bill-lines/{id} (draft only);
  actions submit, check, approve {amount_approved_poisha?, comments?}, reject {reason},
  withdraw. GET /ta/travelling-bill-report (hr.v_travelling_bill_report; filters date
  range, office_tree, status).
  Employee: GET /me/ta-bills, POST /me/ta-bills (own, draft with lines), PATCH own
  draft, POST /me/ta-bills/{id}/submit, POST /me/ta-bills/{id}/withdraw.

C. Bonuses (salary_allowances to view types; payroll_runs to create runs) - bonuses.py
  GET /bonus-types, PATCH /bonus-types/{id} (salary_allowances 'edit').
  POST /bonus-runs {payroll_id, bonus_code, period_key, pay_date, office_scope_id?} ->
  hr.create_bonus_run; returns the draft run (continued on the Step 39 /pay-runs routes:
  calculate, approve, finalise; inputs for incentive and ex-gratia amounts).
  GET /bonus-lists/bonus?fiscal_year=&bonus_code= (hr.v_bonus_list),
  GET /bonus-lists/lfa?fiscal_year= (hr.v_lfa_list).

D. Income tax (resource income_tax) - income_tax.py, me_tax.py
  Tax years: GET /tax/years, POST {fiscal_year} (approve).
  Slabs: GET /tax/years/{fy}/slabs (?category), PUT /tax/years/{fy}/slabs/{category}
  (full replace of that category's slabs; open year only; approve).
  Rules: GET /tax/years/{fy}/rules, PUT /tax/years/{fy}/rules (open year; approve).
  POST /tax/calculator {fiscal_year, category, income_poisha} -> hr.tax_on_income (a
  helper for HR to check the slabs).
  Profiles: GET /tax/profiles?fiscal_year= (list pattern), GET
  /employees/{id}/tax-profile?fiscal_year=, PUT /employees/{id}/tax-profile
  {fiscal_year, taxpayer_category, area, declared_investment_poisha,
  other_income_poisha} (income_tax 'edit').
  Preview: GET /employees/{id}/tax-preview?fiscal_year=&period_end= ->
  hr.compute_annual_tax with the employee's latest calculated (or finalised) taxable
  amount for that period; nothing saved.
  Reports: GET /tax/broad-sheet?fiscal_year= (hr.v_tax_broad_sheet),
  GET /tax/monthly-history?fiscal_year=&employee_id= (hr.v_monthly_tax_history),
  GET /tax/certificates?fiscal_year= (hr.v_yearly_tax_certificate),
  GET /tax/assessment?fiscal_year= (hr.v_tax_assessment).
  Year closing: POST /tax/years/{fy}/close (approve; timeout 300 s) ->
  hr.close_tax_year; returns per-employee differences and the receivables / payables
  created.
  Employee: GET /me/tax/profile?fiscal_year=, PUT /me/tax/profile (own, open year),
  GET /me/tax/certificate?fiscal_year=, GET /me/tax/history?fiscal_year=.

E. Backend tests (each builds its own data in a rolled-back transaction)
  test_b125_salary_stmt  a finalised run's statement shows masked accounts and comments;
                         full-accounts needs approve and writes a reveal row; the full
                         numbers do not appear in captured logs.
  test_b126_lunch        the 22 / 20 example returns 400000 with both day counts.
  test_b127_da_rates     overlapping DA rates give the database message.
  test_b128_ta_flow      an employee drafts and submits a bill via /me; three different
                         users submit, check and approve; above claimed gives 422.
  test_b129_ta_advance   approving Tk 10,000 with an open Tk 6,000 advance recovers it and
                         creates a Tk 4,000 payable visible under /payables.
  test_b130_bonus_run    POST /bonus-runs for festival creates a run with only
                         BONUS_FESTIVAL; calculating through /pay-runs gives 1 basic to a
                         full-service employee and 0 to a 4-month one.
  test_b131_lfa          a second LFA run in the same fiscal year pays 0 to the same
                         employee; the LFA list shows one payment.
  test_b132_tax_tables   slabs and rules for a test year are saved by an approver; the
                         calculator gives 6750000 for Tk 10,00,000 with the step 22 test
                         slabs; a non-approver gets 403.
  test_b133_tax_profile  an employee updates their own profile via /me; another employee's
                         profile is not visible to them.
  test_b134_tax_preview  the preview returns exemption, rebate, net tax and monthly TDS
                         consistent with the database function.
  test_b135_tax_reports  broad sheet, monthly history and certificate totals agree for a
                         test employee with two finalised runs.
  test_b136_tax_close    closing the year creates an income_tax payable for an
                         over-deduction; changing that year's slabs afterwards gives 422.

Functional rules
- Every figure comes from the database; no tax or allowance arithmetic in Python.
- Full account numbers are returned only by the approver-only route and never logged.
- Employees act only on their own TA bills and tax profile.

Non-functional rules
- Reports for 5,000 employees in under 2 s; year closing for 5,000 in under 5 minutes.

Acceptance criteria
- backend/tools/test.ps1 passes b01 to b136; ruff check passes.
- db/tools/run_tests.ps1 still passes t01 to t226.

Assumptions
- Steps 30-39 are done. Tax law figures are entered by RAKUB each year. PDFs are step 41.
