# 38 - Complaints, audit observations and disciplinary registers API
#      (Annex-II items 14 and 23; report items 25 p, r, s)

Purpose
Expose the audit and disciplinary data from database step 17 through the shared list
and workflow patterns, fix the Bangladesh Bank audit report so every column gives both
the number of reports and the number of paras, and let employees reply to show causes
addressed to them.

Scope
Exactly these files:
1. db/migrations/029_bb_audit_report_counts.sql - Contract A; ends with
   SELECT hr.assert_rls_conventions().
2. db/tests/t226.
3. backend/app/routers/audits.py, observations.py, show_causes.py, audit_registers.py,
   me_show_causes.py; matching services and schemas.
4. Changes to backend/app/main.py.
5. backend/tests/test_b101 ... test_b110.
No PDFs (report step).

Contract

A. Database fix (migration 029)
  CREATE OR REPLACE hr.bb_audit_report(p_month DATE) RETURNS TABLE (office_id uuid,
  office_name TEXT, fy_opening_reports INTEGER, fy_opening_paras INTEGER,
  unsettled_start_reports INTEGER, unsettled_start_paras INTEGER,
  received_reports INTEGER, received_paras INTEGER,
  settled_reports INTEGER, settled_paras INTEGER,
  settled_fy_reports INTEGER, settled_fy_paras INTEGER,
  unsettled_end_reports INTEGER, unsettled_end_paras INTEGER,
  responses_reports INTEGER, responses_paras INTEGER).
  Rules: only audits of kind bangladesh_bank, per audited office; a para is settled on
  settled_on (or the date it reached closed_no_objection / dropped); a report is settled
  in the month its last unsettled para is settled; received = report_received_on in the
  month (reports) and their paras; FY opening = unsettled on the first day of the fiscal
  year of p_month; responses = reports / paras with at least one
  hr.observation_responses row dated in the month. The old column names are replaced;
  nothing else uses them.
  SQL test:
  t226_bb_counts   for one branch: 2 reports (3 + 2 paras) unsettled at month start, 1
                   new report with 2 paras received, 1 para of the first report settled and
                   both paras of the second report settled in the month -> unsettled_start
                   2 / 5, received 1 / 2, settled 1 report / 3 paras, unsettled_end 2 / 4.

B. Audits and observations (resource audit_observations) - audits.py, observations.py
  Audits: GET /audits (list pattern; filters audit_kind, audited office_tree,
  fiscal_year, status), GET /audits/{id} (with observation counts by status), POST, PATCH,
  action close; PUT /audits/{id}/report {document_id}.
  Observations: GET /observations (list pattern; filters source_kind, raised_by_kind,
  concerned office_tree, icc_part, status, audit_id), GET /observations/{id} (with
  persons, responses, show causes, linked charge sheets, allowed_actions), POST
  (audit para or complaint), PATCH (while open; dates for compliance and meetings
  allowed later); actions classify {icc_part}, reclassify {reason}, close-no-objection,
  send-to-hrd, settle {settled_on, settlement_note}, drop {settlement_note}.
  Persons: POST /observations/{id}/persons {employee_id, person_role,
  liability_amount_poisha?, remarks}, PATCH /observation-persons/{id}
  {liability_recovered_poisha, remarks, version}.
  Responses: POST /observations/{id}/responses {response_level, response_text,
  responded_on}.

C. Part 1 -> charge sheet
  POST /observations/{id}/propose-charge-sheet {employee_id, allegations} ->
  hr.propose_charge_sheet_from_observation; returns the draft charge sheet (its workflow
  continues on the Step 34 /charge-sheets routes).

D. Show cause (audit_observations) - show_causes.py, me_show_causes.py
  GET /show-causes (list pattern), GET /show-causes/{id}, POST {observation_id?,
  to_employee_id | to_office_id, subject, details, reply_due_date}, PATCH (draft);
  actions issue, record-reply {reply_text, reply_received_on} (for office-addressed show
  causes, by a user whose scope covers that office), decide {decision, decision_note},
  cancel.
  Employee: GET /me/show-causes, POST /me/show-causes/{id}/reply {reply_text}
  (reply_received_on = today).

E. Registers (audit_registers.py)
  GET /audit-registers/internal (hr.v_internal_audit_register),
  GET /audit-registers/part1-special (hr.v_part1_special_objections),
  GET /audit-registers/bangladesh-bank?month= (hr.bb_audit_report, both counts per
  column, plus a totals row),
  GET /audit-registers/commercial (hr.v_commercial_audit_register),
  GET /audit-registers/retired-liabilities (hr.v_retired_liabilities, audit and loan
  rows), GET /audit-registers/action-taken (hr.v_disciplinary_action_taken - needs
  disciplinary_cases 'view'), GET /audit-registers/complaint-show-cause (the 25.p view
  from step 23).
  Each register response lists exactly the columns named in the spec item, in that
  order, with Sl. No. as the row number.

F. Backend tests (each builds its own data in a rolled-back transaction)
  test_b101_audit        create an audit; audit_no returned; closing with an open
                         observation gives the database message.
  test_b102_classify     the creator cannot classify; a second user classifies part_3 and
                         closes with no objection.
  test_b103_part2        part_2: issue a show cause to an employee by a second user, the
                         employee replies via /me, 'not_satisfactory' then reclassify to
                         part_1 with a reason.
  test_b104_part1        part_1: list a person, propose a charge sheet, send to HRD, settle
                         fails until the charge sheet is decided (via /charge-sheets), then
                         settles.
  test_b105_responses    responses at three levels appear in the internal audit register
                         columns; a branch user outside the office cannot add a branch
                         response.
  test_b106_bb_report    the t226 example through the API returns the same counts and a
                         totals row.
  test_b107_commercial   commercial register shows compliance and meeting dates.
  test_b108_liabilities  a PRL employee with a liability and a loan appear in the
                         retired-liabilities register with sources 'audit' and 'loan'.
  test_b109_action_taken a decided charge sheet with punishment and observation link
                         appears; a user without disciplinary_cases view gets 403.
  test_b110_scope        a branch user sees only observations of that branch; an employee
                         sees only show causes addressed to them and no observation.

Functional rules
- Every state change uses the shared action pattern with a version check.
- Registers return the spec's columns in the spec's order.
- Employees only see and reply to their own show causes.

Non-functional rules
- Registers for 400 branches in under 1 s; list pages in under 300 ms.

Acceptance criteria
- db/tools/run_tests.ps1 passes t01 to t226.
- backend/tools/test.ps1 passes b01 to b110; ruff check passes.

Assumptions
- Steps 30-37 are done. Report PDFs come in the report step.
