-- 016_training.sql  (spec 15 - Training (M11); numbered 016 because 015 is 015_leave)
-- Run as rakub_owner (via db/tools/migrate.ps1).
-- Training (M11): institutes and courses; the yearly calendar with maker-checker
-- approval; batches and the training order; requisitions from offices; nominations
-- with capacity, overlap and repeat-training checks; release with a training exemption
-- in attendance (revoked on withdrawal); completion certificates; external trainings;
-- feedback; history and report views.
-- Parameters, the certificate number sequence and institutes: db/seed/015_training.sql.
--
-- Actors are recognised by identity:
--   system - current_user = rakub_owner, i.e. inside the SECURITY DEFINER effect
--            functions of this migration; business rules still apply to it.
-- Who may take each step (the spec says "training permissions"):
--   create  - add calendars, items, batches, requisitions, nominations, external trainings;
--   approve - approve a calendar, issue the training order, cancel a batch, decide a
--             requisition, confirm or reject a nomination;
--   edit    - every other batch and nomination step and every other change.
--
-- Replaces hr.process_attendance_core (015) so that exemptions with revoked_at set are
-- ignored; nothing else in it changes. (The spec says hr.process_attendance; since 015
-- the rules live in the core, which hr.process_attendance calls.)
--
-- RLS recursion: policies call hr.has_permission, hr.can_see_office (SECURITY DEFINER)
-- and hr.can_see_employee / hr.current_employee_id (read employees, app_users); the
-- feedback policy reads hr.training_nominations, whose policies do not read feedback.

BEGIN;

-- =====================================================================================
-- A. Masters
-- =====================================================================================

CREATE TABLE hr.training_institutes (
  id             uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  institute_code TEXT        NOT NULL UNIQUE,
  name_en        TEXT        NOT NULL,
  name_bn        TEXT        NULL,
  address        TEXT        NULL,
  institute_kind TEXT        NOT NULL CHECK (institute_kind IN ('in_house', 'external_local', 'external_foreign')),
  is_active      BOOLEAN     NOT NULL DEFAULT true,
  sort_order     SMALLINT    NOT NULL DEFAULT 100,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now()
);
SELECT hr.attach_standard_triggers('hr.training_institutes');

CREATE TABLE hr.training_courses (
  id                   uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  course_code          TEXT        NOT NULL UNIQUE,
  title_en             TEXT        NOT NULL,
  title_bn             TEXT        NULL,
  category             TEXT        NULL,
  trainee_level        TEXT        NOT NULL CHECK (trainee_level IN ('executive', 'officer', 'staff', 'all')),
  duration_value       SMALLINT    NULL CHECK (duration_value > 0),
  duration_unit        TEXT        NULL CHECK (duration_unit IN ('days', 'weeks', 'months', 'years')),
  default_institute_id uuid        NULL REFERENCES hr.training_institutes (id) ON DELETE RESTRICT,
  is_workshop          BOOLEAN     NOT NULL DEFAULT false,
  is_active            BOOLEAN     NOT NULL DEFAULT true,
  sort_order           SMALLINT    NOT NULL DEFAULT 100,
  created_at           timestamptz NOT NULL DEFAULT now(),
  updated_at           timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT training_courses_duration_ck CHECK ((duration_value IS NULL) = (duration_unit IS NULL))
);
CREATE INDEX training_courses_default_institute_id_idx ON hr.training_courses (default_institute_id);
SELECT hr.attach_standard_triggers('hr.training_courses');

-- =====================================================================================
-- B. Calendar
-- =====================================================================================

