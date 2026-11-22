-- 023_reports_final.sql  (spec 23 - Reports, authorised signature numbers and final
-- database check; source spec item 25 a-t, Annex-I reporting, search and printing)
-- Run as rakub_owner (via db/tools/migrate.ps1).
-- Authorised signature numbers with cancel (25.h); a report catalogue with one row per
-- report named in item 25 (seeded by db/seed/023_reports.sql); the report views and
-- functions item 25 needs that no earlier step provides; safe ad-hoc reporting and
-- advanced search; a report run log for the printed date / time / operator stamp; and
-- hr.database_health().
--
-- Money is whole poisha (BIGINT); every report view shows money both as *_poisha and as
-- formatted text (*_taka, via hr.format_taka). Every view is security_invoker, so the
-- RLS of the underlying tables decides what each user sees.
--
-- Actors:
--   own    - the employee linked to the current user (hr.current_employee_id());
--   system - current_user = rakub_owner, i.e. inside SECURITY DEFINER functions; they
--            check the caller's permission themselves.
--
-- Replaces one earlier function (as the spec requires):
--   hr.separation_effects (009): body unchanged, then the employee's active authorised
--   signature is cancelled with reason 'separation'.
--
-- Dependencies on later-numbered or unbuilt steps (spec 23 assumes steps 01-22 are
-- applied; this migration fails until they are):
--   step 17 - hr.audits, hr.audit_observations, hr.observation_persons, hr.show_causes
--             (hr.v_discipline_case_report);
--   step 21 - hr.pay_components, hr.pay_runs, hr.pay_calendars, hr.pay_run_employees,
--             hr.pay_run_lines (report_group column, hr.v_risk_charge).
--   The catalogue seed also points at views of steps 16, 17 and 22; hr.report_coverage()
--   lists any that are missing.
--
-- hr.database_health() checks exactly what spec 23 F lists, with no exclusions, and is
-- owner-only (no EXECUTE for rakub_app or rakub_report).

BEGIN;

-- =====================================================================================
-- Shared helper: money as text
-- =====================================================================================

-- 544100 -> '5,441.00'; -1050 -> '-10.50'; NULL -> NULL.
CREATE FUNCTION hr.format_taka(p_poisha bigint) RETURNS text
LANGUAGE sql IMMUTABLE
SET search_path = hr, pg_temp
AS $$
  SELECT CASE WHEN p_poisha IS NULL THEN NULL
              ELSE CASE WHEN p_poisha < 0 THEN '-' ELSE '' END
                   || to_char(abs(p_poisha) / 100, 'FM999,999,999,999,990')
                   || '.' || lpad((abs(p_poisha) % 100)::text, 2, '0')
         END
$$;

-- =====================================================================================
-- A. Authorised signature numbers (25.h)
-- =====================================================================================

CREATE TABLE hr.authorised_signatures (
  id                    uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  signature_no          TEXT        NOT NULL UNIQUE,      -- 'S-' || next_number when empty
  employee_id           uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  signature_document_id uuid        NULL REFERENCES hr.documents (id) ON DELETE RESTRICT,
  valid_from            DATE        NOT NULL,
  cancelled_on          DATE        NULL,
  cancel_reason         TEXT        NULL,
  status                TEXT        NOT NULL DEFAULT 'draft'
                          CHECK (status IN ('draft', 'active', 'cancelled')),
  created_by            uuid        NOT NULL DEFAULT hr.current_user_id()
                          REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  issued_by             uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  issued_at             timestamptz NULL,
  cancelled_by          uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  created_at            timestamptz NOT NULL DEFAULT now(),
  updated_at            timestamptz NOT NULL DEFAULT now(),
  CHECK (status <> 'cancelled' OR cancelled_on IS NOT NULL),
  CHECK (status <> 'active' OR (issued_by IS NOT NULL AND issued_at IS NOT NULL))
);
CREATE INDEX authorised_signatures_employee_id_idx           ON hr.authorised_signatures (employee_id);
CREATE INDEX authorised_signatures_signature_document_id_idx ON hr.authorised_signatures (signature_document_id);
CREATE INDEX authorised_signatures_created_by_idx            ON hr.authorised_signatures (created_by);
CREATE INDEX authorised_signatures_issued_by_idx             ON hr.authorised_signatures (issued_by);
CREATE INDEX authorised_signatures_cancelled_by_idx          ON hr.authorised_signatures (cancelled_by);
-- At most one active signature per employee.
CREATE UNIQUE INDEX authorised_signatures_one_active_uq
  ON hr.authorised_signatures (employee_id) WHERE status = 'active';
SELECT hr.attach_standard_triggers('hr.authorised_signatures');

-- Insert: a draft; signature_no 'S-' || hr.next_number('authorised_signature_no') when
-- empty (the sequence keeps its empty prefix from step 01, so numbers are 'S-NNNNN');
-- signature_document_id defaults to the employee's; created_by is the current user.
-- Transitions:
--   draft  -> active    employee_records 'approve', not created_by; employee status kind
--                       'active'; sets issued_by / issued_at
--   draft  -> cancelled employee_records 'edit'; cancelled_on defaults to today
--   active -> cancelled cancel_reason and cancelled_on required; 'approve' by someone
--                       other than issued_by (the system - a separation - is exempt)
--   cancelled never changes; an active signature changes only by being cancelled;
--   signature_no and employee_id never change.
CREATE FUNCTION hr.check_authorised_signature() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system boolean := current_user = 'rakub_owner';
  v_me     uuid    := hr.current_user_id();
  v_kind   text;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.status IS DISTINCT FROM 'draft' THEN
      RAISE EXCEPTION 'A new authorised signature must be a draft (got %)', NEW.status
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system AND NEW.created_by IS DISTINCT FROM v_me THEN
      RAISE EXCEPTION 'created_by must be the current user'
        USING ERRCODE = 'check_violation';
    END IF;
    NEW.issued_by    := NULL;
    NEW.issued_at    := NULL;
    NEW.cancelled_by := NULL;
    NEW.cancelled_on := NULL;
    IF NEW.signature_no IS NULL OR btrim(NEW.signature_no) = '' THEN
      NEW.signature_no := 'S-' || hr.next_number('authorised_signature_no');
    END IF;
    IF NEW.signature_document_id IS NULL THEN
      SELECT e.signature_document_id INTO NEW.signature_document_id
        FROM hr.employees e WHERE e.id = NEW.employee_id;
    END IF;
    RETURN NEW;
  END IF;

  -- UPDATE
  IF OLD.status = 'cancelled' THEN
    RAISE EXCEPTION 'Authorised signature % is cancelled; a cancelled signature never changes', OLD.signature_no
      USING ERRCODE = 'check_violation';
  END IF;
  IF NEW.signature_no IS DISTINCT FROM OLD.signature_no OR NEW.employee_id IS DISTINCT FROM OLD.employee_id
     OR NEW.created_by IS DISTINCT FROM OLD.created_by THEN
    RAISE EXCEPTION 'signature_no, employee_id and created_by of an authorised signature never change'
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.status = OLD.status THEN
    IF OLD.status = 'active' THEN
      RAISE EXCEPTION 'Active authorised signature % can only be cancelled', OLD.signature_no
        USING ERRCODE = 'check_violation';
    END IF;
    -- draft: valid_from and signature_document_id may change; nothing else.
    IF NEW.issued_by IS DISTINCT FROM OLD.issued_by OR NEW.issued_at IS DISTINCT FROM OLD.issued_at
       OR NEW.cancelled_by IS DISTINCT FROM OLD.cancelled_by OR NEW.cancelled_on IS DISTINCT FROM OLD.cancelled_on THEN
      RAISE EXCEPTION 'Issue and cancel details are set only by the status change'
        USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
  END IF;

  IF OLD.status = 'draft' AND NEW.status = 'active' THEN
    IF NOT v_system THEN
      IF NOT hr.has_permission('employee_records', 'approve') THEN
        RAISE EXCEPTION 'Issuing an authorised signature needs approve on employee_records'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      IF v_me IS NOT DISTINCT FROM OLD.created_by THEN
        RAISE EXCEPTION 'The creator cannot approve their own authorised signature %', OLD.signature_no
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
    SELECT s.status_kind INTO v_kind
      FROM hr.employees e JOIN hr.employment_statuses s ON s.id = e.current_status_id
     WHERE e.id = NEW.employee_id;
    IF v_kind IS DISTINCT FROM 'active' THEN
      RAISE EXCEPTION 'An authorised signature is issued only to an employee whose status is active (status kind %)',
        coalesce(v_kind, 'none')
        USING ERRCODE = 'check_violation';
    END IF;
    NEW.issued_by    := v_me;
    NEW.issued_at    := now();
    NEW.cancelled_by := NULL;
    NEW.cancelled_on := NULL;
    RETURN NEW;

  ELSIF OLD.status = 'draft' AND NEW.status = 'cancelled' THEN
    IF NOT v_system AND NOT hr.has_permission('employee_records', 'edit') THEN
      RAISE EXCEPTION 'Cancelling a draft authorised signature needs edit on employee_records'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    NEW.cancelled_on := coalesce(NEW.cancelled_on, current_date);
    NEW.cancelled_by := coalesce(v_me, NEW.cancelled_by);
    RETURN NEW;

  ELSIF OLD.status = 'active' AND NEW.status = 'cancelled' THEN
    IF coalesce(btrim(NEW.cancel_reason), '') = '' OR NEW.cancelled_on IS NULL THEN
      RAISE EXCEPTION 'Cancelling an active authorised signature needs cancel_reason and cancelled_on'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system THEN
      IF NOT hr.has_permission('employee_records', 'approve') THEN
        RAISE EXCEPTION 'Cancelling an authorised signature needs approve on employee_records'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      IF v_me IS NOT DISTINCT FROM OLD.issued_by THEN
        RAISE EXCEPTION 'The issuer cannot cancel the authorised signature % they issued', OLD.signature_no
          USING ERRCODE = 'check_violation';
      END IF;
      NEW.cancelled_by := v_me;
    END IF;
    RETURN NEW;
  END IF;

  RAISE EXCEPTION 'An authorised signature cannot go from % to %', OLD.status, NEW.status
    USING ERRCODE = 'check_violation';
END
$$;

CREATE TRIGGER trg_20_authorised_signature BEFORE INSERT OR UPDATE ON hr.authorised_signatures
  FOR EACH ROW EXECUTE FUNCTION hr.check_authorised_signature();

-- Unchanged from 009, then: the employee's active authorised signature is cancelled
-- (reason 'separation', cancelled_on = the separation's effective date, cancelled_by =
-- the issuing user). SECURITY DEFINER: a system change, exempt from the issuer rule.
CREATE OR REPLACE FUNCTION hr.separation_effects() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_code text := CASE NEW.separation_kind WHEN 'removed' THEN 'dismissed' ELSE NEW.separation_kind END;
BEGIN
  IF NOT (NEW.issued_by IS NOT DISTINCT FROM NEW.created_by
          AND NEW.comments IS NOT DISTINCT FROM 'system: PRL/retirement job') THEN
    PERFORM hr.assert_can_edit_employee('service_events', NEW.employee_id);
  END IF;

  UPDATE hr.employee_postings
     SET effective_to = NEW.effective_date
   WHERE employee_id = NEW.employee_id
     AND effective_to IS NULL
     AND effective_from < NEW.effective_date;

  PERFORM hr.close_status_and_insert(NEW.employee_id, v_code, NEW.effective_date,
                                     NEW.order_no, NEW.reason);

  UPDATE hr.suspensions
     SET status          = 'revoked',
         revoked_on      = NEW.effective_date,
         revoke_outcome  = 'separated',
         revoke_order_no = NEW.order_no
   WHERE employee_id = NEW.employee_id AND status = 'issued';

  UPDATE hr.authorised_signatures
     SET status        = 'cancelled',
         cancelled_on  = NEW.effective_date,
         cancel_reason = 'separation',
         cancelled_by  = NEW.issued_by
   WHERE employee_id = NEW.employee_id AND status = 'active';

  PERFORM hr.refresh_employee_current(current_date, NEW.employee_id);
  RETURN NULL;
END
$$;

CREATE VIEW hr.v_authorised_signatures WITH (security_invoker = true) AS
SELECT s.id              AS signature_id,
       s.signature_no,
       s.employee_id,
       e.employee_no,
       n.name_en         AS employee_name_en,
       d.name_en         AS designation_name_en,
       o.name_en         AS office_name_en,
       s.valid_from,
       s.status,
       s.cancelled_on,
       s.cancel_reason
  FROM hr.authorised_signatures s
  JOIN hr.employees e ON e.id = s.employee_id
  LEFT JOIN hr.employee_names n
         ON n.employee_id = e.id
        AND n.effective_from <= current_date
        AND (n.effective_to IS NULL OR current_date < n.effective_to)
  LEFT JOIN hr.designations d ON d.id = e.current_designation_id
  LEFT JOIN hr.offices      o ON o.id = e.current_office_id;

-- =====================================================================================
-- B. Report catalogue (item 25, Annex-I)
-- =====================================================================================

