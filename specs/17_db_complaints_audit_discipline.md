# 17 - Complaints, audit observations and disciplinary registers (M15, M24)

Purpose
Track audits and the observations or complaints raised from them, classify each by
the ICC three-part rule, run show cause and responses, turn Part 1 cases into charge
sheets, and produce the audit and disciplinary registers named in the specification.

Scope
Exactly these files:
1. db/migrations/017_discipline_audit.sql - everything in Contract; ends with
   SELECT hr.assert_rls_conventions().
2. db/seed/017_audit.sql - number sequences audit_no (prefix 'AUD-', pad 6) and
   show_cause_no (prefix 'SC-', pad 6). Safe to run twice.
3. db/seed/sample/117_sample_audit.sql - SAMPLE audits of each kind, observations in
   every part and status, show causes, responses and liabilities. Safe to run twice.
4. db/tests/t142..t150 - one file per acceptance criterion.
Nothing else.

Contract
All tables: uuid id PK, created_at, updated_at, standard triggers, default privileges
(no DELETE), RLS per CLAUDE.md. Resource: audit_observations (charge sheets stay
disciplinary_cases). Money in poisha.

A. hr.audits
  audit_no TEXT UNIQUE NOT NULL (from hr.next_number('audit_no') when empty),
  audit_kind TEXT NOT NULL CHECK (audit_kind IN ('internal','special','bangladesh_bank',
     'commercial','icc_inspection','other')),
  audited_office_id NOT NULL -> hr.offices, auditor_office_id uuid NULL -> hr.offices,
  auditor_text TEXT NULL, period_from DATE NOT NULL, period_to DATE NOT NULL
  CHECK (period_to >= period_from), report_received_on DATE NOT NULL,
  fiscal_year SMALLINT NOT NULL (trigger: hr.fiscal_year_of(report_received_on)),
  report_document_id uuid NULL, status TEXT NOT NULL DEFAULT 'open'
  CHECK (status IN ('open','closed')), remarks TEXT NULL.
  CHECK: auditor_office_id or auditor_text present. An audit closes only when all its
  observations are in a final status.

B. hr.audit_observations
  audit_id uuid NULL -> hr.audits, source_kind TEXT NOT NULL CHECK (source_kind IN
  ('audit_para','complaint')), para_no TEXT NULL,
  raised_by_kind TEXT NOT NULL CHECK (raised_by_kind IN ('hrd','icc','mvc','lad_1',
     'gm_office','div_audit_office','zm_office','za_office','branch','other')),
  raised_by_office_id NOT NULL -> hr.offices, concerned_office_id NOT NULL -> hr.offices,
  department_text TEXT NULL, title TEXT NOT NULL, description TEXT NOT NULL,
  irregularity_amount_poisha BIGINT NULL CHECK (>= 0),
  icc_part TEXT NULL CHECK (icc_part IN ('part_1','part_2','part_3')),
  classified_by uuid NULL, classified_at timestamptz NULL, reclassify_reason TEXT NULL,
  compliance_date DATE NULL, bilateral_meeting_on DATE NULL, trilateral_meeting_on DATE NULL,
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open','classified',
     'show_cause_issued','reply_received','charge_sheet_proposed','sent_to_hrd',
     'settled','closed_no_objection','dropped')),
  settled_on DATE NULL, settlement_note TEXT NULL,
  created_by uuid NOT NULL DEFAULT hr.current_user_id().
  CHECKs: audit_para needs audit_id and para_no; complaint has no audit_id;
  settled needs settled_on and settlement_note; dropped needs settlement_note.
  UNIQUE (audit_id, para_no) WHERE audit_id IS NOT NULL.
  Classification (open -> classified, sets icc_part) needs audit_observations 'approve'
  and a user other than created_by.
  Transitions by part:
    part_3: classified -> closed_no_objection.
    part_2: classified -> show_cause_issued (system, when a show cause for this
            observation is issued) -> reply_received (system, when replied) ->
            settled (audit_observations 'edit').
    part_1: classified -> charge_sheet_proposed (system, when the first charge sheet is
            proposed from it) -> sent_to_hrd ('approve', not created_by; at least one
            linked charge sheet) -> settled (only when every linked charge sheet has
            status 'decided' or 'cancelled').
    any non-final status -> dropped ('approve', note required).
  Reclassification part_2 -> part_1 is allowed from show_cause_issued or
  reply_received when the latest show cause decision is 'not_satisfactory'; it needs
  'approve' and reclassify_reason and moves the status back to 'classified'.
  Final statuses: settled, closed_no_objection, dropped.