CREATE TABLE hr.training_calendars (
  id          uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  fiscal_year SMALLINT    NOT NULL UNIQUE,
  remarks     TEXT        NULL,
  status      TEXT        NOT NULL DEFAULT 'draft' CHECK (status IN ('draft', 'approved')),
  created_by  uuid        NOT NULL DEFAULT hr.current_user_id()
                REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  approved_by uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  approved_at timestamptz NULL,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX training_calendars_created_by_idx  ON hr.training_calendars (created_by);
CREATE INDEX training_calendars_approved_by_idx ON hr.training_calendars (approved_by);
SELECT hr.attach_standard_triggers('hr.training_calendars');

-- Insert: draft, created_by = current user, create on training. An approved calendar
-- never changes. draft -> approved: approve on training, not the creator.
CREATE FUNCTION hr.check_training_calendar() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system boolean := current_user = 'rakub_owner';
  v_me     uuid    := hr.current_user_id();
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'draft' OR NEW.approved_by IS NOT NULL OR NEW.approved_at IS NOT NULL THEN
      RAISE EXCEPTION 'A new training calendar must start as draft without approval data'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system THEN
      IF NEW.created_by IS DISTINCT FROM v_me THEN
        RAISE EXCEPTION 'created_by must be the current user'
          USING ERRCODE = 'check_violation';
      END IF;
      IF NOT hr.has_permission('training', 'create') THEN
        RAISE EXCEPTION 'Creating a training calendar needs create on training'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
    END IF;
    RETURN NEW;
  END IF;

  IF OLD.status = 'approved' THEN
    RAISE EXCEPTION 'Training calendar % is approved; an approved calendar cannot change', OLD.fiscal_year
      USING ERRCODE = 'check_violation';
  END IF;
  IF NEW.created_by IS DISTINCT FROM OLD.created_by THEN
    RAISE EXCEPTION 'created_by of a training calendar cannot change'
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.status = 'approved' THEN
    IF NOT v_system THEN
      IF NOT hr.has_permission('training', 'approve') THEN
        RAISE EXCEPTION 'Approving a training calendar needs approve on training'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      IF v_me IS NOT DISTINCT FROM OLD.created_by THEN
        RAISE EXCEPTION 'The maker cannot approve their own training calendar'
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
    NEW.approved_by := v_me;
    NEW.approved_at := now();
  ELSE
    IF NEW.approved_by IS NOT NULL OR NEW.approved_at IS NOT NULL THEN
      RAISE EXCEPTION 'approved_by and approved_at are set only by approving'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system AND NOT (hr.has_permission('training', 'create') OR hr.has_permission('training', 'edit')) THEN
      RAISE EXCEPTION 'Changing a training calendar needs create or edit on training'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_training_calendar BEFORE INSERT OR UPDATE ON hr.training_calendars
  FOR EACH ROW EXECUTE FUNCTION hr.check_training_calendar();

CREATE TABLE hr.training_calendar_items (
  id                 uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  calendar_id        uuid        NOT NULL REFERENCES hr.training_calendars (id) ON DELETE RESTRICT,
  course_id          uuid        NOT NULL REFERENCES hr.training_courses (id) ON DELETE RESTRICT,
  planned_batches    SMALLINT    NOT NULL CHECK (planned_batches > 0),
  trainees_per_batch SMALLINT    NOT NULL CHECK (trainees_per_batch > 0),
  total_trainees     INTEGER     GENERATED ALWAYS AS (planned_batches::integer * trainees_per_batch::integer) STORED,
  planned_quarter    SMALLINT    NULL CHECK (planned_quarter BETWEEN 1 AND 4),
  comments           TEXT        NULL,
  created_at         timestamptz NOT NULL DEFAULT now(),
  updated_at         timestamptz NOT NULL DEFAULT now(),
  -- Also serves the calendar_id foreign key.
  CONSTRAINT training_calendar_items_calendar_course_uq UNIQUE (calendar_id, course_id)
);
CREATE INDEX training_calendar_items_course_id_idx ON hr.training_calendar_items (course_id);
SELECT hr.attach_standard_triggers('hr.training_calendar_items');

-- Items are added or changed only while their calendar is a draft.
CREATE FUNCTION hr.check_training_calendar_item() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system boolean := current_user = 'rakub_owner';
BEGIN
  IF EXISTS (SELECT 1 FROM hr.training_calendars c WHERE c.id = NEW.calendar_id AND c.status = 'approved')
     OR (TG_OP = 'UPDATE'
         AND EXISTS (SELECT 1 FROM hr.training_calendars c WHERE c.id = OLD.calendar_id AND c.status = 'approved')) THEN
    RAISE EXCEPTION 'The item belongs to an approved calendar; an approved calendar cannot change'
      USING ERRCODE = 'check_violation';
  END IF;
  IF NOT v_system THEN
    IF TG_OP = 'INSERT' AND NOT hr.has_permission('training', 'create') THEN
      RAISE EXCEPTION 'Adding a calendar item needs create on training'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF TG_OP = 'UPDATE' AND NOT (hr.has_permission('training', 'create') OR hr.has_permission('training', 'edit')) THEN
      RAISE EXCEPTION 'Changing a calendar item needs create or edit on training'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_training_calendar_item BEFORE INSERT OR UPDATE ON hr.training_calendar_items
  FOR EACH ROW EXECUTE FUNCTION hr.check_training_calendar_item();

-- =====================================================================================
-- C. Batches and the training order
-- =====================================================================================

CREATE TABLE hr.training_batches (
  id                      uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  batch_code              TEXT        NOT NULL UNIQUE,
  course_id               uuid        NOT NULL REFERENCES hr.training_courses (id) ON DELETE RESTRICT,
  calendar_item_id        uuid        NULL REFERENCES hr.training_calendar_items (id) ON DELETE RESTRICT,
  institute_id            uuid        NOT NULL REFERENCES hr.training_institutes (id) ON DELETE RESTRICT,
  venue                   TEXT        NULL,
  delivery                TEXT        NOT NULL CHECK (delivery IN ('in_house', 'external')),
  start_date              DATE        NOT NULL,
  end_date                DATE        NOT NULL,
  capacity                SMALLINT    NOT NULL CHECK (capacity > 0),
  coordinator_employee_id uuid        NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  order_no                TEXT        NULL UNIQUE,
  order_date              DATE        NULL,
  order_document_id       uuid        NULL REFERENCES hr.documents (id) ON DELETE RESTRICT,
  status                  TEXT        NOT NULL DEFAULT 'planned'
                            CHECK (status IN ('planned', 'nominations_open', 'ordered', 'running',
                                              'completed', 'cancelled')),
  created_by              uuid        NOT NULL DEFAULT hr.current_user_id()
                            REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  issued_by               uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  issued_at               timestamptz NULL,
  created_at              timestamptz NOT NULL DEFAULT now(),
  updated_at              timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT training_batches_dates_ck CHECK (end_date >= start_date)
);
CREATE INDEX training_batches_course_id_idx               ON hr.training_batches (course_id);
CREATE INDEX training_batches_calendar_item_id_idx        ON hr.training_batches (calendar_item_id);
CREATE INDEX training_batches_institute_id_idx            ON hr.training_batches (institute_id);
CREATE INDEX training_batches_coordinator_employee_id_idx ON hr.training_batches (coordinator_employee_id);
CREATE INDEX training_batches_order_document_id_idx       ON hr.training_batches (order_document_id);
CREATE INDEX training_batches_created_by_idx              ON hr.training_batches (created_by);
CREATE INDEX training_batches_issued_by_idx               ON hr.training_batches (issued_by);
SELECT hr.attach_standard_triggers('hr.training_batches');

-- Insert: planned, created_by = current user, create on training. calendar_item_id, when
-- set, must belong to the calendar of the fiscal year of start_date and the same course.
-- Transitions: planned -> nominations_open / cancelled, nominations_open -> ordered /
-- cancelled, ordered -> running / cancelled, running -> completed; completed and
-- cancelled never change.
--   -> ordered (the training order): approve on training, not the creator, at least one
--      confirmed or released nomination; order_no from office_order_no when empty,
--      order_date = today when empty, issued_by, issued_at.
--   -> cancelled: approve on training. Other steps and changes: edit on training.
CREATE FUNCTION hr.check_training_batch() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system  boolean := current_user = 'rakub_owner';
  v_me      uuid    := hr.current_user_id();
  v_fy      smallint;
  v_course  uuid;
  v_allowed text[];
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'planned' OR NEW.issued_by IS NOT NULL OR NEW.issued_at IS NOT NULL THEN
      RAISE EXCEPTION 'A new training batch must start as planned without order data'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system THEN
      IF NEW.created_by IS DISTINCT FROM v_me THEN
        RAISE EXCEPTION 'created_by must be the current user'
          USING ERRCODE = 'check_violation';
      END IF;
      IF NOT hr.has_permission('training', 'create') THEN
        RAISE EXCEPTION 'Creating a training batch needs create on training'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
    END IF;
  ELSE
    IF OLD.status IN ('completed', 'cancelled') THEN
      RAISE EXCEPTION 'Training batch % is %; it can no longer change', OLD.batch_code, OLD.status
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.created_by IS DISTINCT FROM OLD.created_by THEN
      RAISE EXCEPTION 'created_by of a training batch cannot change'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT (OLD.status = 'nominations_open' AND NEW.status = 'ordered')
       AND (NEW.issued_by IS DISTINCT FROM OLD.issued_by OR NEW.issued_at IS DISTINCT FROM OLD.issued_at) THEN
      RAISE EXCEPTION 'issued_by and issued_at are set only by the training order'
        USING ERRCODE = 'check_violation';
    END IF;

    IF NEW.status IS DISTINCT FROM OLD.status THEN
      v_allowed := ARRAY['planned>nominations_open', 'planned>cancelled', 'nominations_open>ordered',
                         'nominations_open>cancelled', 'ordered>running', 'ordered>cancelled',
                         'running>completed'];
      IF NOT ((OLD.status || '>' || NEW.status) = ANY (v_allowed)) THEN
        RAISE EXCEPTION 'A training batch cannot go from % to %', OLD.status, NEW.status
          USING ERRCODE = 'check_violation';
      END IF;

      IF NEW.status = 'ordered' THEN
        IF NOT v_system THEN
          IF NOT hr.has_permission('training', 'approve') THEN
            RAISE EXCEPTION 'Issuing a training order needs approve on training'
              USING ERRCODE = 'insufficient_privilege';
          END IF;
          IF v_me IS NOT DISTINCT FROM OLD.created_by THEN
            RAISE EXCEPTION 'The maker cannot issue their own training order (%)', OLD.batch_code
              USING ERRCODE = 'check_violation';
          END IF;
        END IF;
        IF NOT EXISTS (SELECT 1 FROM hr.training_nominations n
                        WHERE n.batch_id = NEW.id AND n.status IN ('confirmed', 'released')) THEN
          RAISE EXCEPTION 'A training order needs at least one confirmed nomination (%)', OLD.batch_code
            USING ERRCODE = 'check_violation';
        END IF;
        NEW.order_no   := coalesce(NEW.order_no, hr.next_number('office_order_no'));
        NEW.order_date := coalesce(NEW.order_date, current_date);
        NEW.issued_by  := v_me;
        NEW.issued_at  := now();
      ELSIF NEW.status = 'cancelled' THEN
        IF NOT v_system AND NOT hr.has_permission('training', 'approve') THEN
          RAISE EXCEPTION 'Cancelling a training batch needs approve on training'
            USING ERRCODE = 'insufficient_privilege';
        END IF;
      ELSIF NOT v_system AND NOT hr.has_permission('training', 'edit') THEN
        RAISE EXCEPTION 'This training batch step needs edit on training'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
    ELSIF NOT v_system AND NOT hr.has_permission('training', 'edit') THEN
      RAISE EXCEPTION 'Changing a training batch needs edit on training'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
  END IF;

  -- Calendar item: same course and the calendar of the batch's fiscal year.
  IF NEW.calendar_item_id IS NOT NULL THEN
    SELECT c.fiscal_year, i.course_id INTO v_fy, v_course
      FROM hr.training_calendar_items i JOIN hr.training_calendars c ON c.id = i.calendar_id
     WHERE i.id = NEW.calendar_item_id;
    IF v_fy IS DISTINCT FROM hr.fiscal_year_of(NEW.start_date) OR v_course IS DISTINCT FROM NEW.course_id THEN
      RAISE EXCEPTION 'The calendar item must belong to the calendar of fiscal year % and to the same course',
        hr.fiscal_year_of(NEW.start_date)
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_training_batch BEFORE INSERT OR UPDATE ON hr.training_batches
  FOR EACH ROW EXECUTE FUNCTION hr.check_training_batch();

-- =====================================================================================
-- D. Requisitions
-- =====================================================================================

CREATE TABLE hr.training_requisitions (
  id            uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  office_id     uuid        NOT NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  employee_id   uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  course_id     uuid        NOT NULL REFERENCES hr.training_courses (id) ON DELETE RESTRICT,
  fiscal_year   SMALLINT    NOT NULL,
  reason        TEXT        NULL,
  status        TEXT        NOT NULL DEFAULT 'submitted'
                  CHECK (status IN ('submitted', 'accepted', 'rejected', 'fulfilled')),
  requested_by  uuid        NOT NULL DEFAULT hr.current_user_id()
                  REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  decided_by    uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  decided_at    timestamptz NULL,
  decision_note TEXT        NULL,
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX training_requisitions_office_id_idx    ON hr.training_requisitions (office_id);
CREATE INDEX training_requisitions_employee_id_idx  ON hr.training_requisitions (employee_id);
CREATE INDEX training_requisitions_course_id_idx    ON hr.training_requisitions (course_id);
CREATE INDEX training_requisitions_requested_by_idx ON hr.training_requisitions (requested_by);
CREATE INDEX training_requisitions_decided_by_idx   ON hr.training_requisitions (decided_by);
SELECT hr.attach_standard_triggers('hr.training_requisitions');

-- Insert: submitted, requested_by = current user, create on training and the office in
-- scope; the employee's current office must be in the requesting office's tree.
-- submitted -> accepted / rejected: approve on training and the office in scope.
-- accepted -> fulfilled: the system only (a confirmed nomination).
CREATE FUNCTION hr.check_training_requisition() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system  boolean := current_user = 'rakub_owner';
  v_me      uuid    := hr.current_user_id();
  v_office  uuid;
  v_changed text[];
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'submitted' OR NEW.decided_by IS NOT NULL OR NEW.decided_at IS NOT NULL THEN
      RAISE EXCEPTION 'A new requisition must start as submitted without a decision'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system THEN
      IF NEW.requested_by IS DISTINCT FROM v_me THEN
        RAISE EXCEPTION 'requested_by must be the current user'
          USING ERRCODE = 'check_violation';
      END IF;
      IF NOT (hr.has_permission('training', 'create') AND hr.can_see_office(NEW.office_id)) THEN
        RAISE EXCEPTION 'A requisition needs create on training and the office in your scope'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
    END IF;
    SELECT e.current_office_id INTO v_office FROM hr.employees e WHERE e.id = NEW.employee_id;
    IF v_office IS NULL
       OR v_office NOT IN (SELECT d.id FROM hr.office_descendants(NEW.office_id) AS d (id)) THEN
      RAISE EXCEPTION 'The employee is not in the requesting office''s tree'
        USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
  END IF;

  IF OLD.status IN ('rejected', 'fulfilled') THEN
    RAISE EXCEPTION 'Requisition % is %; it can no longer change', OLD.id, OLD.status
      USING ERRCODE = 'check_violation';
  END IF;
  SELECT array_agg(n.key ORDER BY n.key) INTO v_changed
    FROM jsonb_each(to_jsonb(NEW)) AS n (key, value)
   WHERE (to_jsonb(OLD) -> n.key) IS DISTINCT FROM n.value
     AND n.key NOT IN ('updated_at', 'status', 'decision_note', 'decided_by', 'decided_at', 'reason');
  IF v_changed IS NOT NULL THEN
    RAISE EXCEPTION 'Requisition %: % cannot be changed', OLD.id, array_to_string(v_changed, ', ')
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.status IS DISTINCT FROM OLD.status THEN
    IF OLD.status = 'submitted' AND NEW.status IN ('accepted', 'rejected') THEN
      IF NOT v_system AND NOT (hr.has_permission('training', 'approve') AND hr.can_see_office(NEW.office_id)) THEN
        RAISE EXCEPTION 'Deciding a requisition needs approve on training and the office in your scope'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      NEW.decided_by := v_me;
      NEW.decided_at := now();
    ELSIF OLD.status = 'accepted' AND NEW.status = 'fulfilled' THEN
      IF NOT v_system THEN
        RAISE EXCEPTION 'A requisition is fulfilled only by confirming a nomination'
          USING ERRCODE = 'check_violation';
      END IF;
    ELSE
      RAISE EXCEPTION 'A requisition cannot go from % to %', OLD.status, NEW.status
        USING ERRCODE = 'check_violation';
    END IF;
  ELSE
    IF NEW.decided_by IS DISTINCT FROM OLD.decided_by OR NEW.decided_at IS DISTINCT FROM OLD.decided_at THEN
      RAISE EXCEPTION 'decided_by and decided_at are set only by deciding'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system AND NOT (hr.has_permission('training', 'approve') AND hr.can_see_office(NEW.office_id)) THEN
      RAISE EXCEPTION 'Changing a requisition needs approve on training and the office in your scope'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_training_requisition BEFORE INSERT OR UPDATE ON hr.training_requisitions
  FOR EACH ROW EXECUTE FUNCTION hr.check_training_requisition();

-- =====================================================================================
-- E. Nominations
-- =====================================================================================

CREATE TABLE hr.training_nominations (
  id                         uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  batch_id                   uuid        NOT NULL REFERENCES hr.training_batches (id) ON DELETE RESTRICT,
  employee_id                uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  requisition_id             uuid        NULL REFERENCES hr.training_requisitions (id) ON DELETE RESTRICT,
  office_id                  uuid        NOT NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  designation_id             uuid        NOT NULL REFERENCES hr.designations (id) ON DELETE RESTRICT,
  status                     TEXT        NOT NULL DEFAULT 'nominated'
                               CHECK (status IN ('nominated', 'confirmed', 'released', 'attended',
                                                 'completed', 'absent', 'withdrawn', 'rejected')),
  nominated_by               uuid        NOT NULL DEFAULT hr.current_user_id()
                               REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  repeat_warning             BOOLEAN     NOT NULL DEFAULT false,
  repeat_override_reason     TEXT        NULL,
  release_date               DATE        NULL,
  release_letter_document_id uuid        NULL REFERENCES hr.documents (id) ON DELETE RESTRICT,
  completed_on               DATE        NULL,
  certificate_no             TEXT        NULL UNIQUE,
  certificate_document_id    uuid        NULL REFERENCES hr.documents (id) ON DELETE RESTRICT,
  result_text                TEXT        NULL,
  remarks                    TEXT        NULL,
  created_at                 timestamptz NOT NULL DEFAULT now(),
  updated_at                 timestamptz NOT NULL DEFAULT now(),
  -- Also serves the batch_id foreign key.
  CONSTRAINT training_nominations_batch_employee_uq UNIQUE (batch_id, employee_id)
);
CREATE INDEX training_nominations_employee_id_idx                ON hr.training_nominations (employee_id);
CREATE INDEX training_nominations_requisition_id_idx             ON hr.training_nominations (requisition_id);
CREATE INDEX training_nominations_office_id_idx                  ON hr.training_nominations (office_id);
CREATE INDEX training_nominations_designation_id_idx             ON hr.training_nominations (designation_id);
CREATE INDEX training_nominations_nominated_by_idx               ON hr.training_nominations (nominated_by);
CREATE INDEX training_nominations_release_letter_document_id_idx ON hr.training_nominations (release_letter_document_id);
CREATE INDEX training_nominations_certificate_document_id_idx    ON hr.training_nominations (certificate_document_id);
SELECT hr.attach_standard_triggers('hr.training_nominations');

-- Training exemptions in attendance (on release) and their revocation.
ALTER TABLE hr.attendance_exemptions
  ADD COLUMN training_nomination_id uuid NULL REFERENCES hr.training_nominations (id) ON DELETE RESTRICT,
  ADD COLUMN revoked_at timestamptz NULL;
CREATE INDEX attendance_exemptions_training_nomination_id_idx ON hr.attendance_exemptions (training_nomination_id);

-- The latest completed_on of a completed nomination of that course within
-- training_repeat_months before p_as_of (inclusive of p_as_of), or NULL. RLS applies.
CREATE FUNCTION hr.recently_trained(p_employee_id uuid, p_course_id uuid, p_as_of date) RETURNS date
LANGUAGE sql STABLE
SET search_path = hr, pg_temp
AS $$
  SELECT max(n.completed_on)
    FROM hr.training_nominations n
    JOIN hr.training_batches b ON b.id = n.batch_id
   WHERE n.employee_id = p_employee_id
     AND b.course_id = p_course_id
     AND n.status = 'completed'
     AND n.completed_on <= p_as_of
     AND n.completed_on > (p_as_of - make_interval(months => hr.param('training_repeat_months', p_as_of)::integer))::date
$$;

-- Workflow and rules (runs as the caller).
--   insert: nominated; nominated_by = current user; create on training and the employee
--           visible; the batch planned or nominations_open; the employee's status kind
--           active; office_id and designation_id from the employee's current record.
--   nominated -> confirmed (approve): repeat check (repeat_warning; policy 'warn' needs
--           repeat_override_reason, 'block' rejects), overlap with the employee's
--           confirmed / released / attended batches, capacity (confirmed, released,
--           attended and completed nominations of the batch).
--   nominated -> rejected (approve).
--   nominated / confirmed / released -> withdrawn, confirmed -> released,
--   released -> attended / absent, attended -> completed (edit).
--   release: release_date set and on or before the batch start.
--   completed: batch running or completed; completed_on between batch start and end + 30
--           days; certificate_no 'TRN-<year>-<sequence>' when empty.
-- completed, absent, withdrawn and rejected never change.
CREATE FUNCTION hr.check_training_nomination() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system  boolean := current_user = 'rakub_owner';
  v_me      uuid    := hr.current_user_id();
  v_batch   hr.training_batches%ROWTYPE;
  v_kind    text;
  v_office  uuid;
  v_desig   uuid;
  v_last    date;
  v_policy  text;
  v_count   integer;
  v_changed text[];
  v_allowed text[];
  v_need    text;
BEGIN
  SELECT * INTO v_batch FROM hr.training_batches WHERE id = NEW.batch_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Training batch % does not exist or is not visible', NEW.batch_id
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  -- Insert ------------------------------------------------------------------------------
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'nominated' THEN
      RAISE EXCEPTION 'A new nomination must start as nominated (got %)', NEW.status
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system THEN
      IF NEW.nominated_by IS DISTINCT FROM v_me THEN
        RAISE EXCEPTION 'nominated_by must be the current user'
          USING ERRCODE = 'check_violation';
      END IF;
      IF NOT (hr.has_permission('training', 'create') AND hr.can_see_employee(NEW.employee_id)) THEN
        RAISE EXCEPTION 'Nominating needs create on training and the employee visible'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
    END IF;
    IF v_batch.status NOT IN ('planned', 'nominations_open') THEN
      RAISE EXCEPTION 'Nominations are taken only while the batch is planned or nominations_open (batch % is %)',
        v_batch.batch_code, v_batch.status
        USING ERRCODE = 'check_violation';
    END IF;
    SELECT st.status_kind, e.current_office_id, e.current_designation_id INTO v_kind, v_office, v_desig
      FROM hr.employees e LEFT JOIN hr.employment_statuses st ON st.id = e.current_status_id
     WHERE e.id = NEW.employee_id;
    IF v_kind IS DISTINCT FROM 'active' THEN
      RAISE EXCEPTION 'Only an active employee can be nominated (status kind is %)', coalesce(v_kind, 'none')
        USING ERRCODE = 'check_violation';
    END IF;
    IF v_office IS NULL OR v_desig IS NULL THEN
      RAISE EXCEPTION 'The employee has no current office or designation'
        USING ERRCODE = 'check_violation';
    END IF;
    NEW.office_id      := v_office;
    NEW.designation_id := v_desig;
    RETURN NEW;
  END IF;

  -- Update ------------------------------------------------------------------------------
  IF NEW.batch_id IS DISTINCT FROM OLD.batch_id OR NEW.employee_id IS DISTINCT FROM OLD.employee_id
     OR NEW.nominated_by IS DISTINCT FROM OLD.nominated_by OR NEW.office_id IS DISTINCT FROM OLD.office_id
     OR NEW.designation_id IS DISTINCT FROM OLD.designation_id THEN
    RAISE EXCEPTION 'batch, employee, nominated_by, office and designation of a nomination cannot change'
      USING ERRCODE = 'check_violation';
  END IF;
  IF OLD.status IN ('completed', 'absent', 'withdrawn', 'rejected') THEN
    RAISE EXCEPTION 'Nomination % is %; it can no longer change', OLD.id, OLD.status
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.status = OLD.status THEN
    v_allowed := ARRAY['requisition_id', 'repeat_override_reason', 'release_letter_document_id',
                       'certificate_document_id', 'result_text', 'remarks'];
    v_need    := 'edit';
  ELSIF (OLD.status || '>' || NEW.status) IN ('nominated>confirmed') THEN
    v_allowed := ARRAY['status', 'repeat_override_reason', 'remarks'];
    v_need    := 'approve';
  ELSIF (OLD.status || '>' || NEW.status) IN ('nominated>rejected') THEN
    v_allowed := ARRAY['status', 'remarks'];
    v_need    := 'approve';
  ELSIF (OLD.status || '>' || NEW.status) IN ('confirmed>released') THEN
    v_allowed := ARRAY['status', 'release_date', 'release_letter_document_id', 'remarks'];
    v_need    := 'edit';
  ELSIF (OLD.status || '>' || NEW.status) IN ('attended>completed') THEN
    v_allowed := ARRAY['status', 'completed_on', 'certificate_no', 'certificate_document_id', 'result_text', 'remarks'];
    v_need    := 'edit';
  ELSIF (OLD.status || '>' || NEW.status) IN ('nominated>withdrawn', 'confirmed>withdrawn', 'released>withdrawn',
                                              'released>attended', 'released>absent') THEN
    v_allowed := ARRAY['status', 'remarks'];
    v_need    := 'edit';
  ELSE
    RAISE EXCEPTION 'A nomination cannot go from % to %', OLD.status, NEW.status
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT array_agg(n.key ORDER BY n.key) INTO v_changed
    FROM jsonb_each(to_jsonb(NEW)) AS n (key, value)
   WHERE (to_jsonb(OLD) -> n.key) IS DISTINCT FROM n.value
     AND n.key <> 'updated_at'
     AND n.key <> ALL (v_allowed);
  IF v_changed IS NOT NULL THEN
    RAISE EXCEPTION 'Nomination % (% -> %): % cannot be changed',
      OLD.id, OLD.status, NEW.status, array_to_string(v_changed, ', ')
      USING ERRCODE = 'check_violation';
  END IF;

  IF NOT v_system AND NOT (hr.has_permission('training', v_need) AND hr.can_see_employee(NEW.employee_id)) THEN
    RAISE EXCEPTION 'This nomination step needs % on training and the employee visible', v_need
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF NEW.status = 'confirmed' AND OLD.status = 'nominated' THEN
    -- Serialise confirmations of the same batch and of the same employee.
    PERFORM pg_advisory_xact_lock(hashtextextended('training_batch:' || NEW.batch_id::text, 0));
    PERFORM pg_advisory_xact_lock(hashtextextended('training_employee:' || NEW.employee_id::text, 0));

    v_last := hr.recently_trained(NEW.employee_id, v_batch.course_id, v_batch.start_date);
    IF v_last IS NOT NULL THEN
      NEW.repeat_warning := true;
      v_policy := hr.param('training_repeat_policy', v_batch.start_date);
      IF v_policy = 'block' THEN
        RAISE EXCEPTION 'Repeat training is blocked: the employee completed this course on %', v_last
          USING ERRCODE = 'check_violation';
      ELSIF coalesce(btrim(NEW.repeat_override_reason), '') = '' THEN
        RAISE EXCEPTION 'The employee completed this course on %; confirming needs a repeat_override_reason', v_last
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;

    IF EXISTS (SELECT 1
                 FROM hr.training_nominations n2
                 JOIN hr.training_batches b2 ON b2.id = n2.batch_id
                WHERE n2.employee_id = NEW.employee_id AND n2.id <> NEW.id
                  AND n2.status IN ('confirmed', 'released', 'attended')
                  AND b2.start_date <= v_batch.end_date AND b2.end_date >= v_batch.start_date) THEN
      RAISE EXCEPTION 'The employee already has a confirmed training that overlaps % .. %',
        v_batch.start_date, v_batch.end_date
        USING ERRCODE = 'check_violation';
    END IF;

    SELECT count(*) INTO v_count
      FROM hr.training_nominations n2
     WHERE n2.batch_id = NEW.batch_id AND n2.id <> NEW.id
       AND n2.status IN ('confirmed', 'released', 'attended', 'completed');
    IF v_count + 1 > v_batch.capacity THEN
      RAISE EXCEPTION 'Batch % is at capacity (%)', v_batch.batch_code, v_batch.capacity
        USING ERRCODE = 'check_violation';
    END IF;

  ELSIF NEW.status = 'released' AND OLD.status = 'confirmed' THEN
    IF NEW.release_date IS NULL OR NEW.release_date > v_batch.start_date THEN
      RAISE EXCEPTION 'A release needs release_date on or before the batch start %', v_batch.start_date
        USING ERRCODE = 'check_violation';
    END IF;

  ELSIF NEW.status = 'completed' AND OLD.status = 'attended' THEN
    IF v_batch.status NOT IN ('running', 'completed') THEN
      RAISE EXCEPTION 'A nomination is completed only while the batch is running or completed (batch is %)',
        v_batch.status
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.completed_on IS NULL OR NEW.completed_on < v_batch.start_date
       OR NEW.completed_on > v_batch.end_date + 30 THEN
      RAISE EXCEPTION 'completed_on must be between % and %', v_batch.start_date, v_batch.end_date + 30
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.certificate_no IS NULL THEN
      NEW.certificate_no := 'TRN-' || extract(year FROM NEW.completed_on)::integer || '-'
                            || hr.next_number('training_certificate_no');
    END IF;
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_training_nomination BEFORE INSERT OR UPDATE ON hr.training_nominations
  FOR EACH ROW EXECUTE FUNCTION hr.check_training_nomination();

-- Effects (SECURITY DEFINER; trg_20 has checked the caller):
--   confirmed: an accepted requisition_id becomes fulfilled;
--   released:  an attendance exemption of kind 'training' for the batch dates, linked by
--              training_nomination_id, inserted and then approved by the system
--              (approved_by = the releasing user);
--   withdrawn after release: revoked_at on that exemption, then attendance is processed
--              again for that employee for the batch dates up to today.
CREATE FUNCTION hr.training_nomination_effects() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_batch hr.training_batches%ROWTYPE;
  v_ex    uuid;
  v_d     date;
BEGIN
  SELECT * INTO v_batch FROM hr.training_batches WHERE id = NEW.batch_id;

  IF NEW.status = 'confirmed' AND NEW.requisition_id IS NOT NULL THEN
    UPDATE hr.training_requisitions SET status = 'fulfilled'
     WHERE id = NEW.requisition_id AND status = 'accepted';

  ELSIF NEW.status = 'released' THEN
    INSERT INTO hr.attendance_exemptions (employee_id, exemption_kind, from_date, to_date, order_no, reason,
                                          training_nomination_id)
    VALUES (NEW.employee_id, 'training', v_batch.start_date, v_batch.end_date, v_batch.order_no,
            'Training: ' || v_batch.batch_code, NEW.id)
    RETURNING id INTO v_ex;
    UPDATE hr.attendance_exemptions SET approved_by = hr.current_user_id() WHERE id = v_ex;

  ELSIF NEW.status = 'withdrawn' AND OLD.status = 'released' THEN
    UPDATE hr.attendance_exemptions SET revoked_at = now()
     WHERE training_nomination_id = NEW.id AND revoked_at IS NULL;
    FOR v_d IN SELECT g.d::date FROM generate_series(v_batch.start_date, least(v_batch.end_date, current_date),
                                                     interval '1 day') AS g (d) LOOP
      PERFORM hr.process_attendance_employee(NEW.employee_id, v_d);
    END LOOP;
  END IF;
  RETURN NULL;
END
$$;

CREATE TRIGGER trg_40_training_nomination_effects AFTER UPDATE ON hr.training_nominations
  FOR EACH ROW WHEN (OLD.status IS DISTINCT FROM NEW.status
                     AND NEW.status IN ('confirmed', 'released', 'withdrawn'))
  EXECUTE FUNCTION hr.training_nomination_effects();

-- Batch cancellation withdraws its open nominations (their effects revoke exemptions).
CREATE FUNCTION hr.training_batch_effects() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
BEGIN
  UPDATE hr.training_nominations SET status = 'withdrawn'
   WHERE batch_id = NEW.id AND status IN ('nominated', 'confirmed', 'released');
  RETURN NULL;
END
$$;

CREATE TRIGGER trg_40_training_batch_effects AFTER UPDATE ON hr.training_batches
  FOR EACH ROW WHEN (OLD.status IS DISTINCT FROM NEW.status AND NEW.status = 'cancelled')
  EXECUTE FUNCTION hr.training_batch_effects();

-- Attendance: as in 015, except that exemptions with revoked_at set are ignored.
CREATE OR REPLACE FUNCTION hr.process_attendance_core(p_date date, p_office_id uuid, p_employee_id uuid)
RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_day_start timestamptz;
  v_day_end   timestamptz;
  v_off       boolean;
  v_ot        integer;
  v_half      integer;
  v_general   uuid;
  v_rows      integer;
BEGIN
  v_day_start := (p_date::timestamp) AT TIME ZONE 'Asia/Dhaka';
  v_day_end   := ((p_date + 1)::timestamp) AT TIME ZONE 'Asia/Dhaka';
  v_off       := hr.is_weekly_off(p_date);
  v_ot        := hr.param('overtime_after_minutes', p_date)::integer;
  v_half      := hr.param('attendance_min_minutes_half_day', p_date)::integer;
  SELECT id INTO v_general FROM hr.shifts WHERE shift_code = 'general';
  IF v_general IS NULL THEN
    RAISE EXCEPTION 'Shift ''general'' does not exist (run the attendance seed)'
      USING ERRCODE = 'no_data_found';
  END IF;

  WITH pop AS (
    SELECT p.employee_id, p.office_id
      FROM hr.employee_postings p
      JOIN hr.employee_status_history sh
        ON sh.employee_id = p.employee_id
       AND sh.effective_from <= p_date AND (sh.effective_to IS NULL OR p_date < sh.effective_to)
      JOIN hr.employment_statuses st ON st.id = sh.status_id AND st.status_kind IN ('active', 'suspended')
     WHERE p.effective_from <= p_date AND (p.effective_to IS NULL OR p_date < p.effective_to)
       AND (p_employee_id IS NULL OR p.employee_id = p_employee_id)
       AND (p_office_id IS NULL
            OR p.office_id IN (SELECT d.id FROM hr.office_descendants(p_office_id) AS d (id)))
  ),
  hol AS (
    SELECT o.office_id, hr.is_holiday(o.office_id, p_date) AS is_hol
      FROM (SELECT DISTINCT office_id FROM pop) o
  ),
  base AS (
    SELECT b.employee_id, b.office_id, s.id AS shift_id,
           (p_date + s.start_time) AT TIME ZONE 'Asia/Dhaka' AS s_start,
           (p_date + s.end_time)   AT TIME ZONE 'Asia/Dhaka' AS s_end,
           s.late_grace_minutes AS late_grace, s.early_grace_minutes AS early_grace,
           (h.is_hol OR v_off) AS off_day, h.is_hol,
           lv.on_leave IS NOT NULL AS on_leave,
           ex.ex_status,
           coalesce(pu.n, 0) AS n, pu.fi,
           CASE WHEN pu.lo > pu.fi THEN pu.lo END AS lo,
           coalesce(pu.src, '{}') AS src
      FROM pop b
      JOIN hol h ON h.office_id = b.office_id
      LEFT JOIN LATERAL (
        SELECT o.shift_id FROM hr.employee_shift_overrides o
         WHERE o.employee_id = b.employee_id
           AND o.effective_from <= p_date AND (o.effective_to IS NULL OR p_date < o.effective_to)) ov ON true
      LEFT JOIN LATERAL (
        SELECT a.shift_id FROM hr.office_shift_assignments a
         WHERE a.office_id = b.office_id
           AND a.effective_from <= p_date AND (a.effective_to IS NULL OR p_date < a.effective_to)) oa ON true
      JOIN hr.shifts s ON s.id = coalesce(ov.shift_id, oa.shift_id, v_general)
      LEFT JOIN LATERAL (
        SELECT true AS on_leave
          FROM hr.leave_applications la
         WHERE la.employee_id = b.employee_id
           AND ((la.status = 'approved' AND la.from_date <= p_date AND la.to_date >= p_date)
                OR (la.status = 'curtailed' AND la.from_date <= p_date AND p_date < la.rejoined_on))
         LIMIT 1) lv ON true
      LEFT JOIN LATERAL (
        SELECT CASE x.exemption_kind WHEN 'tour' THEN 'tour' WHEN 'training' THEN 'training'
                                     ELSE 'official_duty' END AS ex_status
          FROM hr.attendance_exemptions x
         WHERE x.employee_id = b.employee_id AND x.approved_at IS NOT NULL AND x.revoked_at IS NULL
           AND x.from_date <= p_date AND x.to_date >= p_date
         ORDER BY CASE x.exemption_kind WHEN 'tour' THEN 1 WHEN 'training' THEN 2
                                        WHEN 'official_duty' THEN 3 ELSE 4 END
         LIMIT 1) ex ON true
      LEFT JOIN LATERAL (
        SELECT count(*) AS n, min(ap.punched_at) AS fi, max(ap.punched_at) AS lo,
               array_agg(DISTINCT ap.device_kind ORDER BY ap.device_kind) AS src
          FROM hr.attendance_punches ap
         WHERE ap.employee_id = b.employee_id AND ap.is_valid
           AND ap.punched_at >= v_day_start AND ap.punched_at < v_day_end) pu ON true
  ),
  mins AS (
    SELECT b.*,
           (b.on_leave OR b.ex_status IS NOT NULL) AS blocked,
           CASE WHEN b.n > 0 AND b.lo IS NOT NULL
                THEN floor(extract(epoch FROM (b.lo - b.fi)) / 60)::integer ELSE 0 END AS worked,
           CASE WHEN b.n > 0 AND b.fi > b.s_start + make_interval(mins => b.late_grace)
                THEN floor(extract(epoch FROM (b.fi - b.s_start)) / 60)::integer ELSE 0 END AS late_raw,
           CASE WHEN b.n > 0 AND b.lo IS NOT NULL AND b.lo < b.s_end - make_interval(mins => b.early_grace)
                THEN floor(extract(epoch FROM (b.s_end - b.lo)) / 60)::integer ELSE 0 END AS early_raw,
           CASE WHEN b.n > 0 AND b.lo IS NOT NULL
                     AND floor(extract(epoch FROM (b.lo - b.s_end)) / 60) >= v_ot
                THEN floor(extract(epoch FROM (b.lo - b.s_end)) / 60)::integer ELSE 0 END AS ot_raw
      FROM base b
  ),
  rows_out AS (
    SELECT m.employee_id, m.office_id, m.shift_id,
           CASE WHEN NOT m.blocked AND m.n > 0 THEN m.fi END                             AS first_in,
           CASE WHEN NOT m.blocked AND m.n > 0 THEN m.lo END                             AS last_out,
           CASE WHEN NOT m.blocked THEN m.worked ELSE 0 END                              AS worked_minutes,
           CASE WHEN NOT m.blocked AND NOT m.off_day THEN m.late_raw ELSE 0 END          AS late_minutes,
           CASE WHEN NOT m.blocked AND NOT m.off_day THEN m.early_raw ELSE 0 END         AS early_exit_minutes,
           CASE WHEN m.blocked THEN 0
                WHEN m.off_day THEN m.worked
                ELSE m.ot_raw END                                                        AS overtime_minutes,
           (NOT m.blocked AND m.n > 0 AND m.lo IS NULL)                                  AS missing_out,
           (NOT m.blocked AND m.n > 0 AND m.off_day)                                     AS holiday_work,
           CASE WHEN m.on_leave THEN 'leave'
                WHEN m.ex_status IS NOT NULL THEN m.ex_status
                WHEN m.off_day AND m.n = 0 THEN CASE WHEN m.is_hol THEN 'holiday' ELSE 'weekly_off' END
                WHEN m.off_day THEN 'present'
                WHEN m.n = 0 THEN 'absent'
                WHEN m.lo IS NOT NULL AND m.worked < v_half THEN 'half_day'
                WHEN m.late_raw > 0 THEN 'late'
                ELSE 'present' END                                                       AS day_status,
           CASE WHEN NOT m.blocked THEN m.src ELSE '{}'::text[] END                      AS sources
      FROM mins m
  )
  INSERT INTO hr.attendance_days AS ad
         (employee_id, att_date, office_id, shift_id, first_in, last_out, worked_minutes, late_minutes,
          early_exit_minutes, overtime_minutes, missing_out, holiday_work, day_status, sources,
          is_manual, processed_at)
  SELECT r.employee_id, p_date, r.office_id, r.shift_id, r.first_in, r.last_out, r.worked_minutes,
         r.late_minutes, r.early_exit_minutes, r.overtime_minutes, r.missing_out, r.holiday_work,
         r.day_status, r.sources, false, now()
    FROM rows_out r
  ON CONFLICT (employee_id, att_date) DO UPDATE
     SET office_id          = EXCLUDED.office_id,
         shift_id           = EXCLUDED.shift_id,
         first_in           = EXCLUDED.first_in,
         last_out           = EXCLUDED.last_out,
         worked_minutes     = EXCLUDED.worked_minutes,
         late_minutes       = EXCLUDED.late_minutes,
         early_exit_minutes = EXCLUDED.early_exit_minutes,
         overtime_minutes   = EXCLUDED.overtime_minutes,
         missing_out        = EXCLUDED.missing_out,
         holiday_work       = EXCLUDED.holiday_work,
         day_status         = EXCLUDED.day_status,
         sources            = EXCLUDED.sources,
         processed_at       = EXCLUDED.processed_at
   WHERE NOT ad.is_manual
     AND (ad.office_id, ad.shift_id, ad.first_in, ad.last_out, ad.worked_minutes, ad.late_minutes,
          ad.early_exit_minutes, ad.overtime_minutes, ad.missing_out, ad.holiday_work, ad.day_status,
          ad.sources)
         IS DISTINCT FROM
         (EXCLUDED.office_id, EXCLUDED.shift_id, EXCLUDED.first_in, EXCLUDED.last_out,
          EXCLUDED.worked_minutes, EXCLUDED.late_minutes, EXCLUDED.early_exit_minutes,
          EXCLUDED.overtime_minutes, EXCLUDED.missing_out, EXCLUDED.holiday_work, EXCLUDED.day_status,
          EXCLUDED.sources);
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  RETURN v_rows;
END
$$;

-- =====================================================================================
-- F. External / legacy training
-- =====================================================================================

CREATE TABLE hr.employee_external_trainings (
  id                      uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id             uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  course_title            TEXT        NOT NULL,
  institute_text          TEXT        NOT NULL,
  from_date               DATE        NOT NULL,
  to_date                 DATE        NOT NULL,
  duration_value          SMALLINT    NULL CHECK (duration_value > 0),
  duration_unit           TEXT        NULL CHECK (duration_unit IN ('days', 'weeks', 'months', 'years')),
  certificate_document_id uuid        NULL REFERENCES hr.documents (id) ON DELETE RESTRICT,
  remarks                 TEXT        NULL,
  created_at              timestamptz NOT NULL DEFAULT now(),
  updated_at              timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT employee_external_trainings_dates_ck CHECK (to_date >= from_date),
  CONSTRAINT employee_external_trainings_duration_ck CHECK ((duration_value IS NULL) = (duration_unit IS NULL))
);
CREATE INDEX employee_external_trainings_employee_id_idx             ON hr.employee_external_trainings (employee_id);
CREATE INDEX employee_external_trainings_certificate_document_id_idx ON hr.employee_external_trainings (certificate_document_id);
SELECT hr.attach_standard_triggers('hr.employee_external_trainings');

-- =====================================================================================
-- G. Feedback
-- =====================================================================================

CREATE TABLE hr.training_feedback (
  id            uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  nomination_id uuid        NOT NULL REFERENCES hr.training_nominations (id) ON DELETE RESTRICT,
  feedback_kind TEXT        NOT NULL CHECK (feedback_kind IN ('trainee', 'instructor')),
  rating_x100   INTEGER     NOT NULL CHECK (rating_x100 BETWEEN 100 AND 500),
  comments      TEXT        NULL,
  submitted_by  uuid        NOT NULL DEFAULT hr.current_user_id()
                  REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now(),
  -- Also serves the nomination_id foreign key.
  CONSTRAINT training_feedback_nomination_kind_uq UNIQUE (nomination_id, feedback_kind)
);
CREATE INDEX training_feedback_submitted_by_idx ON hr.training_feedback (submitted_by);
SELECT hr.attach_standard_triggers('hr.training_feedback');

-- Only for attended or completed nominations; 'trainee' only by the trainee's own user;
-- 'instructor' only by the batch coordinator's user or with edit on training.
CREATE FUNCTION hr.check_training_feedback() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system boolean := current_user = 'rakub_owner';
  v_emp    uuid;
  v_status text;
  v_coord  uuid;
  v_mine   uuid    := hr.current_employee_id();
BEGIN
  SELECT n.employee_id, n.status, b.coordinator_employee_id INTO v_emp, v_status, v_coord
    FROM hr.training_nominations n JOIN hr.training_batches b ON b.id = n.batch_id
   WHERE n.id = NEW.nomination_id;

  IF NEW.feedback_kind = 'trainee' THEN
    IF NOT v_system AND (v_emp IS NULL OR v_mine IS DISTINCT FROM v_emp) THEN
      RAISE EXCEPTION 'Trainee feedback can be given only by the trainee'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
  ELSIF NOT v_system
        AND NOT ((v_coord IS NOT NULL AND v_mine IS NOT DISTINCT FROM v_coord)
                 OR hr.has_permission('training', 'edit')) THEN
    RAISE EXCEPTION 'Instructor feedback needs the batch coordinator or edit on training'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF v_status IS NULL THEN
    RAISE EXCEPTION 'Nomination % does not exist or is not visible', NEW.nomination_id
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF v_status NOT IN ('attended', 'completed') THEN
    RAISE EXCEPTION 'Feedback is only for attended or completed nominations (this one is %)', v_status
      USING ERRCODE = 'check_violation';
  END IF;
  IF NOT v_system AND NEW.submitted_by IS DISTINCT FROM hr.current_user_id() THEN
    RAISE EXCEPTION 'submitted_by must be the current user'
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_training_feedback BEFORE INSERT ON hr.training_feedback
  FOR EACH ROW EXECUTE FUNCTION hr.check_training_feedback();

-- =====================================================================================
-- H. Functions and views
-- =====================================================================================

-- Participants of batches: course, batch dates overlapping p_from .. p_to and the
-- nomination's office in the p_office_id tree, each when given. RLS applies.
CREATE FUNCTION hr.training_participants(p_course_id uuid DEFAULT NULL, p_from date DEFAULT NULL,
                                         p_to date DEFAULT NULL, p_office_id uuid DEFAULT NULL)
RETURNS TABLE (employee_id uuid, employee_no text, employee_name_en text, designation_name_en text,
               office_name_en text, course_title_en text, batch_code text, start_date date, end_date date,
               status text, certificate_no text)
LANGUAGE sql STABLE
SET search_path = hr, pg_temp
AS $$
  SELECT n.employee_id, e.employee_no, nm.name_en, d.name_en, o.name_en, c.title_en, b.batch_code,
         b.start_date, b.end_date, n.status, n.certificate_no
    FROM hr.training_nominations n
    JOIN hr.training_batches b ON b.id = n.batch_id
    JOIN hr.training_courses c ON c.id = b.course_id
    JOIN hr.employees e        ON e.id = n.employee_id
    JOIN hr.designations d     ON d.id = n.designation_id
    JOIN hr.offices o          ON o.id = n.office_id
    LEFT JOIN hr.employee_names nm
           ON nm.employee_id = n.employee_id
          AND nm.effective_from <= current_date
          AND (nm.effective_to IS NULL OR current_date < nm.effective_to)
   WHERE (p_course_id IS NULL OR b.course_id = p_course_id)
     AND (p_from IS NULL OR b.end_date >= p_from)
     AND (p_to IS NULL OR b.start_date <= p_to)
     AND (p_office_id IS NULL OR n.office_id IN (SELECT x.id FROM hr.office_descendants(p_office_id) AS x (id)))
   ORDER BY b.start_date, b.batch_code, e.employee_no
$$;

-- Per course category for p_fiscal_year and the year before (fiscal year of the batch
-- start; cancelled batches excluded): in-house and external batches (not workshops),
-- workshop batches, and participants (attended or completed nominations).
CREATE FUNCTION hr.fy_training_summary(p_fiscal_year smallint)
RETURNS TABLE (fiscal_year smallint, category text, in_house_batches integer, external_batches integer,
               workshops integer, participants integer)
LANGUAGE sql STABLE
SET search_path = hr, pg_temp
AS $$
  SELECT hr.fiscal_year_of(b.start_date),
         coalesce(c.category, ''),
         count(*) FILTER (WHERE NOT c.is_workshop AND b.delivery = 'in_house')::integer,
         count(*) FILTER (WHERE NOT c.is_workshop AND b.delivery = 'external')::integer,
         count(*) FILTER (WHERE c.is_workshop)::integer,
         coalesce(sum(np.participants), 0)::integer
    FROM hr.training_batches b
    JOIN hr.training_courses c ON c.id = b.course_id
    LEFT JOIN LATERAL (SELECT count(*) AS participants FROM hr.training_nominations n
                        WHERE n.batch_id = b.id AND n.status IN ('attended', 'completed')) np ON true
   WHERE b.status <> 'cancelled'
     AND hr.fiscal_year_of(b.start_date) IN (p_fiscal_year, p_fiscal_year - 1)
   GROUP BY 1, 2
   ORDER BY 1 DESC, 2
$$;

CREATE VIEW hr.v_employee_training_history WITH (security_invoker = true) AS
SELECT h.employee_id,
       e.employee_no,
       h.source,
       h.course_title,
       h.institute,
       h.from_date,
       h.to_date,
       h.duration_value,
       h.duration_unit,
       h.certificate_no
  FROM (
    SELECT n.employee_id, 'batch'::text AS source, c.title_en AS course_title, i.name_en AS institute,
           b.start_date AS from_date, b.end_date AS to_date, c.duration_value, c.duration_unit,
           n.certificate_no
      FROM hr.training_nominations n
      JOIN hr.training_batches b    ON b.id = n.batch_id
      JOIN hr.training_courses c    ON c.id = b.course_id
      JOIN hr.training_institutes i ON i.id = b.institute_id
     WHERE n.status = 'completed'
    UNION ALL
    SELECT x.employee_id, 'external', x.course_title, x.institute_text, x.from_date, x.to_date,
           x.duration_value, x.duration_unit, NULL::text
      FROM hr.employee_external_trainings x
  ) h
  JOIN hr.employees e ON e.id = h.employee_id;

CREATE VIEW hr.v_training_calendar_status WITH (security_invoker = true) AS
SELECT cal.fiscal_year,
       ci.id                   AS calendar_item_id,
       ci.course_id,
       c.course_code,
       c.title_en              AS course_title_en,
       ci.planned_batches,
       ci.total_trainees       AS planned_trainees,
       coalesce(x.actual_batches, 0)     AS actual_batches,
       coalesce(x.completed_trainees, 0) AS completed_trainees
  FROM hr.training_calendar_items ci
  JOIN hr.training_calendars cal ON cal.id = ci.calendar_id
  JOIN hr.training_courses c     ON c.id = ci.course_id
  LEFT JOIN LATERAL (
    SELECT count(*)::integer AS actual_batches,
           coalesce(sum(nc.completed), 0)::integer AS completed_trainees
      FROM hr.training_batches b
      LEFT JOIN LATERAL (SELECT count(*) AS completed FROM hr.training_nominations n
                          WHERE n.batch_id = b.id AND n.status = 'completed') nc ON true
     WHERE b.calendar_item_id = ci.id AND b.status <> 'cancelled'
  ) x ON true;

CREATE VIEW hr.v_courses_not_arranged WITH (security_invoker = true) AS
SELECT s.* FROM hr.v_training_calendar_status s WHERE s.actual_batches < s.planned_batches;

CREATE VIEW hr.v_course_wise_training WITH (security_invoker = true) AS
SELECT c.id                              AS course_id,
       c.course_code,
       c.title_en                        AS course_title_en,
       hr.fiscal_year_of(b.start_date)   AS fiscal_year,
       count(*)::integer                 AS batches,
       coalesce(sum(nt.trainees), 0)::integer AS trainees
  FROM hr.training_batches b
  JOIN hr.training_courses c ON c.id = b.course_id
  LEFT JOIN LATERAL (SELECT count(*) AS trainees FROM hr.training_nominations n
                      WHERE n.batch_id = b.id AND n.status IN ('attended', 'completed')) nt ON true
 WHERE b.status <> 'cancelled'
 GROUP BY c.id, c.course_code, c.title_en, hr.fiscal_year_of(b.start_date);

-- =====================================================================================
-- I. Row-level security
-- =====================================================================================

ALTER TABLE hr.training_institutes         ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.training_institutes         FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.training_courses            ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.training_courses            FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.training_calendars          ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.training_calendars          FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.training_calendar_items     ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.training_calendar_items     FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.training_batches            ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.training_batches            FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.training_requisitions       ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.training_requisitions       FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.training_nominations        ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.training_nominations        FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_external_trainings ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_external_trainings FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.training_feedback           ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.training_feedback           FORCE ROW LEVEL SECURITY;

CREATE POLICY owner_all ON hr.training_institutes         FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.training_courses            FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.training_calendars          FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.training_calendar_items     FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.training_batches            FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.training_requisitions       FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.training_nominations        FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.employee_external_trainings FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.training_feedback           FOR ALL TO rakub_owner USING (true) WITH CHECK (true);

-- Masters: readable by everyone signed in; writes need edit on training.
CREATE POLICY training_institutes_select ON hr.training_institutes FOR SELECT TO rakub_app, rakub_report USING (true);
CREATE POLICY training_institutes_insert ON hr.training_institutes FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('training', 'edit')));
CREATE POLICY training_institutes_update ON hr.training_institutes FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('training', 'edit')))
  WITH CHECK ((SELECT hr.has_permission('training', 'edit')));

