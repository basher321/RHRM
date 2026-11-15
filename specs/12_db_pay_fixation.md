# 12 - Pay fixation (M09)

Purpose
Keep every employee's pay grade, step and basic pay as dated, approved history:
initial pay, annual increments, promotion fixation, national pay scale change,
selection grade, time scale and punishment reductions. Show current pay on the
employee and pay in the service book.

Scope
Exactly these files:
1. db/migrations/012_pay_fixation.sql - everything in Contract; ends with
   SELECT hr.assert_rls_conventions().
2. db/seed/012_pay_parameters.sql - parameters below. Safe to run twice.
3. db/seed/sample/112_sample_pay.sql - SAMPLE issued fixations (initial + some
   increments + one promotion) for every sample employee. Safe to run twice.
4. db/tests/t96..t104 - one file per acceptance criterion.
No payroll run, allowances or deductions (step 21).

Contract
All tables: uuid id PK, created_at, updated_at, standard triggers, default privileges
(no DELETE for rakub_app), RLS per CLAUDE.md. Resource: pay_fixation. Money in
poisha BIGINT. Integer arithmetic only.

Parameters (functional, effective 2000-01-01): increment_month = 7, increment_day = 1,
increment_min_service_months = 6, promotion_fixation_rule = 'next_above' (text).

A. hr.pay_fixation_batches
  batch_code TEXT UNIQUE NOT NULL, batch_kind TEXT NOT NULL CHECK (batch_kind IN
     ('annual_increment','national_pay_scale','other')),
  run_date DATE NOT NULL, description TEXT NULL,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','issued','cancelled')),
  created_by uuid NOT NULL DEFAULT hr.current_user_id(), issued_by uuid NULL, issued_at timestamptz NULL.
  Transitions draft->issued, draft->cancelled. Issuing needs pay_fixation 'approve' by
  a user other than created_by and issues every draft fixation in the batch in one
  transaction (cancelling a batch cancels its draft fixations).

B. hr.pay_fixations
  employee_id NOT NULL, batch_id uuid NULL -> hr.pay_fixation_batches,
  pay_grade_id NOT NULL -> hr.pay_grades, step_no SMALLINT NOT NULL,
  basic_poisha BIGINT NOT NULL, personal_pay_poisha BIGINT NOT NULL DEFAULT 0 CHECK (>= 0),
  fixation_kind TEXT NOT NULL CHECK (fixation_kind IN ('initial','annual_increment',
     'promotion','national_pay_scale','selection_grade','time_scale',
     'punishment_reduction','punishment_restoration','correction','other')),
  source_promotion_order_id uuid NULL -> hr.promotion_orders,
  source_punishment_id uuid NULL -> hr.punishments,
  source_appointment_id uuid NULL -> hr.appointments,
  order_no TEXT NULL, order_date DATE NULL, effective_from DATE NOT NULL,
  effective_to DATE NULL, remarks TEXT NULL,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','issued','cancelled')),
  created_by uuid NOT NULL DEFAULT hr.current_user_id(), issued_by uuid NULL, issued_at timestamptz NULL.
  Rules (trigger): (pay_grade_id, step_no) must exist in hr.pay_grade_steps and
  basic_poisha must equal that step's basic; fixation_kind 'promotion' needs
  source_promotion_order_id, 'punishment_reduction' needs source_punishment_id.
  EXCLUDE: issued rows of the same employee never overlap (WHERE status = 'issued').
  Transitions draft->issued, draft->cancelled; issued and cancelled never change,
  except that issuing a newer fixation sets effective_to = new effective_from - 1 on
  the previous open issued row (system side effect).
  A single fixation (no batch) is issued by a user with pay_fixation 'approve' other
  than created_by. Fixations in a batch are issued only through the batch.
  At most one draft per employee per effective_from (unique where status = 'draft').