C. hr.observation_persons
  observation_id NOT NULL, employee_id NOT NULL,
  person_role TEXT NOT NULL CHECK (person_role IN ('responsible','concerned','witness')),
  liability_amount_poisha BIGINT NULL CHECK (> 0), liability_recovered_poisha BIGINT NOT NULL DEFAULT 0
  CHECK (liability_recovered_poisha >= 0), remarks TEXT NULL,
  UNIQUE (observation_id, employee_id).
  CHECK (liability_recovered_poisha <= COALESCE(liability_amount_poisha, 0)).

D. hr.observation_responses (no updated_at; rows never change)
  observation_id NOT NULL, response_level TEXT NOT NULL CHECK (response_level IN
  ('branch','controlling_authority','division','head_office')), response_text TEXT NOT NULL,
  responded_on DATE NOT NULL, responded_by uuid NOT NULL DEFAULT hr.current_user_id().
  The responder must see the observation; 'branch' responses need the concerned office
  in the responder's scope.

E. hr.show_causes
  show_cause_no TEXT UNIQUE NOT NULL (from hr.next_number('show_cause_no') when empty),
  observation_id uuid NULL -> hr.audit_observations,
  to_employee_id uuid NULL -> hr.employees, to_office_id uuid NULL -> hr.offices,
  CHECK (num_nonnulls(to_employee_id, to_office_id) = 1),
  subject TEXT NOT NULL, details TEXT NOT NULL, issue_date DATE NULL, reply_due_date DATE NULL,
  reply_text TEXT NULL, reply_received_on DATE NULL,
  decision TEXT NULL CHECK (decision IN ('satisfactory','not_satisfactory')),
  decision_note TEXT NULL, decided_by uuid NULL,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','issued','replied','decided','cancelled')),
  created_by uuid NOT NULL DEFAULT hr.current_user_id(), issued_by uuid NULL, issued_at timestamptz NULL.
  Transitions: draft->issued ('approve', not created_by; sets issue_date default today
  and reply_due_date required), draft->cancelled, issued->replied (reply_text and
  reply_received_on required; by the addressed employee's own user, or by a user
  whose scope covers to_office_id, or audit_observations 'edit'), replied->decided
  ('approve'; decision required). decided and cancelled never change.
  When observation_id is set: the observation must be part_2 (or part_1 for an
  optional pre-charge show cause); issue / reply move the observation status as in B.

F. Link to charge sheets
  ALTER hr.charge_sheets ADD observation_id uuid NULL -> hr.audit_observations.
  hr.propose_charge_sheet_from_observation(p_observation_id uuid, p_employee_id uuid,
  p_allegations TEXT) RETURNS uuid - observation must be part_1 and in classified or
  charge_sheet_proposed; the employee must be in hr.observation_persons for it;
  creates a DRAFT charge sheet with source 'special_audit' when the audit kind is
  'special', else 'audit_part1', source_ref = audit_no || ' para ' || para_no (or the
  observation title for complaints), observation_id set. Needs disciplinary_cases
  'create'. Moves the observation to charge_sheet_proposed.

G. Reports (functions and views; security_invoker views)
  hr.v_internal_audit_register: audit, branch/office, period, para, title,
  description, and the latest response text at each level as separate columns
  (branch_answer, controlling_authority_comment, division_ho_comment).
  hr.v_part1_special_objections: part_1 observations with branch, zone
  (hr.office_of_level), report received date, audit kind and period, irregularity,
  charged employees (name, designation, office), their prl_start_date, sent-to-HRD
  date, dealing officer (created_by name), comments.
  hr.bb_audit_report(p_month DATE) RETURNS TABLE (office, fy_opening_reports,
  fy_opening_paras, unsettled_at_month_start, received_in_month, settled_in_month,
  settled_fy_to_date, unsettled_at_month_end, responses_in_month) - for audits of kind
  bangladesh_bank, per audited office; fiscal year of p_month; a para counts as settled
  in the month of settled_on (or closed status date for part_3).
  hr.v_commercial_audit_register: commercial audit paras with department,
  irregularity, compliance date and meeting dates.
  hr.v_retired_liabilities: observation_persons with liability whose employee has
  status kind 'prl' or 'separated'; columns branch, audit kind, period, para, title,
  liability, recovered, outstanding.
  hr.v_disciplinary_action_taken: decided charge sheets with employee, office,
  observation (audit no, para) when linked, decision, punishments (kinds as text),
  decision order.