CREATE POLICY training_courses_select ON hr.training_courses FOR SELECT TO rakub_app, rakub_report USING (true);
CREATE POLICY training_courses_insert ON hr.training_courses FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('training', 'edit')));
CREATE POLICY training_courses_update ON hr.training_courses FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('training', 'edit')))
  WITH CHECK ((SELECT hr.has_permission('training', 'edit')));

-- Calendars, calendar items and batches: view to read; create to insert; edit or
-- approve to update (the triggers decide which step each may take).
CREATE POLICY training_calendars_select ON hr.training_calendars FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('training', 'view')));
CREATE POLICY training_calendars_insert ON hr.training_calendars FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('training', 'create')));
CREATE POLICY training_calendars_update ON hr.training_calendars FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('training', 'edit')) OR (SELECT hr.has_permission('training', 'approve')))
  WITH CHECK ((SELECT hr.has_permission('training', 'edit')) OR (SELECT hr.has_permission('training', 'approve')));

CREATE POLICY training_calendar_items_select ON hr.training_calendar_items FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('training', 'view')));
CREATE POLICY training_calendar_items_insert ON hr.training_calendar_items FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('training', 'create')));
CREATE POLICY training_calendar_items_update ON hr.training_calendar_items FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('training', 'create')) OR (SELECT hr.has_permission('training', 'edit')))
  WITH CHECK ((SELECT hr.has_permission('training', 'create')) OR (SELECT hr.has_permission('training', 'edit')));

