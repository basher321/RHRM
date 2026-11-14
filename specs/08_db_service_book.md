# 08 - Service book (M03)

Purpose
Record the remaining service events - suspension, charge sheet and decision,
punishment, separation, PRL and retirement - and present every event of an employee's
career in one service book, including legacy entries typed from the paper book.

Scope
Exactly these files:
1. db/migrations/008_service_book.sql - everything in Contract; ends with
   SELECT hr.assert_rls_conventions().
2. db/seed/sample/108_sample_service_events.sql - a few SAMPLE suspensions, charge
   sheets, punishments, separations and legacy entries for sample employees. Safe to
   run twice.
3. db/tests/t62..t70 - one file per acceptance criterion.
No pay columns (step 12), no audit observation registers (step 17).

Contract
All new order-type tables follow step 07 Part B (created_by, issued_by, issued_at,
order_no from hr.next_number('office_order_no') when not given, order_date,
letter_document_id, cancel_reason, comments; checked status transitions; final
statuses never change; draft->issued needs 'approve' on the resource by a user other
than created_by). RLS as in CLAUDE.md (TO rakub_app, rakub_report + owner_all);
SELECT when hr.can_see_employee(employee_id); INSERT/UPDATE also need the resource
permission. Side effects run in SECURITY DEFINER functions owned by rakub_owner that
check the caller's permission first, then call hr.refresh_employee_current.

A. Posting nature
  ALTER hr.employee_postings ADD appointment_nature TEXT NOT NULL DEFAULT 'substantive'
  CHECK (appointment_nature IN ('substantive','officiating','current_charge','additional_charge')).
  ADD charge_of_post_id uuid NULL -> hr.posts (the post held in charge, for
  current/additional charge). CHECK: charge_of_post_id required for current_charge and
  additional_charge, NULL otherwise.

B. hr.suspensions (resource disciplinary_cases)
  employee_id NOT NULL, charge_sheet_id uuid NULL -> hr.charge_sheets,
  reason TEXT NOT NULL, effective_from DATE NOT NULL,
  subsistence_bps INTEGER NOT NULL DEFAULT 5000 CHECK (subsistence_bps BETWEEN 0 AND 10000),
  revoke_order_no TEXT NULL, revoked_on DATE NULL,
  revoke_outcome TEXT NULL CHECK (revoke_outcome IN ('reinstated','reinstated_full_pay','separated')),
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','issued','revoked','cancelled')).
  Transitions: draft->issued, draft->cancelled, issued->revoked.
  On issue: employee status kind must be 'active'; no open transfer/promotion order;
  insert status row 'suspended' from effective_from (closing the previous status row).
  On revoke (revoked_on >= effective_from, revoke_outcome required): for
  'reinstated' / 'reinstated_full_pay' insert status 'employed' from revoked_on; for
  'separated' a separation must already be issued with effective_date = revoked_on.
  At most one issued suspension per employee (partial unique index).

C. hr.charge_sheets (resource disciplinary_cases)
  employee_id NOT NULL, allegations TEXT NOT NULL,
  source TEXT NOT NULL CHECK (source IN ('audit_part1','special_audit','complaint','icc','other')),
  source_ref TEXT NULL, reply_due_date DATE NULL, reply_received_on DATE NULL,
  inquiry_officer_id uuid NULL -> hr.employees, inquiry_report_on DATE NULL,
  decision TEXT NULL CHECK (decision IN ('exonerated','warning','punished','withdrawn')),
  decision_on DATE NULL, decision_order_no TEXT NULL,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','issued',
     'reply_received','under_inquiry','decided','cancelled')).
  Transitions: draft->issued, draft->cancelled, issued->reply_received,
  issued->under_inquiry, issued->decided, reply_received->under_inquiry,
  reply_received->decided, under_inquiry->decided.
  Rules: inquiry_officer_id <> employee_id; reply_received needs reply_received_on;
  decided needs decision, decision_on and decision_order_no; decision 'punished'
  requires at least one issued punishment linked to this charge sheet before (or in
  the same transaction as) the move to decided - enforce with a DEFERRABLE INITIALLY
  DEFERRED constraint trigger.