C. Current pay
  ALTER hr.employees ADD current_pay_grade_id uuid NULL -> hr.pay_grades,
  current_step_no SMALLINT NULL, current_basic_poisha BIGINT NULL,
  current_personal_pay_poisha BIGINT NULL.
  CREATE OR REPLACE hr.refresh_employee_current so it also sets these from the issued
  fixation valid on p_as_of (for a separated employee: the last one). Issuing a
  fixation calls it for that employee.
  hr.pay_on(p_employee_id uuid, p_date DATE) RETURNS hr.pay_fixations (issued row
  valid on that date).

D. Proposal functions (each creates DRAFT fixations only; each needs pay_fixation
   'create'; SET search_path = hr, pg_temp)
  hr.propose_initial_fixation(p_employee_id uuid, p_grade_no SMALLINT,
     p_step_no SMALLINT DEFAULT 1, p_effective_from DATE DEFAULT NULL) RETURNS uuid -
     current pay scale; effective_from defaults to the employee's joining_date;
     fails if the employee already has an issued fixation.
  hr.propose_promotion_fixation(p_promotion_order_id uuid) RETURNS uuid - order must
     be 'joined'; new grade = the to_designation's default_grade_no (error if NULL);
     step per promotion_fixation_rule 'next_above': the lowest step whose basic is
     greater than the basic valid on the day before joined_on, or step 1 if the new
     grade's start is higher; if the current basic is at or above the new grade's
     maximum, the top step plus personal pay for the difference;
     effective_from = joined_on.
  hr.propose_punishment_fixation(p_punishment_id uuid, p_grade_no SMALLINT,
     p_step_no SMALLINT) RETURNS uuid - punishment must be issued and of kind
     reduction_lower_scale or reduction_lower_grade; the target basic must be lower
     than the current basic; effective_from = punishment effective_from.
  hr.run_annual_increments(p_increment_date DATE, p_dry_run BOOLEAN DEFAULT true)
     RETURNS TABLE (employee_id, from_step, to_step, from_basic_poisha,
     to_basic_poisha, outcome TEXT). p_increment_date must be the increment month/day
     from the parameters. For every employee with an issued fixation valid the day
     before, outcome is one of:
       'increment'      status kind active on the date, service since joining_date
                        >= increment_min_service_months, a higher step exists, not
                        withheld -> to_step = from_step + 1
       'at_max'         already on the top step
       'withheld'       an issued punishment 'withholding_increment' with
                        effective_from <= p_increment_date has not yet used up its
                        increments_withheld (count earlier increment dates on or
                        after its effective_from)
       'short_service'  less than the minimum service
       'not_active'     status kind suspended, prl or separated
       'already_done'   an issued or draft annual_increment exists with this
                        effective_from
     When p_dry_run is false: creates one draft batch 'INC-<yyyy>' (error if one
     already exists for that date) with a draft fixation for each 'increment' row,
     effective_from = p_increment_date. Needs pay_fixation 'create'.
  hr.pay_scale_mappings: from_scale_id, from_grade_no, from_step_no, to_scale_id,
     to_grade_no, to_step_no, UNIQUE (from_scale_id, from_grade_no, from_step_no, to_scale_id).
  hr.propose_pay_scale_change(p_to_scale_id uuid, p_effective_from DATE) RETURNS TABLE
     (employee_id, outcome TEXT) - creates a draft batch of kind national_pay_scale
     with one draft fixation per employee whose current step has a mapping; outcome
     'mapped' or 'no_mapping' (no fixation created). Needs pay_fixation 'create'.

E. Views (security_invoker)
  hr.v_pay_fixation_sheet: issued fixations with employee, kind, grade, step, basic in
  taka text, previous basic, increase, order_no, effective_from.
  hr.v_due_increments: active employees with current pay, next increment date (the
  next 1 July after today), next step and basic, and an eligibility note
  ('at max', 'short service', 'withheld', 'eligible').
  hr.v_joined_promotions_without_fixation: joined promotion orders with no issued or
  draft promotion fixation.
  CREATE OR REPLACE hr.v_service_book (and hr.service_book): add columns grade_no,
  step_no, basic_poisha valid on each event_date; add event_kind 'pay_fixation' rows
  for issued fixations ('Annual increment to step 5, Tk 26,760'). All other columns
  and rows unchanged.

