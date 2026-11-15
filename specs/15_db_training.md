# 15 - Training (M11)

Purpose
Plan and run training: the yearly calendar, courses and batches, requisitions from
offices, nominations, training orders, release letters, completion certificates and
feedback; keep every employee's training history; and warn when someone is
nominated for a course they completed within the last year.

Scope
Exactly these files:
1. db/migrations/015_training.sql - everything in Contract; ends with
   SELECT hr.assert_rls_conventions().
2. db/seed/015_training.sql - parameters, number sequence training_certificate_no
   (prefix '', pad 5), and 3 institutes (RAKUB Training Institute in-house,
   BIBM external_local, Bangladesh Bank Training Academy external_local). Safe to run twice.
3. db/seed/sample/115_sample_training.sql - SAMPLE courses, a 2026-27 calendar,
   batches, nominations in several statuses, completions and feedback. Safe to run twice.
4. db/tests/t125..t133 - one file per acceptance criterion.
Nothing else.

Contract
All tables: uuid id PK, created_at, updated_at, standard triggers, default privileges
(no DELETE), RLS per CLAUDE.md. Resource: training. Durations use the shared
duration_value / duration_unit columns from step 06.

Parameters (functional, effective 2000-01-01): training_repeat_months = 12,
training_repeat_policy = 'warn' (text, 'warn' or 'block').

A. Masters (readable by all signed-in roles; writes need training 'edit')
  hr.training_institutes: institute_code TEXT UNIQUE, name_en TEXT NOT NULL,
  name_bn TEXT NULL, address TEXT NULL, institute_kind TEXT NOT NULL CHECK
  (institute_kind IN ('in_house','external_local','external_foreign')), is_active, sort_order.
  hr.training_courses: course_code TEXT UNIQUE, title_en TEXT NOT NULL, title_bn TEXT NULL,
  category TEXT NULL, trainee_level TEXT NOT NULL CHECK (trainee_level IN
  ('executive','officer','staff','all')), duration_value, duration_unit,
  default_institute_id uuid NULL, is_workshop BOOLEAN NOT NULL DEFAULT false, is_active, sort_order.

B. Calendar
  hr.training_calendars: fiscal_year SMALLINT NOT NULL UNIQUE, remarks TEXT NULL,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','approved')),
  created_by uuid NOT NULL DEFAULT hr.current_user_id(), approved_by uuid NULL, approved_at timestamptz NULL.
  draft->approved needs training 'approve' by someone other than created_by; an
  approved calendar and its items never change.
  hr.training_calendar_items: calendar_id NOT NULL, course_id NOT NULL,
  planned_batches SMALLINT NOT NULL CHECK (> 0), trainees_per_batch SMALLINT NOT NULL CHECK (> 0),
  total_trainees INTEGER GENERATED ALWAYS AS (planned_batches * trainees_per_batch) STORED,
  planned_quarter SMALLINT NULL CHECK (BETWEEN 1 AND 4), comments TEXT NULL,
  UNIQUE (calendar_id, course_id).

C. Batches and training order
  hr.training_batches: batch_code TEXT UNIQUE NOT NULL, course_id NOT NULL,
  calendar_item_id uuid NULL, institute_id NOT NULL, venue TEXT NULL,
  delivery TEXT NOT NULL CHECK (delivery IN ('in_house','external')),
  start_date DATE NOT NULL, end_date DATE NOT NULL CHECK (end_date >= start_date),
  capacity SMALLINT NOT NULL CHECK (capacity > 0),
  coordinator_employee_id uuid NULL -> hr.employees,
  order_no TEXT NULL UNIQUE, order_date DATE NULL, order_document_id uuid NULL,
  status TEXT NOT NULL DEFAULT 'planned' CHECK (status IN ('planned','nominations_open',
     'ordered','running','completed','cancelled')),
  created_by uuid NOT NULL DEFAULT hr.current_user_id(), issued_by uuid NULL, issued_at timestamptz NULL.
  Transitions: planned->nominations_open, planned->cancelled,
  nominations_open->ordered, nominations_open->cancelled, ordered->running,
  ordered->cancelled, running->completed. completed and cancelled never change.
  ->ordered is the training order: needs training 'approve' by someone other than
  created_by, sets order_no (hr.next_number('office_order_no') when empty), order_date,
  issued_by, issued_at; needs at least one confirmed nomination.
  calendar_item_id, when set, must belong to the calendar of the fiscal year of
  start_date and to the same course.
  Cancelling a batch withdraws its open nominations (see E).

