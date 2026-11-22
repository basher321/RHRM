# 39 - Pay fixation and payroll engine API (Annex-II items 8 and 24)

Purpose
Expose pay fixation (database step 12) and the payroll engine (database steps 21 and
22 engine parts) through the shared list and workflow patterns: components, formulas,
groups, payrolls, entities, bank accounts, cycles, calendars, pay runs with reset,
selective re-run, approval and finalisation, inputs, receivables, payables and
payslips.

Scope
Exactly these files:
1. backend/app/routers/pay_fixation.py, payroll_setup.py, pay_runs.py,
   receivables_payables.py, me_payslips.py; matching services and schemas.
2. Changes to backend/app/db.py (allow a per-route statement timeout override, max
   300000 ms) and backend/app/main.py.
3. backend/tests/test_b111 ... test_b124.
No database migration (if a plan finds a missing database function, stop and ask).
No salary statement, lunch subsidy report, TA bill, bonus run creation or income tax
routes (step 40). No PDFs or bank files (step 41).

Contract

A. Pay fixation (resource pay_fixation) - pay_fixation.py
  GET /pay-fixations (list pattern over hr.v_pay_fixation_sheet plus drafts the user may
  see; filters employee, kind, status, effective_from range), GET /pay-fixations/{id},
  POST (single draft: employee, grade, step, kind, effective_from, personal_pay?,
  order_no?, source ids per kind), PATCH (draft), actions issue, cancel.
  Proposals: POST /pay-fixations/propose-initial {employee_id, grade_no, step_no?,
  effective_from?}, POST /pay-fixations/propose-promotion {promotion_order_id},
  POST /pay-fixations/propose-punishment {punishment_id, grade_no, step_no}.
  Increments: POST /pay-fixations/increment-run {increment_date, dry_run} (timeout
  300 s) - dry run returns the outcome per employee and counts per outcome; a real run
  returns the batch id. Batches: GET /pay-fixation-batches, GET /{id} (with fixations),
  actions issue, cancel.
  Pay scale change: GET / POST / PATCH /pay-scale-mappings; POST
  /pay-fixations/propose-scale-change {to_scale_id, effective_from} -> batch and
  outcomes.
  Lists: GET /pay-fixations/due-increments (hr.v_due_increments), GET
  /pay-fixations/promotions-without-fixation.
  GET /employees/{id}/pay-on?date= -> hr.pay_on.

B. Payrolls, entities, bank accounts (resource payroll_runs) - payroll_setup.py
  Payrolls: list, POST, PATCH; GET /employees/{id}/payroll?date= -> hr.payroll_for
  (shows the 'matches N payrolls' error clearly).
  Pay entities: list, POST, PATCH; employee pay entities: GET / POST / PATCH (close).
  Bank accounts: GET /employees/{id}/bank-accounts (bank, branch, last 4, routing, dates),
  POST {bank_name, branch_name, account_no, routing_no, effective_from} (need_enc_key;
  hr.set_bank_account; the response shows last 4 only; the number is never logged).

C. Components, versions, formulas - payroll_setup.py
  GET /pay-components (hr.v_pay_component_catalogue), GET /{id} (with all versions and
  dependencies), POST {component_code, name, kind, is_taxable, payslip_order,
  report_group?}, PATCH (name, payslip_order, is_taxable, report_group), action
  deactivate.
  Versions: POST /pay-components/{id}/versions {effective_from, calc_type, fixed_poisha?,
  rate_bps?, base_component_code?, formula?, processing_order, frequency, pay_months?,
  rounding_mode, rounding_step_poisha, proration, override_level, min?, max?} (closes the
  open version the day before), PATCH (only a version not yet used by any run).
  Formula help: GET /pay-formulas/variables (hr.formula_variables), POST
  /pay-formulas/check {formula} -> hr.validate_formula (returns referenced names or the
  'invalid formula' message), POST /pay-formulas/try {formula, values} ->
  hr.eval_formula (for testing a formula with sample numbers).

D. Groups and assignments
  Pay groups: list, POST, PATCH; rules: GET / POST / PATCH /pay-groups/{id}/rules;
  components: GET / PUT /pay-groups/{id}/components (overrides only where the version's
  override_level allows).
  Employee components: GET /employees/{id}/pay-components?date= (result of
  hr.employee_components_on with source), POST /employees/{id}/pay-components
  {component_id, override_fixed_poisha?, override_rate_bps?, effective_from, reason},
  PATCH (close with effective_to).