F. Access
  RLS on batches: SELECT for pay_fixation 'view'; writes need create/approve.
  RLS on fixations and mappings: fixations SELECT when can_see_employee and
  pay_fixation 'view', or the employee's own rows (self-service sees own pay
  history, issued rows only).

Functional rules
- Basic pay is always a real step of a pay scale; any protected difference is
  personal pay.
- Only issued fixations count; drafts never change current pay.
- Maker and checker differ for single fixations and batches.
- The increment run is repeatable and never creates duplicates.
- Nothing is deleted.

Edge cases
- A fixation with a basic that is not the step's basic -> rejected.
- Two issued fixations overlapping -> rejected (the previous one is closed by the
  system when a newer one is issued).
- Increment for an employee on the top step -> 'at_max'.
- Increment for an employee who joined on 2025-02-01, run on 2025-07-01 -> 'short_service'.
- withholding_increment of 2 from 2024-08-01 -> 'withheld' on 2025-07-01 and
  2026-07-01, 'increment' on 2027-07-01.
- Second non-dry run for the same date -> error; a dry run still reports
  'already_done' rows.
- Promotion to a designation with no default grade -> clear error.
- Punishment fixation to a higher basic -> rejected.
- run_annual_increments with a date that is not 1 July -> rejected.

Non-functional rules
- run_annual_increments (dry run) over 5,000 employees in under 3 s.

Acceptance criteria (run as rakub_app; tests build their own data inside
BEGIN ... ROLLBACK; app.user_id switches between maker and checker)
t96_fixation_rules   A wrong basic fails; a draft does not change current pay; the
                     maker cannot issue; a checker issues and current_basic_poisha
                     updates; issuing a newer one closes the older one the day before.
t97_initial          propose_initial_fixation (grade 9, step 1) gives a draft of
                     2200000 poisha; a second proposal after issue fails.
t98_increment_run    For grade 9 step 2 (2310000) on 2025-07-01 the dry run shows
                     to_step 3 and 2426000; a 2025-02-01 joiner shows short_service;
                     a top-step employee at_max; a suspended one not_active; the real
                     run creates batch INC-2025 with drafts; issuing the batch updates
                     current pay; a second real run fails; date 2025-06-30 fails.
t99_withheld         With withholding_increment 2 from 2024-08-01: 2025-07-01 and
                     2026-07-01 are 'withheld', 2027-07-01 is 'increment'.
t100_promotion_fix   Basic 3023000 promoted to a grade-9 designation fixes at step 8,
                     3099000; a designation with no default grade raises a clear error;
                     the promotion appears in v_joined_promotions_without_fixation
                     until a fixation exists.
t101_punish_fix      A reduction to a lower basic creates a draft; to a higher basic
                     fails; a censure punishment cannot be used.
t102_service_book    hr.service_book shows grade, step and basic on each event and a
                     pay_fixation row with readable text.
t103_scale_change    With a test new scale and mappings for two steps,
                     propose_pay_scale_change creates 2 drafts and reports 1 no_mapping.
t104_due_list        v_due_increments shows next 1 July, next step and the right
                     eligibility note for eligible, at-max and withheld employees.
Each test prints 'OK tNN_name' when it passes and raises an error naming the test
when it fails.

Assumptions
- Steps 01-11 are applied and tests t01-t95 pass.
- Increment eligibility for suspended and PRL staff, and the promotion fixation rule,
  are to be confirmed by RAKUB; both are parameters or easily changed functions.
- Pay letters (NP / IN / PR) are generated by the backend report step.