D. Requisitions
  hr.training_requisitions: office_id NOT NULL -> hr.offices, employee_id NOT NULL,
  course_id NOT NULL, fiscal_year SMALLINT NOT NULL, reason TEXT NULL,
  status TEXT NOT NULL DEFAULT 'submitted' CHECK (status IN ('submitted','accepted','rejected','fulfilled')),
  requested_by uuid NOT NULL DEFAULT hr.current_user_id(), decided_by uuid NULL,
  decided_at timestamptz NULL, decision_note TEXT NULL.
  The employee's current office must be in the requesting office's tree.
  Transitions: submitted->accepted, submitted->rejected, accepted->fulfilled (system,
  when a nomination for that employee and course is confirmed). Decisions need
  training 'approve'.

E. Nominations
  hr.training_nominations: batch_id NOT NULL, employee_id NOT NULL,
  requisition_id uuid NULL, office_id uuid NOT NULL (working place at nomination, set by
  trigger), designation_id uuid NOT NULL (set by trigger),
  status TEXT NOT NULL DEFAULT 'nominated' CHECK (status IN ('nominated','confirmed',
     'released','attended','completed','absent','withdrawn','rejected')),
  nominated_by uuid NOT NULL DEFAULT hr.current_user_id(),
  repeat_warning BOOLEAN NOT NULL DEFAULT false, repeat_override_reason TEXT NULL,
  release_date DATE NULL, release_letter_document_id uuid NULL,
  completed_on DATE NULL, certificate_no TEXT NULL UNIQUE, certificate_document_id uuid NULL,
  result_text TEXT NULL, remarks TEXT NULL,
  UNIQUE (batch_id, employee_id).
  Transitions: nominated->confirmed, nominated->rejected, nominated->withdrawn,
  confirmed->released, confirmed->withdrawn, released->attended, released->absent,
  released->withdrawn, attended->completed. completed, absent, withdrawn and rejected
  never change.
  Rules: employee status kind 'active'; nominating only while the batch is planned or
  nominations_open; confirmed count never exceeds capacity; confirmed / released /
  attended nominations of the same employee never overlap in batch dates.
  Repeat check on confirm: if the employee has a completed nomination of the same
  course with completed_on within training_repeat_months before the batch start, set
  repeat_warning = true; with policy 'warn' confirming needs repeat_override_reason;
  with policy 'block' confirming is rejected.
  On release (release_date required, on or before batch start): insert an approved
  hr.attendance_exemptions row of kind 'training' for the batch dates, linked by a new
  column training_nomination_id (ALTER hr.attendance_exemptions ADD
  training_nomination_id uuid NULL, ADD revoked_at timestamptz NULL); approved_by is
  the releasing user (system rows are exempt from the creator/approver rule).
  On withdrawal after release, or batch cancellation: set revoked_at on that
  exemption and re-process attendance for the affected past dates.
  CREATE OR REPLACE hr.process_attendance so exemptions with revoked_at set are ignored
  (nothing else changes).
  On completed (batch must be running or completed; completed_on between batch start
  and end + 30 days): certificate_no = 'TRN-' || year(completed_on) || '-' ||
  hr.next_number('training_certificate_no') when empty.
  When a nomination is confirmed and has a requisition_id, that requisition becomes
  'fulfilled'.

F. External / legacy training
  hr.employee_external_trainings: employee_id NOT NULL, course_title TEXT NOT NULL,
  institute_text TEXT NOT NULL, from_date DATE NOT NULL, to_date DATE NOT NULL
  CHECK (to_date >= from_date), duration_value, duration_unit,
  certificate_document_id uuid NULL, remarks TEXT NULL.

G. Feedback
  hr.training_feedback: nomination_id NOT NULL, feedback_kind TEXT NOT NULL CHECK
  (feedback_kind IN ('trainee','instructor')),
  rating_x100 INTEGER NOT NULL CHECK (rating_x100 BETWEEN 100 AND 500),
  comments TEXT NULL, submitted_by uuid NOT NULL DEFAULT hr.current_user_id(),
  UNIQUE (nomination_id, feedback_kind).
  Only for completed or attended nominations; 'trainee' only by the trainee's own
  user; 'instructor' only by the batch coordinator's user or training 'edit'.