CREATE POLICY training_batches_select ON hr.training_batches FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('training', 'view')));
CREATE POLICY training_batches_insert ON hr.training_batches FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('training', 'create')));
CREATE POLICY training_batches_update ON hr.training_batches FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('training', 'edit')) OR (SELECT hr.has_permission('training', 'approve')))
  WITH CHECK ((SELECT hr.has_permission('training', 'edit')) OR (SELECT hr.has_permission('training', 'approve')));

-- Requisitions: by the requesting office's scope.
CREATE POLICY training_requisitions_select ON hr.training_requisitions FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('training', 'view')) AND hr.can_see_office(office_id));
CREATE POLICY training_requisitions_insert ON hr.training_requisitions FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('training', 'create')) AND hr.can_see_office(office_id));
CREATE POLICY training_requisitions_update ON hr.training_requisitions FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('training', 'approve')) AND hr.can_see_office(office_id))
  WITH CHECK ((SELECT hr.has_permission('training', 'approve')) AND hr.can_see_office(office_id));

-- Nominations and external trainings: view and the employee visible, or own rows.
CREATE POLICY training_nominations_select ON hr.training_nominations FOR SELECT TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('training', 'view')) AND hr.can_see_employee(employee_id))
         OR employee_id = (SELECT hr.current_employee_id()));
