# 10 - ACR / APA (M07)

Purpose
Run the Annual Confidential Report process: category forms, the request -> self part
-> rating -> countersigning -> HR mark check -> employee acceptance -> final workflow,
rater replacement, marks and score bands, due lists, and ACR averages for promotion.

Scope
Exactly these files:
1. db/migrations/010_acr.sql - everything in Contract; ends with
   SELECT hr.assert_rls_conventions().
2. db/seed/010_acr.sql - 9 provisional form templates with 25 items each, score bands,
   parameter acr_years_for_promotion = 5 (functional, integer). Safe to run twice.
3. db/seed/sample/110_sample_acrs.sql - SAMPLE ACRs for sample employees in different
   statuses, including several final years for one employee. Safe to run twice.
4. db/tests/t80..t88 - one file per acceptance criterion.
Nothing else.

Contract
All tables: uuid id PK, created_at, updated_at, standard triggers, default privileges
(no DELETE for rakub_app), RLS per CLAUDE.md. Marks are integers x100 (4 marks = 400).

A. Forms (resource acr)
  hr.acr_form_templates: template_code TEXT UNIQUE NOT NULL,
  category TEXT NOT NULL CHECK (category IN ('officer_ho','officer_field_zm_manager',
     'officer_field_other','officer_zao','officer_audit','officer_other',
     'staff_ho','staff_field','staff_other')),
  version SMALLINT NOT NULL, name_en TEXT NOT NULL, name_bn TEXT NULL,
  is_provisional BOOLEAN NOT NULL DEFAULT true, is_active BOOLEAN NOT NULL DEFAULT true,
  UNIQUE (category, version); at most one active template per category.
  A template that is used by any ACR cannot have items added or changed (trigger).
  hr.acr_form_items: template_id NOT NULL, item_code TEXT NOT NULL,
  label_en TEXT NOT NULL, label_bn TEXT NULL,
  max_marks_x100 INTEGER NOT NULL CHECK (max_marks_x100 > 0), sort_order SMALLINT NOT NULL,
  UNIQUE (template_id, item_code).
  View hr.v_acr_template_totals: template, item count, total max marks.
  RLS: templates and items readable by every signed-in role (TO rakub_app,
  rakub_report USING true); writes need acr 'edit'.

B. Score bands
  hr.acr_score_bands: band_code TEXT UNIQUE NOT NULL, name_en TEXT NOT NULL,
  name_bn TEXT NULL, min_x100 INTEGER NOT NULL, max_x100 INTEGER NOT NULL,
  is_adverse BOOLEAN NOT NULL DEFAULT false, CHECK (0 <= min_x100 AND min_x100 <= max_x100
  AND max_x100 <= 10000); bands must not overlap (EXCLUDE on int4range).
  Seed: outstanding 9500-10000, very_good 8500-9499, good 6100-8499,
  average 4100-6099, below_average 0-4099 (is_adverse).
  hr.acr_band_for(p_score_x100 INTEGER) RETURNS hr.acr_score_bands.