H. Functions and views (security_invoker views; STABLE functions)
  hr.v_employee_training_history: completed nominations (course, institute, dates,
  duration, certificate_no) UNION external trainings, per employee.
  hr.v_training_calendar_status: per calendar item: planned batches and trainees,
  actual batches (not cancelled) and completed trainees.
  hr.v_courses_not_arranged: calendar items of a fiscal year with fewer actual batches
  than planned.
  hr.v_course_wise_training: per course and fiscal year, batches and trainees.
  hr.training_participants(p_course_id uuid DEFAULT NULL, p_from DATE DEFAULT NULL,
  p_to DATE DEFAULT NULL, p_office_id uuid DEFAULT NULL) RETURNS TABLE (employee,
  designation, office, course, batch, dates, status, certificate_no).
  hr.recently_trained(p_employee_id uuid, p_course_id uuid, p_as_of DATE) RETURNS DATE
  - the latest completed_on within training_repeat_months, or NULL.
  hr.fy_training_summary(p_fiscal_year SMALLINT) RETURNS TABLE (category, in_house
  batches, external batches, workshops, participants) plus the same for the previous
  fiscal year (for the "previous vs current FY" report).

I. Access
  Calendars, batches: readable with training 'view'; writes per training permissions.
  Requisitions: SELECT when can_see_office(office_id) and training 'view'; INSERT when
  can_see_office(office_id) and training 'create'.
  Nominations, external trainings: SELECT when (training 'view' and can_see_employee)
  or own rows; writes need training permissions.
  Feedback: SELECT for training 'view' or own nomination; INSERT per G.

Functional rules
- A training order is always issued by a second person.
- Capacity, overlap and repeat checks are enforced by the database.
- Releasing a trainee marks attendance as training; withdrawing reverses it.
- Every completed training appears in the employee's history with a certificate number.
- Nothing is deleted.

Edge cases
- The same course twice in one calendar -> rejected.
- Changing an approved calendar -> rejected.
- Issuing a training order with no confirmed nominations -> rejected.
- Confirming more nominations than capacity -> rejected.
- An employee in two overlapping confirmed batches -> rejected.
- Same course completed 5 months ago: 'warn' needs a reason; 'block' rejects.
- Feedback rating 6 -> rejected; second trainee feedback -> rejected; a colleague
  submitting the trainee's feedback -> rejected.
- Withdrawing a released trainee revokes the training exemption.

Non-functional rules
- hr.training_participants over 50,000 nominations returns in under 1 s.

Acceptance criteria (run as rakub_app; tests build their own data inside
BEGIN ... ROLLBACK)
t125_calendar      total_trainees = batches x per batch; duplicate course fails; the
                   maker cannot approve; an approved calendar item cannot change.
t126_batch_order   end before start fails; ordering without a confirmed nomination
                   fails; a second user issues the order and order_no is filled; an
                   invalid transition names both statuses.
t127_requisition   A branch user requests for an own-branch employee; a request for
                   an employee of another zone fails; confirming the nomination marks
                   the requisition fulfilled.
t128_nomination    Capacity is enforced; overlapping confirmed batches fail; a PRL
                   employee cannot be nominated; nominating into a completed batch fails.
t129_repeat        A completion 5 months earlier sets repeat_warning; 'warn' confirm
                   without reason fails and with reason works; with policy 'block'
                   (set by inserting a newer parameter row inside the test) it fails.
t130_attendance    Release creates an approved training exemption; processing a batch
                   day gives 'training'; withdrawal revokes it and reprocessing gives
                   'absent' when there is no punch.
t131_completion    Completion sets certificate_no 'TRN-2026-NNNNN' and certificates are
                   unique; feedback rating 600 fails; the trainee can submit trainee
                   feedback once; a colleague cannot.
t132_reports       v_employee_training_history includes an external training;
                   v_courses_not_arranged shows a course planned for 2 batches with 1
                   actual; fy_training_summary counts participants for the year.
t133_access        A self-service user sees own nominations only and can give own
                   feedback; a zone user sees the zone's nominations only.
Each test prints 'OK tNN_name' when it passes and raises an error naming the test
when it fails.

Assumptions
- Steps 01-14 are applied and tests t01-t124 pass.
- Training costs and allowances are not in scope (TA/DA bills are step 22).
- Notifications (e-mail / SMS) are backend work.