CREATE POLICY training_nominations_insert ON hr.training_nominations FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('training', 'create')) AND hr.can_see_employee(employee_id));
CREATE POLICY training_nominations_update ON hr.training_nominations FOR UPDATE TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('training', 'edit')) OR (SELECT hr.has_permission('training', 'approve')))
         AND hr.can_see_employee(employee_id))
  WITH CHECK (((SELECT hr.has_permission('training', 'edit')) OR (SELECT hr.has_permission('training', 'approve')))
              AND hr.can_see_employee(employee_id));

CREATE POLICY employee_external_trainings_select ON hr.employee_external_trainings FOR SELECT TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('training', 'view')) AND hr.can_see_employee(employee_id))
         OR employee_id = (SELECT hr.current_employee_id()));
CREATE POLICY employee_external_trainings_insert ON hr.employee_external_trainings FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('training', 'create')) AND hr.can_see_employee(employee_id));
CREATE POLICY employee_external_trainings_update ON hr.employee_external_trainings FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('training', 'edit')) AND hr.can_see_employee(employee_id))
  WITH CHECK ((SELECT hr.has_permission('training', 'edit')) AND hr.can_see_employee(employee_id));

-- Feedback: view on training, or feedback on the user's own nomination. Insert by the
-- current user (the trigger enforces who may give which kind). No update policy.
CREATE POLICY training_feedback_select ON hr.training_feedback FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('training', 'view'))
         OR EXISTS (SELECT 1 FROM hr.training_nominations n
                     WHERE n.id = training_feedback.nomination_id
                       AND n.employee_id = (SELECT hr.current_employee_id())));
CREATE POLICY training_feedback_insert ON hr.training_feedback FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (submitted_by = (SELECT hr.current_user_id()));

-- =====================================================================================
-- Grants
-- =====================================================================================

-- Default privileges gave rakub_app INSERT and UPDATE on the views too; they are read-only.
REVOKE INSERT, UPDATE ON hr.v_employee_training_history, hr.v_training_calendar_status,
                         hr.v_courses_not_arranged, hr.v_course_wise_training FROM rakub_app;
GRANT SELECT ON hr.v_employee_training_history, hr.v_training_calendar_status,
                hr.v_courses_not_arranged, hr.v_course_wise_training TO rakub_app, rakub_report;

GRANT EXECUTE ON FUNCTION hr.recently_trained(uuid, uuid, date)                  TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.training_participants(uuid, date, date, uuid)       TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.fy_training_summary(smallint)                       TO rakub_app, rakub_report;
-- hr.process_attendance_core keeps no grant; trigger and effect functions: no grants.

SELECT hr.assert_rls_conventions();

COMMIT;