CREATE TABLE hr.report_catalogue (
  id             uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  report_code    TEXT        NOT NULL UNIQUE CHECK (report_code ~ '^[a-z][a-z0-9_]*$'),
  name_en        TEXT        NOT NULL,
  spec_ref       TEXT        NOT NULL UNIQUE,              -- one row per named report
  module_code    TEXT        NULL,
  source_kind    TEXT        NOT NULL CHECK (source_kind IN ('view', 'function')),
  source_object  TEXT        NOT NULL,                     -- 'hr.v_x' or 'hr.f(argtypes)'
  resource_code  TEXT        NOT NULL REFERENCES hr.resources (resource_code) ON DELETE RESTRICT,
  parameters     jsonb       NOT NULL DEFAULT '[]',
  output_formats TEXT[]      NOT NULL DEFAULT '{screen,pdf,xlsx,docx,html}'
                   CHECK (cardinality(output_formats) > 0
                          AND output_formats <@ ARRAY['screen', 'pdf', 'xlsx', 'docx', 'html']::text[]),
  is_document    BOOLEAN     NOT NULL DEFAULT false,
  is_active      BOOLEAN     NOT NULL DEFAULT true,
  sort_order     SMALLINT    NOT NULL DEFAULT 100,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX report_catalogue_resource_code_idx ON hr.report_catalogue (resource_code);
SELECT hr.attach_standard_triggers('hr.report_catalogue');

-- parameters is an array of {name, type, required}: name non-empty text, type one of
-- date, date_range, office, fiscal_year, month, employee, text; required boolean.
CREATE FUNCTION hr.check_report_catalogue() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_p jsonb;
BEGIN
  IF jsonb_typeof(NEW.parameters) <> 'array' THEN
    RAISE EXCEPTION 'Report %: parameters must be a JSON array', NEW.report_code
      USING ERRCODE = 'check_violation';
  END IF;
  FOR v_p IN SELECT value FROM jsonb_array_elements(NEW.parameters) LOOP
    IF jsonb_typeof(v_p) <> 'object'
       OR coalesce(btrim(v_p ->> 'name'), '') = ''
       OR coalesce(v_p ->> 'type', '') NOT IN ('date', 'date_range', 'office', 'fiscal_year', 'month',
                                              'employee', 'text')
       OR jsonb_typeof(v_p -> 'required') IS DISTINCT FROM 'boolean' THEN
      RAISE EXCEPTION 'Report %: invalid parameter %', NEW.report_code, v_p
        USING ERRCODE = 'check_violation';
    END IF;
  END LOOP;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_report_catalogue BEFORE INSERT OR UPDATE ON hr.report_catalogue
  FOR EACH ROW EXECUTE FUNCTION hr.check_report_catalogue();

-- True when the report is active and the current user has 'view' on its resource.
CREATE FUNCTION hr.can_run_report(p_report_code text) RETURNS boolean
LANGUAGE sql STABLE
SET search_path = hr, pg_temp
AS $$
  SELECT coalesce((SELECT c.is_active AND hr.has_permission(c.resource_code, 'view')
                     FROM hr.report_catalogue c
                    WHERE c.report_code = p_report_code), false)
$$;

-- Catalogue rows whose source object does not exist or whose resource is unknown.
CREATE FUNCTION hr.report_coverage() RETURNS TABLE (report_code text, problem text)
LANGUAGE sql STABLE
SET search_path = hr, pg_temp
AS $$
  SELECT x.report_code, x.problem
    FROM (SELECT c.report_code, 'missing view ' || c.source_object AS problem
            FROM hr.report_catalogue c
           WHERE c.source_kind = 'view' AND to_regclass(c.source_object) IS NULL
          UNION ALL
          SELECT c.report_code, 'missing function ' || c.source_object
            FROM hr.report_catalogue c
           WHERE c.source_kind = 'function' AND to_regprocedure(c.source_object) IS NULL
          UNION ALL
          SELECT c.report_code, 'unknown resource ' || c.resource_code
            FROM hr.report_catalogue c
           WHERE NOT EXISTS (SELECT 1 FROM hr.resources r WHERE r.resource_code = c.resource_code)) x
   ORDER BY x.report_code, x.problem
$$;

-- =====================================================================================
-- C. Report views and functions (only those item 25 needs and no earlier step provides)
-- =====================================================================================
-- Existing objects reused by the catalogue instead of new views:
--   25.d, 25.t Current Manpower Position Employee Wise -> hr.v_post_wise_statement
--   25.f -> hr.v_employee_list;  25.g -> hr.v_pf_index_register
--   25.j, Daily Attendance Single Employee -> hr.v_daily_attendance
--   25.l, Statement of PF -> hr.v_pf_statement;  25.m -> hr.v_loan_statement
--   25.n, Employee wise Training Statement -> hr.v_employee_training_history
--   Employee Service Record (and Personal info & Service Record) -> hr.service_book(uuid)
--   Employee Job Duration In Present Place -> hr.long_stay_employees(date, integer)
--   Interview Call / Interview Report -> hr.v_promotion_information_sheet
--   Basic Pay Fixation Sheet -> hr.v_pay_fixation_sheet; Due Increment -> hr.v_due_increments
--   leave reports -> hr.v_leave_applications, hr.v_leave_balances, hr.v_leave_history
--   ACR reports -> hr.v_acr_status, hr.v_acr_without_rating, hr.v_acr_not_filled,
--     hr.v_acr_evaluation_due;  Organogram manpower -> hr.v_manpower_position
--   attendance -> hr.v_monthly_attendance, hr.v_late_absent, hr.v_early_exit
--   Course Name Wise Training -> hr.v_course_wise_training
--   Gratuity Provision List -> hr.v_gratuity_provision
--   Employee Leave Encashment Report -> hr.v_leave_encashment_register
--   Date Wise PF Payment List -> hr.v_pf_payments

-- 25.a / Employee Master Full Details: all employee data with current posting, pay,
-- status and highest education. Identity numbers only as their last 4 characters.
CREATE VIEW hr.v_employee_master WITH (security_invoker = true) AS
SELECT e.id                          AS employee_id,
       e.employee_no,
       e.personal_file_no,
       n.name_en,
       n.name_bn,
       n.father_name_en,
       n.mother_name_en,
       n.spouse_name_en,
       e.date_of_birth,
       e.gender,
       e.blood_group,
       r.name_en                     AS religion_name_en,
       e.marital_status,
       hd.name_en                    AS home_district_name_en,
       e.nationality,
       e.nid_last4,
       e.etin_last4,
       e.email,
       e.mobile,
       e.emergency_mobile,
       e.joining_date,
       e.confirmation_date,
       e.prl_start_date,
       e.retirement_date,
       d.name_en                     AS designation_name_en,
       d.short_name                  AS designation_short_name,
       p.name_en                     AS post_name_en,
       o.name_en                     AS office_name_en,
       dv.name_en                    AS division_name_en,
       dp.name_en                    AS department_name_en,
       st.name_en                    AS status_name_en,
       st.status_kind,
       cl.name_en                    AS class_name_en,
       g.grade_no,
       e.current_step_no             AS step_no,
       e.current_basic_poisha        AS basic_poisha,
       hr.format_taka(e.current_basic_poisha)        AS basic_taka,
       e.current_personal_pay_poisha AS personal_pay_poisha,
       hr.format_taka(e.current_personal_pay_poisha) AS personal_pay_taka,
       he.exam_name                  AS highest_exam_name,
       he.institution                AS highest_institution,
       he.passing_year               AS highest_passing_year,
       e.is_sample
  FROM hr.employees e
  LEFT JOIN hr.employee_names n
         ON n.employee_id = e.id
        AND n.effective_from <= current_date
        AND (n.effective_to IS NULL OR current_date < n.effective_to)
  LEFT JOIN hr.religions           r  ON r.id  = e.religion_id
  LEFT JOIN hr.geo_districts       hd ON hd.id = e.home_district_id
  LEFT JOIN hr.designations        d  ON d.id  = e.current_designation_id
  LEFT JOIN hr.posts               p  ON p.id  = e.current_post_id
  LEFT JOIN hr.offices             o  ON o.id  = e.current_office_id
  LEFT JOIN hr.offices             dv ON dv.id = hr.office_of_level(e.current_office_id, 'division')
  LEFT JOIN hr.departments         dp ON dp.id = e.current_department_id
  LEFT JOIN hr.employment_statuses st ON st.id = e.current_status_id
  LEFT JOIN hr.employee_classes    cl ON cl.id = e.current_class_id
  LEFT JOIN hr.pay_grades          g  ON g.id  = e.current_pay_grade_id
  LEFT JOIN LATERAL hr.highest_education(e.id) he ON true;

-- Employee lists by class, designation, post, status, gender, blood group, division,
-- zone, branch, district of the current office (geography) and grade: one row per
-- employee with every grouping column; each catalogue list report sorts / filters on
-- its column.
CREATE VIEW hr.v_employee_lists WITH (security_invoker = true) AS
SELECT e.id              AS employee_id,
       e.employee_no,
       n.name_en,
       e.gender,
       e.blood_group,
       cl.class_code,
       cl.name_en        AS class_name_en,
       d.desig_code,
       d.short_name      AS designation_short_name,
       d.name_en         AS designation_name_en,
       d.rank_order,
       d.staff_category,
       p.post_code,
       p.name_en         AS post_name_en,
       st.status_code,
       st.name_en        AS status_name_en,
       st.status_kind,
       o.id              AS office_id,
       o.name_en         AS office_name_en,
       o.office_level,
       dv.name_en        AS division_name_en,
       zn.name_en        AS zone_name_en,
       br.name_en        AS branch_name_en,
       gd.name_en        AS district_name_en,
       gv.name_en        AS geo_division_name_en,
       g.grade_no,
       e.joining_date,
       e.is_sample
  FROM hr.employees e
  LEFT JOIN hr.employee_names n
         ON n.employee_id = e.id
        AND n.effective_from <= current_date
        AND (n.effective_to IS NULL OR current_date < n.effective_to)
  LEFT JOIN hr.employee_classes    cl ON cl.id = e.current_class_id
  LEFT JOIN hr.designations        d  ON d.id  = e.current_designation_id
  LEFT JOIN hr.posts               p  ON p.id  = e.current_post_id
  LEFT JOIN hr.employment_statuses st ON st.id = e.current_status_id
  LEFT JOIN hr.offices             o  ON o.id  = e.current_office_id
  LEFT JOIN hr.offices             dv ON dv.id = hr.office_of_level(e.current_office_id, 'division')
  LEFT JOIN hr.offices             zn ON zn.id = hr.office_of_level(e.current_office_id, 'zone')
  LEFT JOIN hr.offices             br ON br.id = hr.office_of_level(e.current_office_id, 'branch')
  LEFT JOIN hr.geo_districts       gd ON gd.id = o.geo_district_id
  LEFT JOIN hr.geo_divisions       gv ON gv.id = gd.geo_division_id
  LEFT JOIN hr.pay_grades          g  ON g.id  = e.current_pay_grade_id;

-- Active Employee List: employees whose current status kind is 'active'.
CREATE VIEW hr.v_active_employee_list WITH (security_invoker = true) AS
SELECT l.* FROM hr.v_employee_lists l WHERE l.status_kind = 'active';

-- Employee List As On Date: posting, name and status valid on p_as_of (history).
CREATE FUNCTION hr.employee_list_as_on(p_as_of date)
RETURNS TABLE (employee_id uuid, employee_no text, name_en text, designation_name_en text, post_name_en text,
               office_id uuid, office_name_en text, status_name_en text, status_kind text)
LANGUAGE sql STABLE
SET search_path = hr, pg_temp
AS $$
  SELECT e.id, e.employee_no, n.name_en, d.name_en, p.name_en, o.id, o.name_en, st.name_en, st.status_kind
    FROM hr.employees e
    JOIN hr.employee_postings ep
      ON ep.employee_id = e.id
     AND ep.effective_from <= p_as_of
     AND (ep.effective_to IS NULL OR p_as_of < ep.effective_to)
    LEFT JOIN hr.employee_names n
           ON n.employee_id = e.id
          AND n.effective_from <= p_as_of
          AND (n.effective_to IS NULL OR p_as_of < n.effective_to)
    LEFT JOIN hr.designations d ON d.id = ep.designation_id
    LEFT JOIN hr.posts        p ON p.id = ep.post_id
    LEFT JOIN hr.offices      o ON o.id = ep.office_id
    LEFT JOIN hr.employee_status_history sh
           ON sh.employee_id = e.id
          AND sh.effective_from <= p_as_of
          AND (sh.effective_to IS NULL OR p_as_of < sh.effective_to)
    LEFT JOIN hr.employment_statuses st ON st.id = sh.status_id
   ORDER BY o.name_en, e.employee_no
$$;

-- Joining Employee List (Particular Date Range).
CREATE FUNCTION hr.joining_list(p_from date, p_to date)
RETURNS TABLE (employee_id uuid, employee_no text, name_en text, joining_date date,
               appointed_office_name_en text, designation_name_en text, office_name_en text)
LANGUAGE sql STABLE
SET search_path = hr, pg_temp
AS $$
  SELECT e.id, e.employee_no, n.name_en, e.joining_date, ao.name_en, d.name_en, o.name_en
    FROM hr.employees e
    LEFT JOIN hr.employee_names n
           ON n.employee_id = e.id
          AND n.effective_from <= current_date
          AND (n.effective_to IS NULL OR current_date < n.effective_to)
    LEFT JOIN hr.offices      ao ON ao.id = e.appointed_office_id
    LEFT JOIN hr.designations d  ON d.id  = e.current_designation_id
    LEFT JOIN hr.offices      o  ON o.id  = e.current_office_id
   WHERE e.joining_date BETWEEN p_from AND p_to
   ORDER BY e.joining_date, e.employee_no
$$;

-- Year wise resigned EMP List: issued separations of kind 'resigned'.
CREATE VIEW hr.v_resigned_by_year WITH (security_invoker = true) AS
SELECT extract(year FROM s.effective_date)::integer AS resigned_year,
       hr.fiscal_year_of(s.effective_date)           AS fiscal_year,
       s.employee_id,
       e.employee_no,
       n.name_en,
       d.name_en                                     AS designation_name_en,
       o.name_en                                     AS office_name_en,
       s.effective_date,
       s.order_no,
       s.reason
  FROM hr.separations s
  JOIN hr.employees e ON e.id = s.employee_id
  LEFT JOIN hr.employee_names n
         ON n.employee_id = e.id
        AND n.effective_from <= current_date
        AND (n.effective_to IS NULL OR current_date < n.effective_to)
  LEFT JOIN hr.designations d ON d.id = e.current_designation_id
  LEFT JOIN hr.offices      o ON o.id = e.current_office_id
 WHERE s.status = 'issued' AND s.separation_kind = 'resigned';

-- Month Wise Confirmation Due List: no confirmation_date and joining_date +
-- probation_months falls in the month of p_month; separated employees are not listed.
CREATE FUNCTION hr.confirmation_due_list(p_month date)
RETURNS TABLE (employee_id uuid, employee_no text, name_en text, designation_name_en text, office_name_en text,
               joining_date date, confirmation_due_on date)
LANGUAGE sql STABLE
SET search_path = hr, pg_temp
AS $$
  SELECT x.id, x.employee_no, x.name_en, x.designation_name_en, x.office_name_en, x.joining_date, x.due_on
    FROM (SELECT e.id, e.employee_no, n.name_en, d.name_en AS designation_name_en, o.name_en AS office_name_en,
                 e.joining_date,
                 (e.joining_date + make_interval(months => hr.param('probation_months', p_month)::integer))::date
                   AS due_on
            FROM hr.employees e
            LEFT JOIN hr.employee_names n
                   ON n.employee_id = e.id
                  AND n.effective_from <= current_date
                  AND (n.effective_to IS NULL OR current_date < n.effective_to)
            LEFT JOIN hr.designations        d  ON d.id  = e.current_designation_id
            LEFT JOIN hr.offices             o  ON o.id  = e.current_office_id
            LEFT JOIN hr.employment_statuses st ON st.id = e.current_status_id
           WHERE e.confirmation_date IS NULL
             AND st.status_kind IS DISTINCT FROM 'separated') x
   WHERE date_trunc('month', x.due_on) = date_trunc('month', p_month)
   ORDER BY x.due_on, x.employee_no
$$;

-- 25.i Tenure Sheet: each posting with its duration (effective_to is exclusive; an open
-- posting runs to today).
CREATE VIEW hr.v_tenure_sheet WITH (security_invoker = true) AS
SELECT ep.id                AS posting_id,
       ep.employee_id,
       e.employee_no,
       n.name_en,
       o.name_en            AS office_name_en,
       d.name_en            AS designation_name_en,
       p.name_en            AS post_name_en,
       ep.appointment_nature,
       ep.source,
       ep.order_no,
       ep.effective_from,
       ep.effective_to,
       (coalesce(ep.effective_to, current_date) - ep.effective_from)                  AS duration_days,
       hr.duration_between(ep.effective_from, coalesce(ep.effective_to, current_date)) AS duration_text
  FROM hr.employee_postings ep
  JOIN hr.employees e ON e.id = ep.employee_id
  LEFT JOIN hr.employee_names n
         ON n.employee_id = e.id
        AND n.effective_from <= current_date
        AND (n.effective_to IS NULL OR current_date < n.effective_to)
  LEFT JOIN hr.offices      o ON o.id = ep.office_id
  LEFT JOIN hr.designations d ON d.id = ep.designation_id
  LEFT JOIN hr.posts        p ON p.id = ep.post_id;

-- 25.k Employees Training Status: every nomination with batch and status.
CREATE VIEW hr.v_employee_training_status WITH (security_invoker = true) AS
SELECT tn.id            AS nomination_id,
       tn.employee_id,
       e.employee_no,
       n.name_en,
       d.name_en        AS designation_name_en,
       o.name_en        AS office_name_en,
       c.course_code,
       c.title_en       AS course_title_en,
       b.batch_code,
       i.name_en        AS institute_name_en,
       b.delivery,
       b.start_date,
       b.end_date,
       b.status         AS batch_status,
       tn.status        AS nomination_status,
       tn.completed_on,
       tn.certificate_no
  FROM hr.training_nominations tn
  JOIN hr.training_batches     b ON b.id = tn.batch_id
  JOIN hr.training_courses     c ON c.id = b.course_id
  JOIN hr.training_institutes  i ON i.id = b.institute_id
  JOIN hr.employees            e ON e.id = tn.employee_id
  LEFT JOIN hr.employee_names n
         ON n.employee_id = e.id
        AND n.effective_from <= current_date
        AND (n.effective_to IS NULL OR current_date < n.effective_to)
  LEFT JOIN hr.designations d ON d.id = tn.designation_id
  LEFT JOIN hr.offices      o ON o.id = tn.office_id;

-- 25.p Complaint / Audit observation / Charge sheet / Show cause report: date, despatch
-- no., subject, details document, the employee's name, designation and present posting,
-- description, date of birth, date of joining, PRL start date. Uses step 17's tables.
CREATE VIEW hr.v_discipline_case_report WITH (security_invoker = true) AS
SELECT c.case_kind,
       c.case_id,
       c.case_date,
       c.despatch_no,
       c.subject,
       c.details_document_id,
       c.employee_id,
       e.employee_no,
       n.name_en,
       d.name_en          AS designation_name_en,
       o.name_en          AS present_posting_name_en,
       c.description,
       e.date_of_birth,
       e.joining_date,
       e.prl_start_date,
       c.case_status
  FROM (SELECT 'charge_sheet'::text            AS case_kind,
               cs.id                           AS case_id,
               cs.order_date                   AS case_date,
               cs.order_no                     AS despatch_no,
               'Charge sheet (' || cs.source || ')' AS subject,
               cs.letter_document_id           AS details_document_id,
               cs.employee_id,
               cs.allegations                  AS description,
               cs.status                       AS case_status
          FROM hr.charge_sheets cs
         WHERE cs.status NOT IN ('draft', 'cancelled')
        UNION ALL
        SELECT 'show_cause'::text, sc.id, sc.issue_date, sc.show_cause_no, sc.subject, NULL::uuid,
               sc.to_employee_id, sc.details, sc.status
          FROM hr.show_causes sc
         WHERE sc.to_employee_id IS NOT NULL AND sc.status NOT IN ('draft', 'cancelled')
        UNION ALL
        SELECT CASE ao.source_kind WHEN 'complaint' THEN 'complaint' ELSE 'audit_observation' END,
               ao.id,
               coalesce(a.report_received_on, ao.created_at::date),
               CASE WHEN a.id IS NOT NULL THEN a.audit_no || ' para ' || ao.para_no END,
               ao.title,
               a.report_document_id,
               op.employee_id,
               ao.description,
               ao.status
          FROM hr.audit_observations ao
          JOIN hr.observation_persons op ON op.observation_id = ao.id
          LEFT JOIN hr.audits a ON a.id = ao.audit_id) c
  JOIN hr.employees e ON e.id = c.employee_id
  LEFT JOIN hr.employee_names n
         ON n.employee_id = e.id
        AND n.effective_from <= current_date
        AND (n.effective_to IS NULL OR current_date < n.effective_to)
  LEFT JOIN hr.designations d ON d.id = e.current_designation_id
  LEFT JOIN hr.offices      o ON o.id = e.current_office_id;

-- Employee Wise No. of Increment Report: issued annual increments per employee.
CREATE VIEW hr.v_increment_count WITH (security_invoker = true) AS
SELECT e.id              AS employee_id,
       e.employee_no,
       n.name_en,
       d.name_en         AS designation_name_en,
       o.name_en         AS office_name_en,
       x.increments,
       x.last_increment_on
  FROM hr.employees e
  CROSS JOIN LATERAL (SELECT count(*)::integer AS increments, max(f.effective_from) AS last_increment_on
                        FROM hr.pay_fixations f
                       WHERE f.employee_id = e.id AND f.status = 'issued'
                         AND f.fixation_kind = 'annual_increment') x
  LEFT JOIN hr.employee_names n
         ON n.employee_id = e.id
        AND n.effective_from <= current_date
        AND (n.effective_to IS NULL OR current_date < n.effective_to)
  LEFT JOIN hr.designations d ON d.id = e.current_designation_id
  LEFT JOIN hr.offices      o ON o.id = e.current_office_id;

-- Type Wise PR/IN/CF/Others Entry Report: issued pay fixations by kind (PR promotion,
-- IN annual increment, OT every other kind) and confirmations (CF).
CREATE VIEW hr.v_pay_entry_types WITH (security_invoker = true) AS
SELECT x.entry_type,
       x.entry_kind,
       x.employee_id,
       e.employee_no,
       n.name_en,
       d.name_en          AS designation_name_en,
       o.name_en          AS office_name_en,
       x.entry_date,
       x.order_no,
       x.basic_poisha,
       hr.format_taka(x.basic_poisha) AS basic_taka
  FROM (SELECT CASE f.fixation_kind WHEN 'promotion' THEN 'PR' WHEN 'annual_increment' THEN 'IN' ELSE 'OT' END
                                AS entry_type,
               f.fixation_kind  AS entry_kind,
               f.employee_id,
               f.effective_from AS entry_date,
               f.order_no,
               f.basic_poisha
          FROM hr.pay_fixations f
         WHERE f.status = 'issued'
        UNION ALL
        SELECT 'CF', 'confirmation', c.id, c.confirmation_date, NULL::text, NULL::bigint
          FROM hr.employees c
         WHERE c.confirmation_date IS NOT NULL) x
  JOIN hr.employees e ON e.id = x.employee_id
  LEFT JOIN hr.employee_names n
         ON n.employee_id = e.id
        AND n.effective_from <= current_date
        AND (n.effective_to IS NULL OR current_date < n.effective_to)
  LEFT JOIN hr.designations d ON d.id = e.current_designation_id
  LEFT JOIN hr.offices      o ON o.id = e.current_office_id;

-- Letter of NP/IN/PR (document data): issued national pay scale (NP), annual increment
-- (IN) and promotion (PR) fixations with the previous basic and the posting on the
-- effective date.
CREATE VIEW hr.v_pay_letter_data WITH (security_invoker = true) AS
SELECT f.id                AS fixation_id,
       CASE f.fixation_kind WHEN 'national_pay_scale' THEN 'NP' WHEN 'annual_increment' THEN 'IN' ELSE 'PR' END
                           AS letter_type,
       f.employee_id,
       e.employee_no,
       n.name_en,
       n.father_name_en,
       d.name_en           AS designation_name_en,
       o.name_en           AS office_name_en,
       f.order_no,
       f.order_date,
       f.effective_from,
       g.grade_no,
       f.step_no,
       f.basic_poisha,
       hr.format_taka(f.basic_poisha)     AS basic_taka,
       prev.basic_poisha                  AS previous_basic_poisha,
       hr.format_taka(prev.basic_poisha)  AS previous_basic_taka
  FROM hr.pay_fixations f
  JOIN hr.pay_grades g ON g.id = f.pay_grade_id
  JOIN hr.employees  e ON e.id = f.employee_id
  LEFT JOIN hr.employee_names n
         ON n.employee_id = e.id
        AND n.effective_from <= current_date
        AND (n.effective_to IS NULL OR current_date < n.effective_to)
  LEFT JOIN hr.employee_postings ep
         ON ep.employee_id = f.employee_id
        AND ep.effective_from <= f.effective_from
        AND (ep.effective_to IS NULL OR f.effective_from < ep.effective_to)
  LEFT JOIN hr.designations d ON d.id = ep.designation_id
  LEFT JOIN hr.offices      o ON o.id = ep.office_id
  LEFT JOIN LATERAL (SELECT p.basic_poisha
                       FROM hr.pay_fixations p
                      WHERE p.employee_id = f.employee_id AND p.status = 'issued'
                        AND p.effective_from < f.effective_from
                      ORDER BY p.effective_from DESC
                      LIMIT 1) prev ON true
 WHERE f.status = 'issued'
   AND f.fixation_kind IN ('national_pay_scale', 'annual_increment', 'promotion');

-- Initial/Current Basic And Increment Amount: first issued basic, current basic, the
-- latest annual increment amount and the total increase.
CREATE VIEW hr.v_basic_initial_current WITH (security_invoker = true) AS
SELECT e.id                      AS employee_id,
       e.employee_no,
       n.name_en,
       d.name_en                 AS designation_name_en,
       o.name_en                 AS office_name_en,
       ini.initial_on,
       ini.basic_poisha          AS initial_basic_poisha,
       hr.format_taka(ini.basic_poisha)                         AS initial_basic_taka,
       e.current_basic_poisha,
       hr.format_taka(e.current_basic_poisha)                   AS current_basic_taka,
       inc.last_increment_on,
       inc.increment_poisha      AS last_increment_poisha,
       hr.format_taka(inc.increment_poisha)                     AS last_increment_taka,
       (e.current_basic_poisha - ini.basic_poisha)              AS total_increase_poisha,
       hr.format_taka(e.current_basic_poisha - ini.basic_poisha) AS total_increase_taka
  FROM hr.employees e
  JOIN LATERAL (SELECT f.basic_poisha, f.effective_from AS initial_on
                  FROM hr.pay_fixations f
                 WHERE f.employee_id = e.id AND f.status = 'issued'
                 ORDER BY f.effective_from
                 LIMIT 1) ini ON true
  LEFT JOIN LATERAL (SELECT f.effective_from AS last_increment_on,
                            f.basic_poisha - (SELECT p.basic_poisha
                                                FROM hr.pay_fixations p
                                               WHERE p.employee_id = f.employee_id AND p.status = 'issued'
                                                 AND p.effective_from < f.effective_from
                                               ORDER BY p.effective_from DESC
                                               LIMIT 1) AS increment_poisha
                       FROM hr.pay_fixations f
                      WHERE f.employee_id = e.id AND f.status = 'issued' AND f.fixation_kind = 'annual_increment'
                      ORDER BY f.effective_from DESC
                      LIMIT 1) inc ON true
  LEFT JOIN hr.employee_names n
         ON n.employee_id = e.id
        AND n.effective_from <= current_date
        AND (n.effective_to IS NULL OR current_date < n.effective_to)
  LEFT JOIN hr.designations d ON d.id = e.current_designation_id
  LEFT JOIN hr.offices      o ON o.id = e.current_office_id;

-- Basic And Initial Basic of NPS: per employee and pay scale, the first issued basic on
-- that scale and the current basic.
CREATE VIEW hr.v_nps_basic WITH (security_invoker = true) AS
SELECT s.scale_code,
       s.name_en            AS scale_name_en,
       x.employee_id,
       e.employee_no,
       n.name_en,
       d.name_en            AS designation_name_en,
       x.initial_on,
       x.initial_basic_poisha,
       hr.format_taka(x.initial_basic_poisha)  AS initial_basic_taka,
       e.current_basic_poisha,
       hr.format_taka(e.current_basic_poisha)  AS current_basic_taka
  FROM (SELECT DISTINCT ON (f.employee_id, g.pay_scale_id)
               f.employee_id, g.pay_scale_id, f.effective_from AS initial_on, f.basic_poisha AS initial_basic_poisha
          FROM hr.pay_fixations f
          JOIN hr.pay_grades g ON g.id = f.pay_grade_id
         WHERE f.status = 'issued'
         ORDER BY f.employee_id, g.pay_scale_id, f.effective_from) x
  JOIN hr.pay_scales s ON s.id = x.pay_scale_id
  JOIN hr.employees  e ON e.id = x.employee_id
  LEFT JOIN hr.employee_names n
         ON n.employee_id = e.id
        AND n.effective_from <= current_date
        AND (n.effective_to IS NULL OR current_date < n.effective_to)
  LEFT JOIN hr.designations d ON d.id = e.current_designation_id;

-- Comparison Before NPS Process: draft fixations of draft national_pay_scale batches
-- against the current pay.
CREATE VIEW hr.v_nps_comparison WITH (security_invoker = true) AS
SELECT b.batch_code,
       b.run_date,
       f.employee_id,
       e.employee_no,
       n.name_en,
       d.name_en               AS designation_name_en,
       cg.grade_no             AS current_grade_no,
       e.current_step_no,
       e.current_basic_poisha,
       hr.format_taka(e.current_basic_poisha)                  AS current_basic_taka,
       ng.grade_no             AS proposed_grade_no,
       f.step_no               AS proposed_step_no,
       f.basic_poisha          AS proposed_basic_poisha,
       hr.format_taka(f.basic_poisha)                          AS proposed_basic_taka,
       (f.basic_poisha - e.current_basic_poisha)               AS difference_poisha,
       hr.format_taka(f.basic_poisha - e.current_basic_poisha) AS difference_taka,
       f.effective_from
  FROM hr.pay_fixations f
  JOIN hr.pay_fixation_batches b ON b.id = f.batch_id AND b.batch_kind = 'national_pay_scale' AND b.status = 'draft'
  JOIN hr.pay_grades           ng ON ng.id = f.pay_grade_id
  JOIN hr.employees            e  ON e.id = f.employee_id
  LEFT JOIN hr.pay_grades      cg ON cg.id = e.current_pay_grade_id
  LEFT JOIN hr.employee_names n
         ON n.employee_id = e.id
        AND n.effective_from <= current_date
        AND (n.effective_to IS NULL OR current_date < n.effective_to)
  LEFT JOIN hr.designations d ON d.id = e.current_designation_id
 WHERE f.status = 'draft';

-- Status Wise Transfer History: every transfer order with its status.
CREATE VIEW hr.v_transfer_history WITH (security_invoker = true) AS
SELECT t.id                   AS order_id,
       t.order_no,
       t.order_date,
       t.status,
       t.employee_id,
       e.employee_no,
       n.name_en,
       fo.name_en             AS from_office_name_en,
       too.name_en            AS to_office_name_en,
       fd.name_en             AS from_designation_name_en,
       coalesce(td.name_en, fd.name_en) AS to_designation_name_en,
       tp.name_en             AS to_post_name_en,
       t.release_date,
       t.joined_on,
       t.reason
  FROM hr.transfer_orders t
  JOIN hr.employees e ON e.id = t.employee_id
  LEFT JOIN hr.employee_names n
         ON n.employee_id = e.id
        AND n.effective_from <= current_date
        AND (n.effective_to IS NULL OR current_date < n.effective_to)
  LEFT JOIN hr.offices      fo  ON fo.id  = t.from_office_id
  LEFT JOIN hr.offices      too ON too.id = t.to_office_id
  LEFT JOIN hr.designations fd  ON fd.id  = t.from_designation_id
  LEFT JOIN hr.designations td  ON td.id  = t.to_designation_id
  LEFT JOIN hr.posts        tp  ON tp.id  = t.to_post_id;

-- Month Wise Privilege Report: earned leave (earned_full) taken per employee and month
-- (approved or curtailed applications, days counted inside each month).
CREATE VIEW hr.v_privilege_leave_monthly WITH (security_invoker = true) AS
WITH lv AS (
  SELECT a.employee_id, a.leave_type_id, a.from_date,
         CASE WHEN a.status = 'curtailed' THEN a.rejoined_on - 1 ELSE a.to_date END AS end_date
    FROM hr.leave_applications a
    JOIN hr.leave_types t ON t.id = a.leave_type_id AND t.leave_code = 'earned_full'
   WHERE a.status IN ('approved', 'curtailed')
),
parts AS (
  SELECT lv.employee_id,
         m.ms::date AS month_start,
         hr.leave_days_x100(lv.employee_id, lv.leave_type_id,
                            greatest(lv.from_date, m.ms::date),
                            least(lv.end_date, (m.ms + interval '1 month' - interval '1 day')::date)) AS days_x100
    FROM lv
   CROSS JOIN LATERAL generate_series(date_trunc('month', lv.from_date), date_trunc('month', lv.end_date),
                                      interval '1 month') AS m (ms)
   WHERE lv.end_date >= lv.from_date
),
agg AS (
  SELECT p.employee_id, p.month_start, sum(p.days_x100)::integer AS days_x100
    FROM parts p
   GROUP BY p.employee_id, p.month_start
)
SELECT extract(year FROM a.month_start)::integer  AS year,
       extract(month FROM a.month_start)::integer AS month,
       a.employee_id,
       e.employee_no,
       n.name_en,
       d.name_en                                  AS designation_name_en,
       o.name_en                                  AS office_name_en,
       a.days_x100,
       to_char(a.days_x100 / 100.0, 'FM99990.00') AS days_text
  FROM agg a
  JOIN hr.employees e ON e.id = a.employee_id
  LEFT JOIN hr.employee_names n
         ON n.employee_id = e.id
        AND n.effective_from <= current_date
        AND (n.effective_to IS NULL OR current_date < n.effective_to)
  LEFT JOIN hr.designations d ON d.id = e.current_designation_id
  LEFT JOIN hr.offices      o ON o.id = e.current_office_id;

-- Multiple Log Entry: raw punches of each employee (Asia/Dhaka local time).
CREATE VIEW hr.v_punch_log WITH (security_invoker = true) AS
SELECT ap.id                                                       AS punch_id,
       ap.employee_id,
       e.employee_no,
       n.name_en,
       (ap.punched_at AT TIME ZONE 'Asia/Dhaka')::date             AS punch_date,
       ap.punched_at,
       to_char(ap.punched_at AT TIME ZONE 'Asia/Dhaka', 'YYYY-MM-DD HH24:MI:SS') AS punched_at_local,
       ap.device_kind,
       dv.device_code,
       ap.is_valid,
       ap.invalid_reason
  FROM hr.attendance_punches ap
  JOIN hr.employees e ON e.id = ap.employee_id
  LEFT JOIN hr.employee_names n
         ON n.employee_id = e.id
        AND n.effective_from <= current_date
        AND (n.effective_to IS NULL OR current_date < n.effective_to)
  LEFT JOIN hr.attendance_devices dv ON dv.id = ap.device_id;

-- Date Range Wise Summery Attendance Report: day counts per employee for any date range,
-- optionally for one office tree.
CREATE FUNCTION hr.attendance_summary(p_from date, p_to date, p_office_id uuid DEFAULT NULL)
RETURNS TABLE (employee_id uuid, employee_no text, name_en text, office_name_en text, working_days integer,
               present integer, late integer, half_day integer, absent integer, leave integer,
               tour_training_duty integer, holiday integer, weekly_off integer, overtime_minutes integer,
               days_attended integer)
LANGUAGE sql STABLE
SET search_path = hr, pg_temp
AS $$
  SELECT ad.employee_id,
         e.employee_no,
         n.name_en,
         (array_agg(o.name_en ORDER BY ad.att_date DESC))[1],
         count(*) FILTER (WHERE ad.day_status NOT IN ('holiday', 'weekly_off'))::integer,
         count(*) FILTER (WHERE ad.day_status = 'present' AND NOT ad.holiday_work)::integer,
         count(*) FILTER (WHERE ad.day_status = 'late')::integer,
         count(*) FILTER (WHERE ad.day_status = 'half_day')::integer,
         count(*) FILTER (WHERE ad.day_status = 'absent')::integer,
         count(*) FILTER (WHERE ad.day_status = 'leave')::integer,
         count(*) FILTER (WHERE ad.day_status IN ('tour', 'training', 'official_duty'))::integer,
         count(*) FILTER (WHERE ad.day_status = 'holiday')::integer,
         count(*) FILTER (WHERE ad.day_status = 'weekly_off')::integer,
         coalesce(sum(ad.overtime_minutes), 0)::integer,
         (count(*) FILTER (WHERE ad.day_status = 'present' AND NOT ad.holiday_work)
          + count(*) FILTER (WHERE ad.day_status IN ('late', 'half_day'))
          + count(*) FILTER (WHERE ad.holiday_work))::integer
    FROM hr.attendance_days ad
    JOIN hr.employees e ON e.id = ad.employee_id
    LEFT JOIN hr.employee_names n
           ON n.employee_id = e.id
          AND n.effective_from <= current_date
          AND (n.effective_to IS NULL OR current_date < n.effective_to)
    LEFT JOIN hr.offices o ON o.id = ad.office_id
   WHERE ad.att_date BETWEEN p_from AND p_to
     AND (p_office_id IS NULL OR ad.office_id IN (SELECT hr.office_descendants(p_office_id)))
   GROUP BY ad.employee_id, e.employee_no, n.name_en
   ORDER BY e.employee_no
$$;

-- Employee Ageing Report: age of every employee who is not separated.
CREATE VIEW hr.v_employee_ageing WITH (security_invoker = true) AS
SELECT e.id                AS employee_id,
       e.employee_no,
       n.name_en,
       d.name_en           AS designation_name_en,
       o.name_en           AS office_name_en,
       e.date_of_birth,
       extract(year FROM age(current_date, e.date_of_birth))::integer AS age_years,
       hr.duration_between(e.date_of_birth, current_date)             AS age_text,
       e.prl_start_date,
       e.retirement_date
  FROM hr.employees e
  LEFT JOIN hr.employment_statuses st ON st.id = e.current_status_id
  LEFT JOIN hr.employee_names n
         ON n.employee_id = e.id
        AND n.effective_from <= current_date
        AND (n.effective_to IS NULL OR current_date < n.effective_to)
  LEFT JOIN hr.designations d ON d.id = e.current_designation_id
  LEFT JOIN hr.offices      o ON o.id = e.current_office_id
 WHERE st.status_kind IS DISTINCT FROM 'separated';

-- Year Wise Employee Growth: per fiscal year, joiners, leavers (issued separations
-- effective in the year) and the closing headcount on 30 June.
CREATE VIEW hr.v_employee_growth_by_year WITH (security_invoker = true) AS
WITH sep AS (
  SELECT s.employee_id, min(s.effective_date) AS left_on
    FROM hr.separations s
   WHERE s.status = 'issued'
   GROUP BY s.employee_id
),
fy AS (
  SELECT g::smallint AS fiscal_year
    FROM (SELECT min(hr.fiscal_year_of(e.joining_date)) AS lo FROM hr.employees e) m,
         generate_series(m.lo::int, hr.fiscal_year_of(current_date)::int) AS g
)
SELECT f.fiscal_year,
       hr.fiscal_year_label(f.fiscal_year) AS fiscal_year_label,
       (SELECT count(*) FROM hr.employees e
         WHERE hr.fiscal_year_of(e.joining_date) = f.fiscal_year)::integer AS joiners,
       (SELECT count(*) FROM sep
         WHERE hr.fiscal_year_of(sep.left_on) = f.fiscal_year)::integer    AS leavers,
       (SELECT count(*) FROM hr.employees e
          LEFT JOIN sep ON sep.employee_id = e.id
         WHERE e.joining_date <= make_date(f.fiscal_year + 1, 6, 30)
           AND (sep.left_on IS NULL OR sep.left_on > make_date(f.fiscal_year + 1, 6, 30)))::integer
                                                                           AS closing_headcount
  FROM fy f;

-- Employee Wise Duration at Current Designation (also serves Employee Job Duration In
-- Same Position): unbroken holding of the current designation (hr.designation_since).
CREATE VIEW hr.v_duration_current_designation WITH (security_invoker = true) AS
SELECT e.id                AS employee_id,
       e.employee_no,
       n.name_en,
       d.name_en           AS designation_name_en,
       o.name_en           AS office_name_en,
       ds.since            AS designation_since,
       hr.duration_between(ds.since, current_date) AS duration_text
  FROM hr.employees e
  JOIN hr.employment_statuses st ON st.id = e.current_status_id AND st.status_kind IN ('active', 'suspended', 'prl')
  CROSS JOIN LATERAL (SELECT hr.designation_since(e.id, current_date) AS since) ds
  LEFT JOIN hr.employee_names n
         ON n.employee_id = e.id
        AND n.effective_from <= current_date
        AND (n.effective_to IS NULL OR current_date < n.effective_to)
  LEFT JOIN hr.designations d ON d.id = e.current_designation_id
  LEFT JOIN hr.offices      o ON o.id = e.current_office_id
 WHERE ds.since IS NOT NULL;

-- Increment/Promotion Year Wise: issued annual increment and promotion fixations with
-- their fiscal and calendar year.
CREATE VIEW hr.v_increment_promotion_by_year WITH (security_invoker = true) AS
SELECT hr.fiscal_year_of(f.effective_from)                         AS fiscal_year,
       hr.fiscal_year_label(hr.fiscal_year_of(f.effective_from))   AS fiscal_year_label,
       extract(year FROM f.effective_from)::integer                AS calendar_year,
       f.fixation_kind,
       f.employee_id,
       e.employee_no,
       n.name_en,
       d.name_en                                                   AS designation_name_en,
       f.effective_from,
       g.grade_no,
       f.step_no,
       f.basic_poisha,
       hr.format_taka(f.basic_poisha)                              AS basic_taka,
       f.order_no
  FROM hr.pay_fixations f
  JOIN hr.pay_grades g ON g.id = f.pay_grade_id
  JOIN hr.employees  e ON e.id = f.employee_id
  LEFT JOIN hr.employee_names n
         ON n.employee_id = e.id
        AND n.effective_from <= current_date
        AND (n.effective_to IS NULL OR current_date < n.effective_to)
  LEFT JOIN hr.designations d ON d.id = e.current_designation_id
 WHERE f.status = 'issued' AND f.fixation_kind IN ('annual_increment', 'promotion');

-- Employment History: every posting and every status period of each employee.
CREATE VIEW hr.v_employment_history WITH (security_invoker = true) AS
SELECT h.employee_id,
       e.employee_no,
       n.name_en,
       h.event_kind,
       h.effective_from,
       h.effective_to,
       h.detail,
       h.office_name_en,
       h.designation_name_en,
       h.post_name_en,
       h.status_name_en,
       h.order_no
  FROM (SELECT ep.employee_id, 'posting'::text AS event_kind, ep.effective_from, ep.effective_to,
               ep.source AS detail, o.name_en AS office_name_en, d.name_en AS designation_name_en,
               p.name_en AS post_name_en, NULL::text AS status_name_en, ep.order_no
          FROM hr.employee_postings ep
          LEFT JOIN hr.offices      o ON o.id = ep.office_id
          LEFT JOIN hr.designations d ON d.id = ep.designation_id
          LEFT JOIN hr.posts        p ON p.id = ep.post_id
        UNION ALL
        SELECT sh.employee_id, 'status', sh.effective_from, sh.effective_to, sh.reason,
               NULL, NULL, NULL, st.name_en, sh.order_no
          FROM hr.employee_status_history sh
          JOIN hr.employment_statuses st ON st.id = sh.status_id) h
  JOIN hr.employees e ON e.id = h.employee_id
  LEFT JOIN hr.employee_names n
         ON n.employee_id = e.id
        AND n.effective_from <= current_date
        AND (n.effective_to IS NULL OR current_date < n.effective_to);

-- Designation Wise Summery of Employee: employees who are not separated, per current
-- designation, by gender and status kind.
CREATE VIEW hr.v_designation_summary WITH (security_invoker = true) AS
SELECT d.id               AS designation_id,
       d.desig_code,
       d.short_name,
       d.name_en          AS designation_name_en,
       d.rank_order,
       d.staff_category,
       count(x.id)::integer                                          AS employees,
       count(x.id) FILTER (WHERE x.gender = 'male')::integer         AS male,
       count(x.id) FILTER (WHERE x.gender = 'female')::integer       AS female,
       count(x.id) FILTER (WHERE x.gender = 'third_gender')::integer AS third_gender,
       count(x.id) FILTER (WHERE x.status_kind = 'active')::integer    AS active,
       count(x.id) FILTER (WHERE x.status_kind = 'suspended')::integer AS suspended,
       count(x.id) FILTER (WHERE x.status_kind = 'prl')::integer       AS prl
  FROM hr.designations d
  LEFT JOIN (SELECT e.id, e.gender, e.current_designation_id, st.status_kind
               FROM hr.employees e
               JOIN hr.employment_statuses st ON st.id = e.current_status_id
              WHERE st.status_kind <> 'separated') x
         ON x.current_designation_id = d.id
 GROUP BY d.id, d.desig_code, d.short_name, d.name_en, d.rank_order, d.staff_category;

-- Year Wise Employee Retirement List: employees who are not separated, by the year of
-- their retirement date.
CREATE VIEW hr.v_retirement_by_year WITH (security_invoker = true) AS
SELECT extract(year FROM e.retirement_date)::integer AS retirement_year,
       hr.fiscal_year_of(e.retirement_date)           AS fiscal_year,
       e.id                                          AS employee_id,
       e.employee_no,
       n.name_en,
       d.name_en                                     AS designation_name_en,
       o.name_en                                     AS office_name_en,
       e.date_of_birth,
       e.prl_start_date,
       e.retirement_date
  FROM hr.employees e
  LEFT JOIN hr.employment_statuses st ON st.id = e.current_status_id
  LEFT JOIN hr.employee_names n
         ON n.employee_id = e.id
        AND n.effective_from <= current_date
        AND (n.effective_to IS NULL OR current_date < n.effective_to)
  LEFT JOIN hr.designations d ON d.id = e.current_designation_id
  LEFT JOIN hr.offices      o ON o.id = e.current_office_id
 WHERE st.status_kind IS DISTINCT FROM 'separated';

-- Functional Grade wise Manpower (Branch): active and suspended employees per branch,
-- pay grade and designation.
CREATE VIEW hr.v_grade_manpower_branch WITH (security_invoker = true) AS
SELECT o.id              AS office_id,
       o.office_code,
       o.name_en         AS office_name_en,
       zn.name_en        AS zone_name_en,
       g.grade_no,
       d.name_en         AS designation_name_en,
       d.rank_order,
       count(*)::integer AS employees
  FROM hr.employees e
  JOIN hr.employment_statuses st ON st.id = e.current_status_id AND st.status_kind IN ('active', 'suspended')
  JOIN hr.offices o ON o.id = e.current_office_id AND o.office_level = 'branch'
  LEFT JOIN hr.offices      zn ON zn.id = hr.office_of_level(o.id, 'zone')
  LEFT JOIN hr.pay_grades   g  ON g.id  = e.current_pay_grade_id
  LEFT JOIN hr.designations d  ON d.id  = e.current_designation_id
 GROUP BY o.id, o.office_code, o.name_en, zn.name_en, g.grade_no, d.name_en, d.rank_order;

-- Functional Grade wise Manpower (H.O): active and suspended employees at Head Office per
-- department (function), pay grade and designation.
CREATE VIEW hr.v_grade_manpower_ho WITH (security_invoker = true) AS
SELECT o.id              AS office_id,
       o.name_en         AS office_name_en,
       dp.name_en        AS department_name_en,
       g.grade_no,
       d.name_en         AS designation_name_en,
       d.rank_order,
       count(*)::integer AS employees
  FROM hr.employees e
  JOIN hr.employment_statuses st ON st.id = e.current_status_id AND st.status_kind IN ('active', 'suspended')
  JOIN hr.offices o ON o.id = e.current_office_id AND o.office_level = 'head_office'
  LEFT JOIN hr.departments  dp ON dp.id = e.current_department_id
  LEFT JOIN hr.pay_grades   g  ON g.id  = e.current_pay_grade_id
  LEFT JOIN hr.designations d  ON d.id  = e.current_designation_id
 GROUP BY o.id, o.name_en, dp.name_en, g.grade_no, d.name_en, d.rank_order;

-- Employee Wise PF Product & Profit Details: per account and fiscal year, contributions
-- (contribution + arrear credits: "product") and interest (interest + final_interest:
-- "profit").
CREATE VIEW hr.v_pf_product_profit WITH (security_invoker = true) AS
SELECT x.account_id,
       a.index_no,
       a.employee_id,
       e.employee_no,
       n.name_en,
       x.fiscal_year,
       hr.fiscal_year_label(x.fiscal_year)  AS fiscal_year_label,
       x.product_poisha,
       hr.format_taka(x.product_poisha)     AS product_taka,
       x.profit_poisha,
       hr.format_taka(x.profit_poisha)      AS profit_taka
  FROM (SELECT l.account_id,
               hr.fiscal_year_of(l.entry_date) AS fiscal_year,
               sum(CASE WHEN l.entry_kind IN ('contribution', 'arrear') THEN l.amount_poisha ELSE 0 END)::bigint
                                               AS product_poisha,
               sum(CASE WHEN l.entry_kind IN ('interest', 'final_interest') THEN l.amount_poisha ELSE 0 END)::bigint
                                               AS profit_poisha
          FROM hr.pf_ledger l
         WHERE l.entry_kind IN ('contribution', 'arrear', 'interest', 'final_interest')
         GROUP BY l.account_id, hr.fiscal_year_of(l.entry_date)) x
  JOIN hr.pf_accounts a ON a.id = x.account_id
  JOIN hr.employees   e ON e.id = a.employee_id
  LEFT JOIN hr.employee_names n
         ON n.employee_id = e.id
        AND n.effective_from <= current_date
        AND (n.effective_to IS NULL OR current_date < n.effective_to);

-- PF Product & Profit Summery Report: totals per fiscal year.
CREATE VIEW hr.v_pf_product_profit_summary WITH (security_invoker = true) AS
SELECT s.fiscal_year,
       hr.fiscal_year_label(s.fiscal_year) AS fiscal_year_label,
       s.accounts,
       s.product_poisha,
       hr.format_taka(s.product_poisha)    AS product_taka,
       s.profit_poisha,
       hr.format_taka(s.profit_poisha)     AS profit_taka
  FROM (SELECT p.fiscal_year,
               count(DISTINCT p.account_id)::integer AS accounts,
               sum(p.product_poisha)::bigint          AS product_poisha,
               sum(p.profit_poisha)::bigint           AS profit_poisha
          FROM hr.v_pf_product_profit p
         GROUP BY p.fiscal_year) s;

-- Employee Wise Risk & Charge: finalised payroll lines of components whose report_group
-- is 'risk_charge' (step 21 tables).
ALTER TABLE hr.pay_components ADD COLUMN report_group TEXT NULL;

CREATE VIEW hr.v_risk_charge WITH (security_invoker = true) AS
SELECT r.id                AS run_id,
       r.run_no,
       cal.period_key,
       cal.period_start,
       cal.period_end,
       re.employee_id,
       e.employee_no,
       n.name_en,
       d.name_en           AS designation_name_en,
       o.name_en           AS office_name_en,
       c.component_code,
       c.name_en           AS component_name_en,
       c.component_kind,
       l.amount_poisha,
       hr.format_taka(l.amount_poisha) AS amount_taka
  FROM hr.pay_run_lines l
  JOIN hr.pay_run_employees re  ON re.id  = l.run_employee_id
  JOIN hr.pay_runs          r   ON r.id   = re.run_id AND r.status = 'finalised'
  JOIN hr.pay_calendars     cal ON cal.id = r.calendar_id
  JOIN hr.pay_components    c   ON c.id   = l.component_id AND c.report_group = 'risk_charge'
  JOIN hr.employees         e   ON e.id   = re.employee_id
  LEFT JOIN hr.employee_names n
         ON n.employee_id = e.id
        AND n.effective_from <= current_date
        AND (n.effective_to IS NULL OR current_date < n.effective_to)
  LEFT JOIN hr.designations d ON d.id = re.designation_id
  LEFT JOIN hr.offices      o ON o.id = re.office_id;

-- Fiscal year wise list of Employee who participated in Training: hr.training_participants
-- for 1 July of p_fiscal_year to 30 June of the next year.
CREATE FUNCTION hr.fy_training_participants(p_fiscal_year smallint)
RETURNS TABLE (fiscal_year smallint, employee_id uuid, employee_no text, employee_name_en text,
               designation_name_en text, office_name_en text, course_title_en text, batch_code text,
               start_date date, end_date date, status text, certificate_no text)
LANGUAGE sql STABLE
SET search_path = hr, pg_temp
AS $$
  SELECT p_fiscal_year, t.employee_id, t.employee_no, t.employee_name_en, t.designation_name_en, t.office_name_en,
         t.course_title_en, t.batch_code, t.start_date, t.end_date, t.status, t.certificate_no
    FROM hr.training_participants(NULL, make_date(p_fiscal_year, 7, 1), make_date(p_fiscal_year + 1, 6, 30), NULL) t
$$;

-- Experience Certificate (document data): service from joining to separation (or today).
CREATE VIEW hr.v_experience_certificate WITH (security_invoker = true) AS
SELECT e.id                AS employee_id,
       e.employee_no,
       n.name_en,
       n.father_name_en,
       e.date_of_birth,
       e.joining_date,
       s.effective_date    AS separated_on,
       s.separation_kind,
       d.name_en           AS last_designation_name_en,
       o.name_en           AS last_office_name_en,
       hr.duration_between(e.joining_date, coalesce(s.effective_date, current_date)) AS service_text
  FROM hr.employees e
  LEFT JOIN hr.separations s ON s.employee_id = e.id AND s.status = 'issued'
  LEFT JOIN hr.employee_names n
         ON n.employee_id = e.id
        AND n.effective_from <= current_date
        AND (n.effective_to IS NULL OR current_date < n.effective_to)
  LEFT JOIN hr.designations d ON d.id = e.current_designation_id
  LEFT JOIN hr.offices      o ON o.id = e.current_office_id;

-- Employee Details Like ACR Front page (document data): per ACR, the employee's details.
CREATE VIEW hr.v_acr_front_page WITH (security_invoker = true) AS
SELECT a.id                AS acr_id,
       a.acr_year,
       a.period_from,
       a.period_to,
       a.status,
       a.employee_id,
       e.employee_no,
       n.name_en,
       n.father_name_en,
       e.date_of_birth,
       e.joining_date,
       d.name_en           AS designation_name_en,
       o.name_en           AS office_name_en,
       g.grade_no,
       e.current_basic_poisha                   AS basic_poisha,
       hr.format_taka(e.current_basic_poisha)   AS basic_taka,
       he.exam_name        AS highest_exam_name
  FROM hr.acrs a
  JOIN hr.employees e ON e.id = a.employee_id
  LEFT JOIN hr.employee_names n
         ON n.employee_id = e.id
        AND n.effective_from <= current_date
        AND (n.effective_to IS NULL OR current_date < n.effective_to)
  LEFT JOIN hr.designations d ON d.id = e.current_designation_id
  LEFT JOIN hr.offices      o ON o.id = a.office_id
  LEFT JOIN hr.pay_grades   g ON g.id = e.current_pay_grade_id
  LEFT JOIN LATERAL hr.highest_education(e.id) he ON true;

-- =====================================================================================
-- D. Ad-hoc reports and advanced search (Annex-I)
-- =====================================================================================

CREATE TABLE hr.adhoc_datasets (
  id            uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  dataset_code  TEXT        NOT NULL UNIQUE CHECK (dataset_code ~ '^[a-z][a-z0-9_]*$'),
  name_en       TEXT        NOT NULL,
  view_name     TEXT        NOT NULL,          -- a security_invoker view in schema hr
  resource_code TEXT        NOT NULL REFERENCES hr.resources (resource_code) ON DELETE RESTRICT,
  is_active     BOOLEAN     NOT NULL DEFAULT true,
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX adhoc_datasets_resource_code_idx ON hr.adhoc_datasets (resource_code);
SELECT hr.attach_standard_triggers('hr.adhoc_datasets');

CREATE TABLE hr.adhoc_dataset_columns (
  id            uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  dataset_id    uuid        NOT NULL REFERENCES hr.adhoc_datasets (id) ON DELETE RESTRICT,
  column_name   TEXT        NOT NULL,
  label_en      TEXT        NOT NULL,
  data_type     TEXT        NOT NULL CHECK (data_type IN ('text', 'integer', 'money', 'date', 'boolean')),
  is_filterable BOOLEAN     NOT NULL DEFAULT true,
  is_sortable   BOOLEAN     NOT NULL DEFAULT true,
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT adhoc_dataset_columns_dataset_column_uq UNIQUE (dataset_id, column_name),
  -- Never listed: encrypted or hashed values, NID / E-TIN columns, account numbers.
  CONSTRAINT adhoc_dataset_columns_not_sensitive_ck
    CHECK (column_name !~ '(_enc|_hash)$'
       AND column_name !~ '(^|_)(nid|etin)(_|$)'
       AND column_name !~ '(^|_)account(_no|_number)?$')
);
SELECT hr.attach_standard_triggers('hr.adhoc_dataset_columns');

-- The view must be an existing view in schema hr with security_invoker = true.
CREATE FUNCTION hr.check_adhoc_dataset() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_options text[];
  v_found   boolean;
BEGIN
  SELECT true, c.reloptions INTO v_found, v_options
    FROM pg_catalog.pg_class c
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
   WHERE n.nspname = 'hr' AND c.relname = NEW.view_name AND c.relkind = 'v';
  IF v_found IS NULL THEN
    RAISE EXCEPTION 'Ad-hoc dataset %: hr.% is not an existing view', NEW.dataset_code, NEW.view_name
      USING ERRCODE = 'check_violation';
  END IF;
  IF NOT (coalesce(v_options, '{}') && ARRAY['security_invoker=true', 'security_invoker=on', 'security_invoker=1']) THEN
    RAISE EXCEPTION 'Ad-hoc dataset %: view hr.% is not security_invoker', NEW.dataset_code, NEW.view_name
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_adhoc_dataset BEFORE INSERT OR UPDATE ON hr.adhoc_datasets
  FOR EACH ROW EXECUTE FUNCTION hr.check_adhoc_dataset();

-- The column must exist in the dataset's view.
CREATE FUNCTION hr.check_adhoc_dataset_column() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_view text;
BEGIN
  SELECT d.view_name INTO v_view FROM hr.adhoc_datasets d WHERE d.id = NEW.dataset_id;
  IF NOT EXISTS (SELECT 1
                   FROM pg_catalog.pg_attribute a
                  WHERE a.attrelid = to_regclass(format('hr.%I', v_view))
                    AND a.attname = NEW.column_name
                    AND a.attnum > 0 AND NOT a.attisdropped) THEN
    RAISE EXCEPTION 'Column % does not exist in view hr.%', NEW.column_name, v_view
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_adhoc_dataset_column BEFORE INSERT OR UPDATE ON hr.adhoc_dataset_columns
  FOR EACH ROW EXECUTE FUNCTION hr.check_adhoc_dataset_column();

CREATE TABLE hr.saved_reports (
  id            uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  owner_user_id uuid        NOT NULL DEFAULT hr.current_user_id()
                  REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  dataset_id    uuid        NOT NULL REFERENCES hr.adhoc_datasets (id) ON DELETE RESTRICT,
  name          TEXT        NOT NULL,
  definition    jsonb       NOT NULL,
  is_shared     BOOLEAN     NOT NULL DEFAULT false,
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT saved_reports_owner_name_uq UNIQUE (owner_user_id, name)
);
CREATE INDEX saved_reports_dataset_id_idx ON hr.saved_reports (dataset_id);
SELECT hr.attach_standard_triggers('hr.saved_reports');

-- A catalogued column of the dataset; 22023 'unknown column' otherwise.
CREATE FUNCTION hr.adhoc_column(p_dataset_id uuid, p_column text) RETURNS hr.adhoc_dataset_columns
LANGUAGE plpgsql STABLE
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_c hr.adhoc_dataset_columns%ROWTYPE;
BEGIN
  SELECT * INTO v_c FROM hr.adhoc_dataset_columns c WHERE c.dataset_id = p_dataset_id AND c.column_name = p_column;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'unknown column %', p_column
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  RETURN v_c;
END
$$;

-- Validates an ad-hoc definition against the dataset's catalogued columns and the
-- allowed operators, and builds the SELECT. Identifiers come only from the catalogue and
-- are quoted with %I; every user value is a literal (%L) cast to a type from the fixed
-- map below. Returns the SQL and the selected column names.
CREATE FUNCTION hr.adhoc_build_query(p_dataset_id uuid, p_definition jsonb, p_limit integer,
                                     OUT o_sql text, OUT o_columns text[])
LANGUAGE plpgsql STABLE
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_view    text;
  v_key     text;
  v_elem    jsonb;
  v_col     text;
  v_c       hr.adhoc_dataset_columns%ROWTYPE;
  v_select  text[] := '{}';
  v_where   text[] := '{}';
  v_order   text[] := '{}';
  v_or      text[];
  v_match   text;
  v_op      text;
  v_type    text;
  v_val     text;
  v_from    text;
  v_to      text;
  v_vals    text[];
  v_pat     text;
  v_search  text;
  v_dir     text;
  v_sql     text;
BEGIN
  SELECT d.view_name INTO v_view FROM hr.adhoc_datasets d WHERE d.id = p_dataset_id;
  IF v_view IS NULL THEN
    RAISE EXCEPTION 'unknown dataset' USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF p_definition IS NULL OR jsonb_typeof(p_definition) <> 'object' THEN
    RAISE EXCEPTION 'invalid definition: it must be a JSON object' USING ERRCODE = 'invalid_parameter_value';
  END IF;
  FOR v_key IN SELECT jsonb_object_keys(p_definition) LOOP
    IF v_key NOT IN ('columns', 'filters', 'match', 'sort', 'search') THEN
      RAISE EXCEPTION 'invalid definition: unknown key %', v_key USING ERRCODE = 'invalid_parameter_value';
    END IF;
  END LOOP;

  -- Columns (all catalogued columns when not given).
  o_columns := '{}';
  IF p_definition ? 'columns' THEN
    IF jsonb_typeof(p_definition -> 'columns') <> 'array' OR jsonb_array_length(p_definition -> 'columns') = 0 THEN
      RAISE EXCEPTION 'invalid definition: columns must be a non-empty array' USING ERRCODE = 'invalid_parameter_value';
    END IF;
    FOR v_elem IN SELECT value FROM jsonb_array_elements(p_definition -> 'columns') LOOP
      IF jsonb_typeof(v_elem) <> 'string' THEN
        RAISE EXCEPTION 'invalid definition: column names must be strings' USING ERRCODE = 'invalid_parameter_value';
      END IF;
      o_columns := o_columns || (v_elem #>> '{}');
    END LOOP;
  ELSE
    SELECT coalesce(array_agg(c.column_name ORDER BY c.column_name), '{}') INTO o_columns
      FROM hr.adhoc_dataset_columns c WHERE c.dataset_id = p_dataset_id;
  END IF;
  FOREACH v_col IN ARRAY o_columns LOOP
    v_c := hr.adhoc_column(p_dataset_id, v_col);
    v_select := v_select || format('t.%I', v_col);
  END LOOP;

  -- Filters.
  v_match := coalesce(p_definition ->> 'match', 'all');
  IF v_match NOT IN ('all', 'any') THEN
    RAISE EXCEPTION 'invalid definition: match must be all or any' USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF p_definition ? 'filters' THEN
    IF jsonb_typeof(p_definition -> 'filters') <> 'array' THEN
      RAISE EXCEPTION 'invalid definition: filters must be an array' USING ERRCODE = 'invalid_parameter_value';
    END IF;
    v_or := '{}';
    FOR v_elem IN SELECT value FROM jsonb_array_elements(p_definition -> 'filters') LOOP
      IF jsonb_typeof(v_elem) <> 'object' THEN
        RAISE EXCEPTION 'invalid definition: each filter must be an object' USING ERRCODE = 'invalid_parameter_value';
      END IF;
      v_col := v_elem ->> 'column';
      v_op  := v_elem ->> 'op';
      v_c   := hr.adhoc_column(p_dataset_id, v_col);
      IF NOT v_c.is_filterable THEN
        RAISE EXCEPTION 'column % is not filterable', v_col USING ERRCODE = 'invalid_parameter_value';
      END IF;
      IF v_op IS NULL OR v_op NOT IN ('=', '<>', '<', '<=', '>', '>=', 'is_null', 'not_null', 'between', 'in',
                                      'like', 'contains', 'starts_with') THEN
        RAISE EXCEPTION 'unknown op %', coalesce(v_op, '(none)') USING ERRCODE = 'invalid_parameter_value';
      END IF;
      v_type := CASE v_c.data_type WHEN 'text' THEN 'text' WHEN 'integer' THEN 'bigint'
                                   WHEN 'money' THEN 'bigint' WHEN 'date' THEN 'date'
                                   WHEN 'boolean' THEN 'boolean' END;

      IF v_op IN ('=', '<>', '<', '<=', '>', '>=') THEN
        v_val := v_elem ->> 'value';
        IF v_val IS NULL THEN
          RAISE EXCEPTION 'filter on %: op % needs a value', v_col, v_op USING ERRCODE = 'invalid_parameter_value';
        END IF;
        PERFORM hr.adhoc_check_value(v_val, v_type, v_col);
        v_or := v_or || format('t.%I %s %L::%s', v_col,
                               CASE v_op WHEN '=' THEN '=' WHEN '<>' THEN '<>' WHEN '<' THEN '<'
                                         WHEN '<=' THEN '<=' WHEN '>' THEN '>' ELSE '>=' END,
                               v_val, v_type);
      ELSIF v_op = 'is_null' THEN
        v_or := v_or || format('t.%I IS NULL', v_col);
      ELSIF v_op = 'not_null' THEN
        v_or := v_or || format('t.%I IS NOT NULL', v_col);
      ELSIF v_op = 'between' THEN
        v_from := v_elem ->> 'from';
        v_to   := v_elem ->> 'to';
        IF v_from IS NULL OR v_to IS NULL THEN
          RAISE EXCEPTION 'filter on %: between needs from and to', v_col USING ERRCODE = 'invalid_parameter_value';
        END IF;
        PERFORM hr.adhoc_check_value(v_from, v_type, v_col);
        PERFORM hr.adhoc_check_value(v_to, v_type, v_col);
        v_or := v_or || format('t.%I BETWEEN %L::%s AND %L::%s', v_col, v_from, v_type, v_to, v_type);
      ELSIF v_op = 'in' THEN
        IF jsonb_typeof(v_elem -> 'values') IS DISTINCT FROM 'array' OR jsonb_array_length(v_elem -> 'values') = 0 THEN
          RAISE EXCEPTION 'filter on %: in needs a non-empty values array', v_col USING ERRCODE = 'invalid_parameter_value';
        END IF;
        SELECT array_agg(x #>> '{}') INTO v_vals FROM jsonb_array_elements(v_elem -> 'values') AS x;
        FOREACH v_val IN ARRAY v_vals LOOP
          PERFORM hr.adhoc_check_value(v_val, v_type, v_col);
        END LOOP;
        v_or := v_or || format('t.%I = ANY (%L::%s[])', v_col, v_vals::text, v_type);
      ELSE
        -- like / contains / starts_with: text match; the user's \ % _ are literal, and for
        -- 'like' the wildcards * and ? become % and _.
        v_val := v_elem ->> 'value';
        IF v_val IS NULL THEN
          RAISE EXCEPTION 'filter on %: op % needs a value', v_col, v_op USING ERRCODE = 'invalid_parameter_value';
        END IF;
        v_pat := replace(replace(replace(v_val, '\', '\\'), '%', '\%'), '_', '\_');
        IF v_op = 'like' THEN
          v_pat := replace(replace(v_pat, '*', '%'), '?', '_');
          v_or := v_or || format('t.%I::text LIKE %L ESCAPE %L', v_col, v_pat, '\');
        ELSIF v_op = 'contains' THEN
          v_or := v_or || format('t.%I::text ILIKE %L ESCAPE %L', v_col, '%' || v_pat || '%', '\');
        ELSE
          v_or := v_or || format('t.%I::text ILIKE %L ESCAPE %L', v_col, v_pat || '%', '\');
        END IF;
      END IF;
    END LOOP;
    IF cardinality(v_or) > 0 THEN
      v_where := v_where || ('(' || array_to_string(v_or, CASE v_match WHEN 'all' THEN ' AND ' ELSE ' OR ' END) || ')');
    END IF;
  END IF;

  -- Keyword search across the dataset's text columns.
  v_search := btrim(coalesce(p_definition ->> 'search', ''));
  IF v_search <> '' THEN
    v_pat := '%' || replace(replace(replace(v_search, '\', '\\'), '%', '\%'), '_', '\_') || '%';
    SELECT array_agg(format('t.%I ILIKE %L ESCAPE %L', c.column_name, v_pat, '\') ORDER BY c.column_name)
      INTO v_or
      FROM hr.adhoc_dataset_columns c
     WHERE c.dataset_id = p_dataset_id AND c.data_type = 'text';
    IF v_or IS NOT NULL THEN
      v_where := v_where || ('(' || array_to_string(v_or, ' OR ') || ')');
    END IF;
  END IF;

  -- Sort.
  IF p_definition ? 'sort' THEN
    IF jsonb_typeof(p_definition -> 'sort') <> 'array' THEN
      RAISE EXCEPTION 'invalid definition: sort must be an array' USING ERRCODE = 'invalid_parameter_value';
    END IF;
    FOR v_elem IN SELECT value FROM jsonb_array_elements(p_definition -> 'sort') LOOP
      v_col := v_elem ->> 'column';
      v_c   := hr.adhoc_column(p_dataset_id, v_col);
      IF NOT v_c.is_sortable THEN
        RAISE EXCEPTION 'column % is not sortable', v_col USING ERRCODE = 'invalid_parameter_value';
      END IF;
      v_dir := lower(coalesce(v_elem ->> 'dir', 'asc'));
      IF v_dir NOT IN ('asc', 'desc') THEN
        RAISE EXCEPTION 'invalid definition: sort dir must be asc or desc' USING ERRCODE = 'invalid_parameter_value';
      END IF;
      v_order := v_order || format('t.%I %s', v_col, CASE v_dir WHEN 'asc' THEN 'ASC' ELSE 'DESC' END);
    END LOOP;
  END IF;

  v_sql := format('SELECT %s FROM hr.%I t', array_to_string(v_select, ', '), v_view);
  IF cardinality(v_where) > 0 THEN
    v_sql := v_sql || ' WHERE ' || array_to_string(v_where, ' AND ');
  END IF;
  IF cardinality(v_order) > 0 THEN
    v_sql := v_sql || ' ORDER BY ' || array_to_string(v_order, ', ');
  END IF;
  o_sql := v_sql || format(' LIMIT %s', greatest(coalesce(p_limit, 1), 1));
END
$$;

-- A user value must convert to the column's type; 22023 otherwise.
CREATE FUNCTION hr.adhoc_check_value(p_value text, p_type text, p_column text) RETURNS void
LANGUAGE plpgsql STABLE
SET search_path = hr, pg_temp
AS $$
BEGIN
  IF p_type NOT IN ('text', 'bigint', 'date', 'boolean') THEN
    RAISE EXCEPTION 'unknown type %', p_type USING ERRCODE = 'invalid_parameter_value';
  END IF;
  EXECUTE format('SELECT %L::%s', p_value, p_type);
EXCEPTION
  WHEN invalid_parameter_value THEN RAISE;
  WHEN OTHERS THEN
    RAISE EXCEPTION 'invalid value % for column %', p_value, p_column USING ERRCODE = 'invalid_parameter_value';
END
$$;

-- Runs an ad-hoc definition on a dataset. Needs view on adhoc_reports and on the
-- dataset's resource. SECURITY INVOKER: the RLS of the dataset's view applies. Returns
-- {"columns":[...], "rows":[{...}], "row_count":n, "truncated":bool}, at most
-- adhoc_max_rows rows.
CREATE FUNCTION hr.run_adhoc_report(p_definition jsonb, p_dataset_code text) RETURNS jsonb
LANGUAGE plpgsql SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_ds   hr.adhoc_datasets%ROWTYPE;
  v_max  integer;
  v_sql  text;
  v_cols text[];
  v_rows jsonb;
  v_n    integer;
BEGIN
  IF NOT hr.has_permission('adhoc_reports', 'view') THEN
    RAISE EXCEPTION 'Ad-hoc reports need view on adhoc_reports' USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT * INTO v_ds FROM hr.adhoc_datasets d WHERE d.dataset_code = p_dataset_code AND d.is_active;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'unknown dataset %', p_dataset_code USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF NOT hr.has_permission(v_ds.resource_code, 'view') THEN
    RAISE EXCEPTION 'The % dataset needs view on %', p_dataset_code, v_ds.resource_code
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  v_max := hr.param('adhoc_max_rows')::integer;

  SELECT q.o_sql, q.o_columns INTO v_sql, v_cols
    FROM hr.adhoc_build_query(v_ds.id, p_definition, v_max + 1) q;

  EXECUTE format('SELECT coalesce(jsonb_agg(to_jsonb(x) - %L ORDER BY x.adhoc_rn) FILTER (WHERE x.adhoc_rn <= %s), %L::jsonb), '
                 || 'count(*)::integer '
                 || 'FROM (SELECT q.*, row_number() OVER () AS adhoc_rn FROM (%s) q) x',
                 'adhoc_rn', v_max, '[]', v_sql)
     INTO v_rows, v_n;

  RETURN jsonb_build_object('columns', to_jsonb(v_cols),
                            'rows', v_rows,
                            'row_count', least(v_n, v_max),
                            'truncated', v_n > v_max);
END
$$;

-- Saved reports: the definition is validated against the dataset; the owner never
-- changes.
CREATE FUNCTION hr.check_saved_report() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
BEGIN
  IF TG_OP = 'UPDATE' AND NEW.owner_user_id IS DISTINCT FROM OLD.owner_user_id THEN
    RAISE EXCEPTION 'The owner of a saved report never changes' USING ERRCODE = 'check_violation';
  END IF;
  IF coalesce(btrim(NEW.name), '') = '' THEN
    RAISE EXCEPTION 'A saved report needs a name' USING ERRCODE = 'check_violation';
  END IF;
  PERFORM 1 FROM hr.adhoc_build_query(NEW.dataset_id, NEW.definition, 1);
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_saved_report BEFORE INSERT OR UPDATE ON hr.saved_reports
  FOR EACH ROW EXECUTE FUNCTION hr.check_saved_report();

-- =====================================================================================
-- E. Report run log (Annex-I printing: date, time, operator ID)
-- =====================================================================================

CREATE TABLE hr.report_runs (
  id              uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  report_code     TEXT        NULL REFERENCES hr.report_catalogue (report_code) ON DELETE RESTRICT,
  saved_report_id uuid        NULL REFERENCES hr.saved_reports (id) ON DELETE RESTRICT,
  user_id         uuid        NOT NULL DEFAULT hr.current_user_id()
                    REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  parameters      jsonb       NOT NULL DEFAULT '{}',
  output_format   TEXT        NOT NULL CHECK (output_format IN ('screen', 'pdf', 'xlsx', 'docx', 'html', 'email')),
  row_count       INTEGER     NULL,
  run_at          timestamptz NOT NULL DEFAULT now(),
  created_at      timestamptz NOT NULL DEFAULT now(),
  CHECK (num_nonnulls(report_code, saved_report_id) = 1)
);
CREATE INDEX report_runs_report_code_idx     ON hr.report_runs (report_code);
CREATE INDEX report_runs_saved_report_id_idx ON hr.report_runs (saved_report_id);
CREATE INDEX report_runs_user_id_run_at_idx  ON hr.report_runs (user_id, run_at);
SELECT hr.attach_standard_triggers('hr.report_runs');

-- Rows never change.
CREATE FUNCTION hr.check_report_run() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
BEGIN
  RAISE EXCEPTION 'Report run log rows never change' USING ERRCODE = 'check_violation';
END
$$;

CREATE TRIGGER trg_20_report_run BEFORE UPDATE ON hr.report_runs
  FOR EACH ROW EXECUTE FUNCTION hr.check_report_run();

-- Logs one report run for the current user and returns what the backend prints on
-- every printout: the operator's username and the run time in Asia/Dhaka
-- ('DD-Mon-YYYY HH24:MI').
CREATE FUNCTION hr.log_report_run(p_report_code text DEFAULT NULL, p_saved_report_id uuid DEFAULT NULL,
                                  p_parameters jsonb DEFAULT '{}', p_output_format text DEFAULT 'screen',
                                  p_row_count integer DEFAULT NULL)
RETURNS TABLE (run_id uuid, operator_id text, run_at_local text)
LANGUAGE plpgsql SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_id   uuid;
  v_at   timestamptz;
  v_user text;
BEGIN
  INSERT INTO hr.report_runs (report_code, saved_report_id, parameters, output_format, row_count)
  VALUES (p_report_code, p_saved_report_id, coalesce(p_parameters, '{}'::jsonb), p_output_format, p_row_count)
  RETURNING id, run_at INTO v_id, v_at;
  SELECT u.username INTO v_user FROM hr.app_users u WHERE u.id = hr.current_user_id();
  run_id       := v_id;
  operator_id  := v_user;
  run_at_local := to_char(v_at AT TIME ZONE 'Asia/Dhaka', 'DD-Mon-YYYY HH24:MI');
  RETURN NEXT;
END
$$;

-- =====================================================================================
-- F. Final database check (owner-only)
-- =====================================================================================

-- One row per check, as listed in spec 23 F.
CREATE FUNCTION hr.database_health() RETURNS TABLE (check_name text, ok boolean, detail text)
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_detail text;
BEGIN
  -- RLS conventions.
  BEGIN
    PERFORM hr.assert_rls_conventions();
    v_detail := NULL;
  EXCEPTION WHEN OTHERS THEN
    v_detail := SQLERRM;
  END;
  check_name := 'rls_conventions'; ok := v_detail IS NULL; detail := v_detail; RETURN NEXT;

  -- Every _poisha column BIGINT and every _bps column INTEGER.
  SELECT string_agg(format('%s.%s is %s', c.table_name, c.column_name, c.data_type), '; '
                    ORDER BY c.table_name, c.column_name)
    INTO v_detail
    FROM information_schema.columns c
   WHERE c.table_schema = 'hr'
     AND ((c.column_name LIKE '%\_poisha' AND c.data_type <> 'bigint')
       OR (c.column_name LIKE '%\_bps' AND c.data_type <> 'integer'));
  check_name := 'money_types'; ok := v_detail IS NULL; detail := v_detail; RETURN NEXT;

  -- Every foreign key column indexed (an index whose leading columns are the FK columns).
  SELECT string_agg(format('%s (%s)', con.conrelid::regclass, con.conname), '; ' ORDER BY con.conname)
    INTO v_detail
    FROM pg_catalog.pg_constraint con
    JOIN pg_catalog.pg_class cl ON cl.oid = con.conrelid
    JOIN pg_catalog.pg_namespace ns ON ns.oid = cl.relnamespace
   WHERE con.contype = 'f' AND ns.nspname IN ('hr', 'audit')
     AND NOT EXISTS (SELECT 1 FROM pg_catalog.pg_index i
                      WHERE i.indrelid = con.conrelid
                        AND (i.indkey::int2[])[0:cardinality(con.conkey) - 1] @> con.conkey
                        AND (i.indkey::int2[])[0:cardinality(con.conkey) - 1] <@ con.conkey);
  check_name := 'fk_indexed'; ok := v_detail IS NULL; detail := v_detail; RETURN NEXT;

  -- No table without created_at.
  SELECT string_agg(cl.relname::text, ', ' ORDER BY cl.relname)
    INTO v_detail
    FROM pg_catalog.pg_class cl
    JOIN pg_catalog.pg_namespace ns ON ns.oid = cl.relnamespace
   WHERE ns.nspname = 'hr' AND cl.relkind IN ('r', 'p')
     AND NOT EXISTS (SELECT 1 FROM pg_catalog.pg_attribute a
                      WHERE a.attrelid = cl.oid AND a.attname = 'created_at' AND NOT a.attisdropped);
  check_name := 'created_at'; ok := v_detail IS NULL;
  detail := CASE WHEN v_detail IS NULL THEN NULL ELSE 'tables without created_at: ' || v_detail END;
  RETURN NEXT;

  -- Report coverage empty.
  SELECT string_agg(rc.report_code || ': ' || rc.problem, '; ') INTO v_detail FROM hr.report_coverage() rc;
  check_name := 'report_coverage'; ok := v_detail IS NULL; detail := v_detail; RETURN NEXT;

  -- No function in hr without SET search_path.
  SELECT count(*)::text || ' function(s), e.g. '
         || string_agg(p.proname::text, ', ' ORDER BY p.proname) FILTER (WHERE p.rn <= 10)
    INTO v_detail
    FROM (SELECT p.proname, row_number() OVER (ORDER BY p.proname) AS rn
            FROM pg_catalog.pg_proc p
            JOIN pg_catalog.pg_namespace ns ON ns.oid = p.pronamespace
           WHERE ns.nspname = 'hr' AND p.prokind IN ('f', 'p')
             AND NOT EXISTS (SELECT 1 FROM unnest(coalesce(p.proconfig, '{}'::text[])) AS cfg (c)
                              WHERE cfg.c LIKE 'search\_path=%')) p
  HAVING count(*) > 0;
  check_name := 'search_path'; ok := v_detail IS NULL;
  detail := CASE WHEN v_detail IS NULL THEN NULL ELSE 'without SET search_path: ' || v_detail END;
  RETURN NEXT;

  -- rakub_app owns nothing and has no CREATE.
  SELECT string_agg(x.problem, '; ') INTO v_detail
    FROM (SELECT 'rakub_app is superuser' AS problem
            FROM pg_catalog.pg_roles r WHERE r.rolname = 'rakub_app' AND r.rolsuper
          UNION ALL
          SELECT format('rakub_app owns %s objects in hr/audit', count(*))
            FROM pg_catalog.pg_class cl JOIN pg_catalog.pg_namespace ns ON ns.oid = cl.relnamespace
           WHERE ns.nspname IN ('hr', 'audit') AND cl.relowner = 'rakub_app'::regrole
          HAVING count(*) > 0
          UNION ALL
          SELECT format('rakub_app owns %s functions in hr/audit', count(*))
            FROM pg_catalog.pg_proc p JOIN pg_catalog.pg_namespace ns ON ns.oid = p.pronamespace
           WHERE ns.nspname IN ('hr', 'audit') AND p.proowner = 'rakub_app'::regrole
          HAVING count(*) > 0
          UNION ALL
          SELECT 'rakub_app owns schema ' || ns.nspname
            FROM pg_catalog.pg_namespace ns WHERE ns.nspowner = 'rakub_app'::regrole
          UNION ALL
          SELECT 'rakub_app has CREATE on schema ' || s
            FROM unnest(ARRAY['hr', 'audit', 'public']) AS s
           WHERE has_schema_privilege('rakub_app', s, 'CREATE')) x;
  check_name := 'app_role'; ok := v_detail IS NULL; detail := v_detail; RETURN NEXT;
END
$$;

-- =====================================================================================
-- Row-level security
-- =====================================================================================

ALTER TABLE hr.authorised_signatures  ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.authorised_signatures  FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.report_catalogue       ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.report_catalogue       FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.adhoc_datasets         ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.adhoc_datasets         FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.adhoc_dataset_columns  ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.adhoc_dataset_columns  FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.saved_reports          ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.saved_reports          FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.report_runs            ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.report_runs            FORCE ROW LEVEL SECURITY;

CREATE POLICY owner_all ON hr.authorised_signatures FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.report_catalogue      FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.adhoc_datasets        FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.adhoc_dataset_columns FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.saved_reports         FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.report_runs           FOR ALL TO rakub_owner USING (true) WITH CHECK (true);

-- Authorised signatures: employee_records view and the employee visible, or own.
CREATE POLICY authorised_signatures_select ON hr.authorised_signatures FOR SELECT TO rakub_app, rakub_report
  USING ((hr.has_permission('employee_records', 'view') AND hr.can_see_employee(employee_id))
         OR employee_id = hr.current_employee_id());
CREATE POLICY authorised_signatures_insert ON hr.authorised_signatures FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (hr.has_permission('employee_records', 'create') AND hr.can_see_employee(employee_id));
CREATE POLICY authorised_signatures_update ON hr.authorised_signatures FOR UPDATE TO rakub_app, rakub_report
  USING ((hr.has_permission('employee_records', 'edit') OR hr.has_permission('employee_records', 'approve'))
         AND hr.can_see_employee(employee_id))
  WITH CHECK ((hr.has_permission('employee_records', 'edit') OR hr.has_permission('employee_records', 'approve'))
              AND hr.can_see_employee(employee_id));

-- Report catalogue: readable by every signed-in role; writes need reports edit.
CREATE POLICY report_catalogue_select ON hr.report_catalogue FOR SELECT TO rakub_app, rakub_report
  USING (true);
CREATE POLICY report_catalogue_insert ON hr.report_catalogue FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (hr.has_permission('reports', 'edit'));
CREATE POLICY report_catalogue_update ON hr.report_catalogue FOR UPDATE TO rakub_app, rakub_report
  USING (hr.has_permission('reports', 'edit'))
  WITH CHECK (hr.has_permission('reports', 'edit'));

-- Ad-hoc datasets and columns: adhoc_reports view to read; edit to write.
CREATE POLICY adhoc_datasets_select ON hr.adhoc_datasets FOR SELECT TO rakub_app, rakub_report
  USING (hr.has_permission('adhoc_reports', 'view'));
CREATE POLICY adhoc_datasets_insert ON hr.adhoc_datasets FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (hr.has_permission('adhoc_reports', 'edit'));
CREATE POLICY adhoc_datasets_update ON hr.adhoc_datasets FOR UPDATE TO rakub_app, rakub_report
  USING (hr.has_permission('adhoc_reports', 'edit'))
  WITH CHECK (hr.has_permission('adhoc_reports', 'edit'));
CREATE POLICY adhoc_dataset_columns_select ON hr.adhoc_dataset_columns FOR SELECT TO rakub_app, rakub_report
  USING (hr.has_permission('adhoc_reports', 'view'));
CREATE POLICY adhoc_dataset_columns_insert ON hr.adhoc_dataset_columns FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (hr.has_permission('adhoc_reports', 'edit'));
CREATE POLICY adhoc_dataset_columns_update ON hr.adhoc_dataset_columns FOR UPDATE TO rakub_app, rakub_report
  USING (hr.has_permission('adhoc_reports', 'edit'))
  WITH CHECK (hr.has_permission('adhoc_reports', 'edit'));

-- Saved reports: own, or shared ones when the user has view on the dataset's resource;
-- only the owner inserts and updates.
CREATE POLICY saved_reports_select ON hr.saved_reports FOR SELECT TO rakub_app, rakub_report
  USING (owner_user_id = hr.current_user_id()
         OR (is_shared AND EXISTS (SELECT 1 FROM hr.adhoc_datasets d
                                    WHERE d.id = dataset_id AND hr.has_permission(d.resource_code, 'view'))));
CREATE POLICY saved_reports_insert ON hr.saved_reports FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (owner_user_id = hr.current_user_id() AND hr.has_permission('adhoc_reports', 'view'));
CREATE POLICY saved_reports_update ON hr.saved_reports FOR UPDATE TO rakub_app, rakub_report
  USING (owner_user_id = hr.current_user_id())
  WITH CHECK (owner_user_id = hr.current_user_id());

-- Report runs: own runs, or all with audit_trail view; insert only for oneself.
CREATE POLICY report_runs_select ON hr.report_runs FOR SELECT TO rakub_app, rakub_report
  USING (user_id = hr.current_user_id() OR hr.has_permission('audit_trail', 'view'));
CREATE POLICY report_runs_insert ON hr.report_runs FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (user_id = hr.current_user_id());

-- =====================================================================================
-- Grants (default privileges from step 01 cover the tables: SELECT, INSERT, UPDATE for
-- rakub_app, SELECT for rakub_report; no DELETE)
-- =====================================================================================

-- Report run log rows never change.
REVOKE UPDATE ON hr.report_runs FROM rakub_app;

-- Views are read-only.
REVOKE INSERT, UPDATE ON
  hr.v_authorised_signatures, hr.v_employee_master, hr.v_employee_lists, hr.v_active_employee_list,
  hr.v_resigned_by_year, hr.v_tenure_sheet, hr.v_employee_training_status, hr.v_discipline_case_report,
  hr.v_increment_count, hr.v_pay_entry_types, hr.v_pay_letter_data, hr.v_basic_initial_current,
  hr.v_nps_basic, hr.v_nps_comparison, hr.v_transfer_history, hr.v_privilege_leave_monthly,
  hr.v_punch_log, hr.v_employee_ageing, hr.v_employee_growth_by_year, hr.v_duration_current_designation,
  hr.v_increment_promotion_by_year, hr.v_employment_history, hr.v_designation_summary,
  hr.v_retirement_by_year, hr.v_grade_manpower_branch, hr.v_grade_manpower_ho, hr.v_pf_product_profit,
  hr.v_pf_product_profit_summary, hr.v_risk_charge, hr.v_experience_certificate, hr.v_acr_front_page
  FROM rakub_app;
GRANT SELECT ON
  hr.v_authorised_signatures, hr.v_employee_master, hr.v_employee_lists, hr.v_active_employee_list,
  hr.v_resigned_by_year, hr.v_tenure_sheet, hr.v_employee_training_status, hr.v_discipline_case_report,
  hr.v_increment_count, hr.v_pay_entry_types, hr.v_pay_letter_data, hr.v_basic_initial_current,
  hr.v_nps_basic, hr.v_nps_comparison, hr.v_transfer_history, hr.v_privilege_leave_monthly,
  hr.v_punch_log, hr.v_employee_ageing, hr.v_employee_growth_by_year, hr.v_duration_current_designation,
  hr.v_increment_promotion_by_year, hr.v_employment_history, hr.v_designation_summary,
  hr.v_retirement_by_year, hr.v_grade_manpower_branch, hr.v_grade_manpower_ho, hr.v_pf_product_profit,
  hr.v_pf_product_profit_summary, hr.v_risk_charge, hr.v_experience_certificate, hr.v_acr_front_page
  TO rakub_app, rakub_report;

GRANT EXECUTE ON FUNCTION hr.format_taka(bigint)                         TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.can_run_report(text)                        TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.report_coverage()                           TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.employee_list_as_on(date)                   TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.joining_list(date, date)                    TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.confirmation_due_list(date)                 TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.attendance_summary(date, date, uuid)        TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.fy_training_participants(smallint)          TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.run_adhoc_report(jsonb, text)               TO rakub_app, rakub_report;
-- Called by the invoker functions and the saved-report trigger, so the caller needs them.
GRANT EXECUTE ON FUNCTION hr.adhoc_column(uuid, text)                    TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.adhoc_build_query(uuid, jsonb, integer)     TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.adhoc_check_value(text, text, text)         TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.log_report_run(text, uuid, jsonb, text, integer) TO rakub_app;
-- hr.database_health is owner-only (spec 23 F): no grant. Trigger functions: no grants.

SELECT hr.assert_rls_conventions();

COMMIT;