D. hr.punishments (resource disciplinary_cases)
  employee_id NOT NULL, charge_sheet_id uuid NULL -> hr.charge_sheets,
  punishment_kind TEXT NOT NULL CHECK (punishment_kind IN ('censure',
     'withholding_increment','withholding_promotion','recovery_from_pay',
     'reduction_lower_scale','reduction_lower_grade','reduction_lower_post',
     'compulsory_retirement','removal','dismissal')),
  severity TEXT GENERATED ALWAYS AS (CASE WHEN punishment_kind IN ('censure',
     'withholding_increment','withholding_promotion','recovery_from_pay')
     THEN 'minor' ELSE 'major' END) STORED,
  effective_from DATE NOT NULL, effective_to DATE NULL,
  increments_withheld SMALLINT NULL CHECK (increments_withheld > 0),
  recovery_amount_poisha BIGINT NULL CHECK (recovery_amount_poisha > 0),
  details TEXT NULL,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','issued','cancelled')).
  Transitions: draft->issued, draft->cancelled.
  CHECKs: withholding_increment needs increments_withheld; recovery_from_pay needs
  recovery_amount_poisha; major punishments need charge_sheet_id.

E. hr.separations (resource service_events)
  employee_id NOT NULL, separation_kind TEXT NOT NULL CHECK (separation_kind IN
     ('resigned','retired','self_retired','terminated','force_terminated',
      'dismissed','removed','deceased')),
  effective_date DATE NOT NULL, reason TEXT NULL,
  punishment_id uuid NULL -> hr.punishments, date_of_death DATE NULL,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','issued','cancelled')).
  Transitions: draft->issued, draft->cancelled.
  At most one issued separation per employee (partial unique index).
  Rules: dismissed / removed need an issued punishment of kind dismissal / removal;
  deceased needs date_of_death = effective_date; no open transfer or promotion order.
  Status code used = separation_kind, except 'removed' -> 'dismissed' and
  'deceased' -> 'deceased' (both exist in step 03).
  On issue: close the current posting with effective_to = effective_date - 1 (if it
  started before effective_date), close the current status row, insert the status row
  from effective_date, revoke any issued suspension with outcome 'separated'.

F. Last office after separation
  CREATE OR REPLACE hr.refresh_employee_current: when no posting is valid on p_as_of
  and the employee has a status of kind 'separated', keep current_office_id,
  current_department_id, current_designation_id and current_post_id from the
  employee's last posting. Everything else unchanged.

G. PRL and retirement job
  hr.apply_prl_and_retirement(p_as_of DATE DEFAULT current_date) RETURNS TABLE
  (employee_id uuid, action TEXT). For employees with status kind 'active' or
  'suspended' and prl_start_date <= p_as_of: insert status 'prl' from prl_start_date
  (action 'prl'). For employees with status kind 'prl' and retirement_date < p_as_of:
  create and issue a separation of kind 'retired' with effective_date =
  retirement_date + 1 (action 'retired'), created_by and issued_by = the system user
  'superadmin' (this job is exempt from the maker-checker rule; the row records
  comments 'system: PRL/retirement job'). Idempotent. SECURITY DEFINER; EXECUTE to
  rakub_app only for users with 'edit' on service_events (checked inside).

H. hr.service_book_legacy (resource service_events)
  employee_id NOT NULL, event_date DATE NOT NULL, particulars TEXT NOT NULL,
  office_text TEXT NULL, post_text TEXT NULL, designation_text TEXT NULL,
  appointment_nature TEXT NULL (same list as A), pay_text TEXT NULL,
  order_no TEXT NULL, remarks TEXT NULL, source_page TEXT NULL (paper book page ref).
  Legacy rows must have event_date before the first posting's effective_from.