E. Cycles, calendars, runs (pay_runs.py)
  Cycles and calendars: list, POST, PATCH (calendars: period_key, start, end, pay_date).
  Runs: GET /pay-runs (list pattern; filters payroll, calendar, status), GET
  /pay-runs/{id} (hr.v_pay_run_summary row, allowed_actions), POST {payroll_id,
  calendar_id, office_scope_id?, component_codes?}.
  Actions (each with version check; timeout 300 s for calculate, recalculate, finalise):
  calculate, reset, approve, finalise, cancel; POST /pay-runs/{id}/recalculate
  {component_codes} -> hr.recalculate_components.
  Inputs: GET /pay-runs/{id}/inputs, PUT /pay-runs/{id}/inputs (bulk upsert of
  employee_id, component_id, amount_poisha; draft or calculated only), POST
  /pay-runs/{id}/inputs/import (CSV employee_no, component_code, amount_taka with
  dry run / commit; amounts converted to poisha exactly - reject more than 2 decimals).
  Results: GET /pay-runs/{id}/employees (list pattern; filters held, office_tree,
  designation; shows gross, deductions, net, held reason), GET
  /pay-runs/{id}/employees/{employee_id} (all lines with calc notes),
  PATCH /pay-run-employees/{id} {comments, version} (not finalised).
  GET /pay-runs/{id}/exceptions (hr.v_pay_run_exceptions), GET
  /pay-runs/{id}/component-totals.
  Payslip: GET /pay-runs/{id}/payslips/{employee_id} (hr.v_payslip).

F. Receivables and payables (receivables_payables.py; payroll_runs)
  GET /receivables (list pattern; filters employee, kind, status), POST {employee_id,
  receivable_kind, amount_poisha, installment_poisha, start_month, source_ref?, reason},
  actions approve, cancel. GET /payables, POST {employee_id, payable_kind,
  amount_poisha, pay_via, source_ref?, reason}, actions approve, mark-paid {paid_on}
  (pay_via bank or cash only), cancel. GET /employees/{id}/receivables and /payables.

G. Self-service (me_payslips.py)
  GET /me/payslips (finalised runs only, newest first), GET /me/payslips/{run_id},
  GET /me/pay-history (own issued fixations), GET /me/receivables, GET /me/payables.

H. Backend tests (each builds its own data in a rolled-back transaction)
  test_b111_fixation      a single fixation is issued by a second user and the employee's
                          current basic changes; the maker cannot issue.
  test_b112_increment     the increment dry run returns outcomes and counts; the real run
                          creates a batch; issuing the batch updates current pay; a second
                          real run gives the database message.
  test_b113_promo_fix     propose-promotion gives the 'next above' step for the spec
                          example (3023000 -> 3099000); the promotion leaves the
                          without-fixation list.
  test_b114_bank          a bank account is saved encrypted; the response and logs show
                          only the last 4.
  test_b115_formula       check returns names for a valid formula and 'invalid formula' for
                          one with a quote; try evaluates the house-rent example to 2448500.
  test_b116_versions      a new version from a date closes the old one; patching a version
                          used by a run is refused.
  test_b117_groups        eligibility rules and an individual addition show in
                          /employees/{id}/pay-components; an override on a 'none' level
                          component gives 422.
  test_b118_run_flow      create a run, calculate, see summary and lines, reset, calculate
                          again (attempt 2), approve and finalise by a second user.
  test_b119_recalc        after changing HOUSE_RENT, recalculate only HOUSE_RENT; BASIC
                          lines are unchanged.
  test_b120_inputs        inputs CSV dry run flags a bad amount (3 decimals) and an unknown
                          code; commit saves the rest only when there are no errors.
  test_b121_held          an employee without a bank account is held with the reason and
                          gets no postings at finalise.
  test_b122_recv_pay      a salary advance receivable is recovered over two runs; a payable
                          with pay_via bank is marked paid manually.
  test_b123_payslip       the payslip lists lines in payslip order with totals; an employee
                          sees their own payslip via /me only after finalisation.
  test_b124_scope         a zone user sees only the zone's run employees; a user without
                          payroll_runs view gets 403.

Functional rules
- Pay is never calculated in Python; every figure comes from the database.
- Every state change uses the shared action pattern with a version check.
- Bank account numbers are never logged or returned in full here.
- Long operations use the 300-second timeout only on their own routes.

Non-functional rules
- Calculate for 5,000 employees through the API in under 90 s; run lists in under 300 ms.

Acceptance criteria
- backend/tools/test.ps1 passes b01 to b124; ruff check passes.
- db/tools/run_tests.ps1 still passes t01 to t226.

Assumptions
- Steps 30-38 are done. Salary statement, TA, bonus and tax APIs are step 40; payslip
  PDFs and bank files are step 41.