H. Access
  audits: SELECT when audit_observations 'view' and (can_see_office(audited_office_id)
  or can_see_office(auditor_office_id)); writes need 'create'/'edit'.
  observations, persons, responses: SELECT when audit_observations 'view' and
  (can_see_office(concerned_office_id) or can_see_office(raised_by_office_id)).
  show_causes: SELECT when (audit_observations 'view' and (can_see_office(to_office_id)
  or can_see_employee(to_employee_id))) or to_employee_id = hr.current_employee_id().
  Employees never see observations, persons or responses through self-service.

Functional rules
- Every observation ends in one of: settled, closed_no_objection, dropped.
- Part 1 cases reach HRD only with at least one charge sheet, and settle only when
  all their charge sheets are decided.
- Show causes are issued by a second person; replies are recorded once.
- Liabilities never show negative outstanding.
- Nothing is deleted.

Edge cases
- An audit_para without para_no, or a duplicate para_no in the same audit -> rejected.
- The creator classifying their own observation -> rejected.
- part_3 going to show_cause_issued -> rejected.
- sent_to_hrd with no charge sheet -> rejected.
- Settling a part_1 case with a charge sheet still 'issued' -> rejected.
- Reclassifying part_2 -> part_1 after a 'satisfactory' decision -> rejected.
- A show cause addressed to both an employee and an office -> rejected.
- Proposing a charge sheet for an employee not listed on the observation -> rejected.
- Recovered more than the liability -> rejected.
- Closing an audit with an open observation -> rejected.

Non-functional rules
- hr.bb_audit_report for 400 branches returns in under 1 s.

Acceptance criteria (run as rakub_app; tests build their own data inside
BEGIN ... ROLLBACK; app.user_id switches between maker, ICC approver, branch user and
employee)
t142_audits         audit_no is filled; fiscal_year follows report_received_on; a
                    duplicate para_no fails; closing an audit with an open observation fails.
t143_classify       The creator cannot classify; part_3 closes with no objection;
                    part_3 -> show_cause_issued fails.
t144_part2_flow     A part_2 observation: issuing a show cause (second user) moves it to
                    show_cause_issued; the addressed employee replies (reply_received);
                    a 'not_satisfactory' decision allows reclassification to part_1 with
                    a reason; after 'satisfactory' reclassification fails; settle works.
t145_part1_flow     propose_charge_sheet_from_observation creates a draft charge sheet
                    with observation_id and source 'audit_part1'; for an unlisted
                    employee it fails; sent_to_hrd needs approve; settle fails while the
                    charge sheet is 'issued' and works once it is 'decided'.
t146_responses      Responses at three levels appear in v_internal_audit_register in
                    their own columns; a branch user outside the concerned office
                    cannot add a branch response.
t147_bb_report      For one branch in November 2026 with 3 paras unsettled at month
                    start, 2 received and 1 settled in the month: unsettled_at_month_end
                    = 4 and settled_in_month = 1.
t148_liabilities    A PRL employee with a liability appears in v_retired_liabilities
                    with the outstanding amount; an active one does not; recovered
                    above liability fails.
t149_action_taken   A decided charge sheet linked to an observation with a punishment
                    appears in v_disciplinary_action_taken with the audit number, para
                    and punishment kind.
t150_access         A branch user sees observations of their branch only; a user
                    without audit_observations 'view' sees none; an employee sees the
                    show cause addressed to them and no observation.
Each test prints 'OK tNN_name' when it passes and raises an error naming the test
when it fails.

Assumptions
- Steps 01-16 are applied and tests t01-t141 pass.
- Recovery of liabilities from pay or final settlement is linked in steps 18-21.