C. hr.acrs (resource acr)
  employee_id NOT NULL, acr_year SMALLINT NOT NULL, period_from DATE NOT NULL,
  period_to DATE NOT NULL, template_id NOT NULL -> hr.acr_form_templates,
  office_id NOT NULL -> hr.offices (office served during the period),
  rater_employee_id NOT NULL -> hr.employees,
  countersigner_employee_id uuid NULL -> hr.employees,
  due_date DATE NOT NULL, self_data jsonb NOT NULL DEFAULT '{}',
  self_submitted_at, rated_at, countersigned_at, marks_checked_at, employee_response_at,
  finalised_at timestamptz NULL,
  employee_response_note TEXT NULL, rater_comment TEXT NULL, countersigner_comment TEXT NULL,
  total_score_x100 INTEGER NULL, band_code TEXT NULL, is_adverse BOOLEAN NULL,
  status TEXT NOT NULL DEFAULT 'requested' CHECK (status IN ('requested','self_submitted',
     'rated','countersigned','marks_checked','accepted','disputed','final','cancelled')),
  created_by uuid NOT NULL DEFAULT hr.current_user_id().
  CHECKs: period_to >= period_from; extract(year) of both = acr_year;
  rater <> employee; countersigner <> employee and <> rater.
  EXCLUDE: periods of non-cancelled ACRs of the same employee never overlap.
  Trigger: template category must be active; employee must be visible to the creator.

  Workflow (BEFORE UPDATE trigger; who = the current user's linked employee unless HR):
    requested -> self_submitted      by the employee (own record)
    requested -> cancelled           by HR (acr 'edit')
    self_submitted -> rated          by the rater; all items must have rater marks
    rated -> countersigned           by the countersigner; only when one is set;
                                     all items need countersigner marks
    rated -> marks_checked           by HR, only when there is no countersigner
    countersigned -> marks_checked   by HR
    marks_checked -> accepted        by the employee
    marks_checked -> disputed        by the employee; employee_response_note required
    disputed -> marks_checked        by HR (after any HR correction)
    accepted -> final                by HR with acr 'approve'
    final and cancelled never change.
  Each step sets its *_at time. On marks_checked: compute total_score_x100 (see D),
  band_code and is_adverse.
  'HR' means a user with acr 'edit' (or 'approve' for final) who can see the employee.

D. Marks
  hr.acr_item_scores: acr_id NOT NULL, item_id NOT NULL -> hr.acr_form_items,
  entered_by TEXT NOT NULL CHECK (entered_by IN ('rater','countersigner','hr')),
  marks_x100 INTEGER NOT NULL CHECK (marks_x100 >= 0), reason TEXT NULL,
  UNIQUE (acr_id, item_id, entered_by).
  Rules (trigger): marks_x100 <= the item's max; the item belongs to the ACR's
  template; 'rater' rows only by the rater while status is self_submitted;
  'countersigner' rows only by the countersigner while status is rated;
  'hr' rows only by HR while status is rated, countersigned, marks_checked or
  disputed, and reason is required.
  Final mark per item = hr, else countersigner, else rater.
  total_score_x100 = sum of final marks x 10000 / sum of item max marks (integer,
  rounded half up).

E. Rater replacement
  hr.acr_rater_changes (no updated_at): acr_id NOT NULL, role TEXT NOT NULL CHECK
  (role IN ('rater','countersigner')), old_employee_id, new_employee_id NOT NULL,
  reason TEXT NOT NULL, changed_by uuid NOT NULL DEFAULT hr.current_user_id().
  Function hr.replace_acr_rater(p_acr_id uuid, p_role TEXT, p_new_employee_id uuid,
  p_reason TEXT) - HR only; rater allowed while status is requested or
  self_submitted; countersigner allowed until countersigned; writes the change row
  and updates the ACR. Any other change of rater/countersigner columns is rejected.

F. Access (RLS on hr.acrs and hr.acr_item_scores)
  hr.acrs SELECT when: (acr 'view' and can_see_employee(employee_id)) OR employee_id =
  current_employee_id() OR rater_employee_id = current_employee_id() OR
  countersigner_employee_id = current_employee_id().
  hr.acr_item_scores SELECT when: HR as above; OR the user is the rater or
  countersigner of that ACR; OR the user is the employee AND the ACR status is
  marks_checked, accepted, disputed or final.
  INSERT/UPDATE follow the workflow rules above (identity-based for employee, rater
  and countersigner; acr 'edit' for HR). HR create needs acr 'create'.
  Columns total_score_x100, band_code, is_adverse are hidden from the employee until
  marks_checked: expose them to everyone through view hr.v_acr_status (security_invoker)
  which shows NULL for those columns when the viewer is the employee and status is
  before marks_checked.

G. Lists and status
  hr.v_acr_status: one row per ACR with employee, year, period, category, rater,
  countersigner, status, due_date, days_overdue, score columns (masked as in F).
  hr.v_acr_not_filled: status 'requested' and due_date < current_date.
  hr.v_acr_evaluation_due: status self_submitted (waiting for rater) or rated with a
  countersigner (waiting for countersigner), with the person it is waiting for.
  hr.v_acr_without_rating: ACR details without any score columns.

H. Promotion feed
  hr.acr_average(p_employee_id uuid, p_as_of DATE, p_years INTEGER DEFAULT NULL)
  RETURNS TABLE (avg_x100 INTEGER, years_found INTEGER, years_needed INTEGER) -
  average of total_score_x100 of final ACRs whose acr_year is within the last p_years
  calendar years before p_as_of (default hr.param('acr_years_for_promotion')); for a
  year with several ACRs use the period-weighted average for that year.
  ALTER hr.promotion_candidates ADD acr_avg_x100 INTEGER NULL,
  ADD acr_years_found SMALLINT NULL, ADD has_full_acr BOOLEAN NULL.
  CREATE OR REPLACE hr.build_promotion_candidates so new and existing candidates of a
  draft/open cycle get these three values (as of eligibility_date). Eligibility is
  unchanged.

Functional rules
- Marks are integers; totals are integer arithmetic.
- An employee never sees marks before HR has checked them.
- Each actor can act only in their own step; HR cannot rate on behalf of the rater
  (HR corrections are separate 'hr' rows with a reason).
- Every rater or countersigner change is logged with a reason.
- Nothing is deleted.

Edge cases
- Rater = employee, or countersigner = rater -> rejected.
- Two ACRs for the same employee with overlapping periods -> rejected.
- Rater marks above the item max -> rejected.
- Rater submits 'rated' with one item unmarked -> rejected.
- 'rated' -> 'marks_checked' when a countersigner exists -> rejected.
- Employee disputes without a note -> rejected.
- Replacing the rater after rating -> rejected.
- HR correction without a reason -> rejected.
- Changing items of a template already used by an ACR -> rejected.
- An employee with only 3 final ACRs in the last 5 years -> has_full_acr = false.

Non-functional rules
- hr.v_acr_status for 5,000 ACRs returns in under 500 ms for an all-offices user.

Acceptance criteria (run as rakub_app; tests build their own data inside
BEGIN ... ROLLBACK; app.user_id switches between HR, employee, rater and countersigner)
t80_templates       9 active templates; each seeded template totals 10000 (100 marks);
                    a second active template for a category fails; changing an item of
                    a used template fails.
t81_acr_request     HR creates an ACR; rater = employee fails; overlapping period
                    fails; period crossing two years fails.
t82_workflow        Full path requested -> self_submitted -> rated -> countersigned ->
                    marks_checked -> accepted -> final by the right actors; the rater
                    trying to accept fails; the employee trying to rate fails;
                    rated -> marks_checked with a countersigner fails.
t83_marks           Marks above max fail; rated with a missing item fails; total uses
                    hr > countersigner > rater per item; HR row without reason fails;
                    an ACR of 25 items with total raw 92 of 100 gives 9200.
t84_rater_change    Replacing the rater in self_submitted writes a change row; after
                    rated it fails; direct UPDATE of rater_employee_id fails.
t85_confidential    The employee sees no score rows and NULL score columns in
                    v_acr_status before marks_checked, and sees them after; a rater
                    sees only ACRs they rate.
t86_bands           acr_band_for(9200) = very_good; 4000 = below_average with
                    is_adverse true; overlapping bands fail.
t87_due_lists       v_acr_not_filled and v_acr_evaluation_due list exactly the expected
                    ACRs and name who they wait for.
t88_promotion_feed  acr_average over 5 final yearly ACRs (80, 85, 90, 95, 100) returns
                    9000 and years_found 5; build_promotion_candidates fills
                    acr_avg_x100; an employee with 3 years gets has_full_acr false.
Each test prints 'OK tNN_name' when it passes and raises an error naming the test
when it fails.

Assumptions
- Steps 01-09 are applied and tests t01-t79 pass.
- RAKUB supplies its real ACR forms per category; they are loaded as new template
  versions and the provisional ones are deactivated.
- The online APA form screen (frontend) uses self_data for the employee's own part.