I. Service book view and function
  hr.v_service_book (security_invoker): one row per event, columns employee_id,
  event_date, event_kind (legacy, appointment, transfer, promotion, posting_correction,
  charge, suspension, suspension_revoked, charge_sheet, charge_sheet_decision,
  punishment, prl, separation), particulars (readable English text, e.g.
  'Transferred to Bogura Branch as Manager'), office_name, post_name,
  designation_name, appointment_nature, order_no, remarks, sort_key.
  Built from: legacy entries, postings (with source), issued suspensions and
  revocations, issued charge sheets and decisions, issued punishments, PRL status
  rows, issued separations. Draft and cancelled rows never appear.
  hr.service_book(p_employee_id uuid) RETURNS SETOF the view's row type, ordered by
  event_date, sort_key.

Functional rules
- Every event is dated and ordered; the service book is derived, never typed twice
  (except legacy entries for the paper period).
- Disciplinary records are only visible to users who can see the employee and have
  view on disciplinary_cases (add this to SELECT policies of B, C, D).
- A separated employee stays visible to users whose scope covers the last office.
- Nothing is deleted.

Edge cases
- Suspending an employee who is on PRL or already suspended -> rejected.
- Suspension revoked before it started -> rejected.
- Inquiry officer = accused -> rejected.
- Charge sheet decided 'punished' with no punishment -> rejected at commit.
- Dismissal separation without a dismissal punishment -> rejected.
- Second separation for the same employee -> rejected.
- Separation while a transfer order is open -> rejected.
- Running apply_prl_and_retirement twice for the same date -> second run returns no rows.
- Legacy entry dated after the first RAKUB posting -> rejected.

Non-functional rules
- hr.service_book for one employee with 40 events returns in under 50 ms.
- hr.assert_rls_conventions() passes at the end of migration 008.

Acceptance criteria (run as rakub_app; tests build their own data inside
BEGIN ... ROLLBACK; app.user_id switches between maker, checker and office users)
t62_posting_nature   Default nature is substantive; current_charge without
                     charge_of_post_id fails; officiating posting inserts.
t63_suspension       Maker cannot issue; checker issues -> status 'suspended';
                     transfer issue for that employee now fails; revoke with
                     'reinstated' restores 'employed'; second issued suspension fails.
t64_charge_sheet     Inquiry officer = accused fails; a valid path issued ->
                     reply_received -> under_inquiry -> decided works; 'decided'
                     without decision_order_no fails; a decided sheet cannot change.
t65_punishment       withholding_increment without increments_withheld fails;
                     dismissal without charge sheet fails; 'punished' decision without
                     a punishment fails once the deferred check runs (the test uses
                     SET CONSTRAINTS ALL IMMEDIATE); severity is 'minor' for censure.
t66_separation       Resignation issue closes the posting the day before, sets status
                     'resigned', and current_office_id still shows the last office; a
                     user scoped to that office still sees the employee; a second
                     separation fails; separation with an open transfer fails;
                     dismissal without a dismissal punishment fails.
t67_deceased         Deceased with date_of_death <> effective_date fails; a valid one
                     sets status 'deceased'.
t68_prl_job          For an employee born 1966-01-10: apply_prl_and_retirement on
                     2025-01-10 sets 'prl'; on 2026-01-10 creates an issued 'retired'
                     separation effective 2026-01-10; running again returns 0 rows.
t69_service_book     For one employee with legacy entry, appointment, transfer,
                     promotion, suspension + revoke, charge sheet + decision,
                     punishment and separation, hr.service_book returns all events in
                     date order with the expected particulars text; draft rows are absent.
t70_discipline_rls   A user who can see the employee but has no view on
                     disciplinary_cases sees the postings in the service book but no
                     suspension, charge sheet or punishment rows.
Each test prints 'OK tNN_name' when it passes and raises an error naming the test
when it fails.

Assumptions
- Steps 01-07 are applied and tests t01-t61 pass.
- PRL sanction letters and benefits (M19) are a later step; this step only changes status.
- The backend scheduler (later step) calls hr.apply_prl_and_retirement and
  hr.refresh_employee_current every night.
