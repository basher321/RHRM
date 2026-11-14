-- 009_service_book.sql  (specs/08_db_service_book.md; numbered 009 because 008 is
-- 008_joining_release)
-- Run as rakub_owner (via db/tools/migrate.ps1).
-- Posting nature; charge sheets, punishments, suspensions and separations (order-type,
-- step 07 Part B rules); last office after separation; the PRL/retirement job; legacy
-- service book entries; the derived service book.
--
-- History periods are '[)' (CLAUDE.md): a posting or status row closed "on" a date D
-- gets effective_to = D, so its last day is D - 1.
--
-- Side effects of suspensions and separations run in AFTER UPDATE triggers (in the same
-- statement), so a separation is already issued when it revokes a suspension.
--
-- Maker-checker exemption for the PRL/retirement job only: a row is exempt when the
-- statement runs as rakub_owner (true only inside SECURITY DEFINER code, never for a
-- direct rakub_app statement) AND comments = 'system: PRL/retirement job'. A session
-- setting is not used because any user can set one.

BEGIN;

-- =====================================================================================
-- A. Posting nature
-- =====================================================================================

ALTER TABLE hr.employee_postings
  ADD COLUMN appointment_nature TEXT NOT NULL DEFAULT 'substantive'
    CHECK (appointment_nature IN ('substantive', 'officiating', 'current_charge', 'additional_charge')),
  ADD COLUMN charge_of_post_id uuid NULL REFERENCES hr.posts (id) ON DELETE RESTRICT,
  ADD CONSTRAINT employee_postings_charge_post_ck
    CHECK ((appointment_nature IN ('current_charge', 'additional_charge')) = (charge_of_post_id IS NOT NULL));
CREATE INDEX employee_postings_charge_of_post_id_idx ON hr.employee_postings (charge_of_post_id);

-- =====================================================================================
-- Shared order rules (step 07 Part B), extended to the new order tables
-- =====================================================================================

CREATE OR REPLACE FUNCTION hr.check_new_order() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_new    jsonb   := to_jsonb(NEW);
  v_system boolean := current_user = 'rakub_owner'
                      AND (v_new ->> 'comments') IS NOT DISTINCT FROM 'system: PRL/retirement job';
BEGIN
  IF NEW.status <> 'draft' THEN
    RAISE EXCEPTION 'A new row in % must start as draft (got %)', TG_TABLE_NAME, NEW.status
      USING ERRCODE = 'check_violation';
  END IF;
  IF TG_TABLE_NAME <> 'charge_handovers' THEN
    IF NOT v_system AND (v_new ->> 'created_by')::uuid IS DISTINCT FROM hr.current_user_id() THEN
      RAISE EXCEPTION 'created_by must be the current user'
        USING ERRCODE = 'check_violation';
    END IF;
    IF v_new ->> 'issued_by' IS NOT NULL OR v_new ->> 'issued_at' IS NOT NULL THEN
      RAISE EXCEPTION 'issued_by and issued_at are set only when the order is issued'
        USING ERRCODE = 'check_violation';
    END IF;
  ELSIF v_new ->> 'completed_at' IS NOT NULL THEN
    RAISE EXCEPTION 'completed_at is set only when the handover is completed'
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE OR REPLACE FUNCTION hr.check_order_status() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_old      jsonb := to_jsonb(OLD);
  v_new      jsonb := to_jsonb(NEW);
  v_me       uuid  := hr.current_user_id();
  v_system   boolean := current_user = 'rakub_owner'
                        AND (v_new ->> 'comments') IS NOT DISTINCT FROM 'system: PRL/retirement job';
  v_final    text[];
  v_allowed  text[];
  v_resource text;
BEGIN
  v_final := CASE TG_TABLE_NAME
    WHEN 'appointments'     THEN ARRAY['joined', 'cancelled', 'lapsed']
    WHEN 'transfer_orders'  THEN ARRAY['joined', 'stayed', 'cancelled']
    WHEN 'promotion_orders' THEN ARRAY['joined', 'cancelled']
    WHEN 'charge_handovers' THEN ARRAY['completed', 'cancelled']
    WHEN 'charge_sheets'    THEN ARRAY['decided', 'cancelled']
    WHEN 'punishments'      THEN ARRAY['issued', 'cancelled']
    WHEN 'suspensions'      THEN ARRAY['revoked', 'cancelled']
    WHEN 'separations'      THEN ARRAY['issued', 'cancelled']
  END;
  IF OLD.status = ANY (v_final) THEN
    RAISE EXCEPTION '% % is %; it can no longer change', TG_TABLE_NAME, OLD.id, OLD.status
      USING ERRCODE = 'check_violation';
  END IF;

  IF TG_TABLE_NAME <> 'charge_handovers' THEN
    IF (v_new -> 'created_by') IS DISTINCT FROM (v_old -> 'created_by') THEN
      RAISE EXCEPTION 'created_by of % % cannot change', TG_TABLE_NAME, OLD.id
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT (OLD.status = 'draft' AND NEW.status = 'issued')
       AND ((v_new -> 'issued_by') IS DISTINCT FROM (v_old -> 'issued_by')
         OR (v_new -> 'issued_at') IS DISTINCT FROM (v_old -> 'issued_at')) THEN
      RAISE EXCEPTION 'issued_by and issued_at are set only when the order is issued'
        USING ERRCODE = 'check_violation';
    END IF;
  ELSIF NOT (OLD.status = 'draft' AND NEW.status = 'completed')
        AND (v_new -> 'completed_at') IS DISTINCT FROM (v_old -> 'completed_at') THEN
    RAISE EXCEPTION 'completed_at is set only when the handover is completed'
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.status IS DISTINCT FROM OLD.status THEN
    v_allowed := CASE TG_TABLE_NAME
      WHEN 'appointments'     THEN ARRAY['draft>issued', 'draft>cancelled', 'issued>joined',
                                         'issued>cancelled', 'issued>lapsed']
      WHEN 'transfer_orders'  THEN ARRAY['draft>issued', 'draft>cancelled', 'issued>released',
                                         'issued>stayed', 'issued>cancelled', 'released>joined',
                                         'released>cancelled']
      WHEN 'promotion_orders' THEN ARRAY['draft>issued', 'draft>cancelled', 'issued>released',
                                         'issued>joined', 'issued>cancelled', 'released>joined',
                                         'released>cancelled']
      WHEN 'charge_handovers' THEN ARRAY['draft>completed', 'draft>cancelled']
      WHEN 'charge_sheets'    THEN ARRAY['draft>issued', 'draft>cancelled', 'issued>reply_received',
                                         'issued>under_inquiry', 'issued>decided',
                                         'reply_received>under_inquiry', 'reply_received>decided',
                                         'under_inquiry>decided']
      WHEN 'punishments'      THEN ARRAY['draft>issued', 'draft>cancelled']
      WHEN 'suspensions'      THEN ARRAY['draft>issued', 'draft>cancelled', 'issued>revoked']
      WHEN 'separations'      THEN ARRAY['draft>issued', 'draft>cancelled']
    END;
    IF NOT ((OLD.status || '>' || NEW.status) = ANY (v_allowed)) THEN
      RAISE EXCEPTION 'Status of % % cannot change from % to %', TG_TABLE_NAME, OLD.id, OLD.status, NEW.status
        USING ERRCODE = 'check_violation';
    END IF;

    IF OLD.status = 'draft' AND NEW.status = 'issued' THEN
      IF v_system THEN
        -- PRL/retirement job: creator and issuer are the system user (superadmin).
        NEW.issued_by := (v_new ->> 'created_by')::uuid;
        NEW.issued_at := now();
        RETURN NEW;
      END IF;
      v_resource := CASE TG_TABLE_NAME
                      WHEN 'appointments'     THEN 'service_events'
                      WHEN 'transfer_orders'  THEN 'transfers'
                      WHEN 'promotion_orders' THEN 'promotions'
                      WHEN 'separations'      THEN 'service_events'
                      ELSE 'disciplinary_cases'
                    END;
      IF NOT hr.has_permission(v_resource, 'approve') THEN
        RAISE EXCEPTION 'Issuing % % needs approve permission on %', TG_TABLE_NAME, OLD.id, v_resource
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      IF v_me IS NOT DISTINCT FROM (v_new ->> 'created_by')::uuid THEN
        RAISE EXCEPTION 'The maker cannot issue their own order (% %)', TG_TABLE_NAME, OLD.id
          USING ERRCODE = 'check_violation';
      END IF;
      IF TG_TABLE_NAME = 'appointments' THEN
        IF NOT hr.can_see_office((v_new ->> 'office_id')::uuid) THEN
          RAISE EXCEPTION 'Issuing appointment % needs the place of posting in your scope', OLD.id
            USING ERRCODE = 'insufficient_privilege';
        END IF;
      ELSIF NOT hr.can_see_employee((v_new ->> 'employee_id')::uuid) THEN
        RAISE EXCEPTION 'Issuing % % needs the employee in your scope', TG_TABLE_NAME, OLD.id
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      NEW.issued_by := v_me;
      NEW.issued_at := now();
    ELSIF TG_TABLE_NAME = 'charge_handovers' AND NEW.status = 'completed' THEN
      NEW.completed_at := now();
    END IF;
  END IF;

  RETURN NEW;
END
$$;

-- =====================================================================================
-- Internal helpers (SECURITY DEFINER, no EXECUTE grant; called only from SECURITY
-- DEFINER triggers and functions of this migration)
-- =====================================================================================

-- True if the employee has a transfer or promotion order in status issued or released.
CREATE FUNCTION hr.has_open_order(p_employee_id uuid) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  SELECT EXISTS (SELECT 1 FROM hr.transfer_orders t
                  WHERE t.employee_id = p_employee_id AND t.status IN ('issued', 'released'))
      OR EXISTS (SELECT 1 FROM hr.promotion_orders p
                  WHERE p.employee_id = p_employee_id AND p.status IN ('issued', 'released'))
$$;

-- The caller has edit on the resource and the employee's office in scope (42501 if not).
CREATE FUNCTION hr.assert_can_edit_employee(p_resource text, p_employee_id uuid) RETURNS void
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_office uuid;
BEGIN
  IF NOT hr.has_permission(p_resource, 'edit') THEN
    RAISE EXCEPTION 'This change needs edit permission on %', p_resource
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT COALESCE(e.current_office_id, e.appointed_office_id) INTO v_office
    FROM hr.employees e WHERE e.id = p_employee_id;
  IF NOT hr.can_see_office(v_office) THEN
    RAISE EXCEPTION 'This change needs the employee''s office in your scope'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
END
$$;

-- Close the employee's open status row on p_from ('[)': its last day is p_from - 1)
-- and insert a new status row from p_from.
CREATE FUNCTION hr.close_status_and_insert(p_employee_id uuid, p_status_code text, p_from date,
                                           p_order_no text, p_reason text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_row_id  uuid;
  v_row_from date;
  v_status  uuid;
BEGIN
  SELECT id INTO v_status FROM hr.employment_statuses WHERE status_code = p_status_code;
  IF v_status IS NULL THEN
    RAISE EXCEPTION 'Unknown employment status %', p_status_code
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT s.id, s.effective_from INTO v_row_id, v_row_from
    FROM hr.employee_status_history s
   WHERE s.employee_id = p_employee_id AND s.effective_to IS NULL
   FOR UPDATE;
  IF v_row_id IS NOT NULL THEN
    IF v_row_from >= p_from THEN
      RAISE EXCEPTION 'The current status row starts on %, not before %', v_row_from, p_from
        USING ERRCODE = 'check_violation';
    END IF;
    UPDATE hr.employee_status_history SET effective_to = p_from WHERE id = v_row_id;
  END IF;

  INSERT INTO hr.employee_status_history (employee_id, status_id, reason, order_no, effective_from)
  VALUES (p_employee_id, v_status, p_reason, p_order_no, p_from);
END
$$;

-- =====================================================================================
-- C. Charge sheets (resource disciplinary_cases) - created first: suspensions and
-- punishments refer to it
-- =====================================================================================

CREATE TABLE hr.charge_sheets (
  id                 uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  order_no           TEXT        NOT NULL UNIQUE,
  order_date         DATE        NOT NULL,
  employee_id        uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  allegations        TEXT        NOT NULL,
  source             TEXT        NOT NULL
                       CHECK (source IN ('audit_part1', 'special_audit', 'complaint', 'icc', 'other')),
  source_ref         TEXT        NULL,
  reply_due_date     DATE        NULL,
  reply_received_on  DATE        NULL,
  inquiry_officer_id uuid        NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  inquiry_report_on  DATE        NULL,
  decision           TEXT        NULL CHECK (decision IN ('exonerated', 'warning', 'punished', 'withdrawn')),
  decision_on        DATE        NULL,
  decision_order_no  TEXT        NULL,
  status             TEXT        NOT NULL DEFAULT 'draft'
                       CHECK (status IN ('draft', 'issued', 'reply_received', 'under_inquiry',
                                         'decided', 'cancelled')),
  created_by         uuid        NOT NULL DEFAULT hr.current_user_id()
                       REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  issued_by          uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  issued_at          timestamptz NULL,
  letter_document_id uuid        NULL REFERENCES hr.documents (id) ON DELETE RESTRICT,
  cancel_reason      TEXT        NULL,
  comments           TEXT        NULL,
  created_at         timestamptz NOT NULL DEFAULT now(),
  updated_at         timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT charge_sheets_inquiry_officer_ck
    CHECK (inquiry_officer_id IS NULL OR inquiry_officer_id <> employee_id)
);
CREATE INDEX charge_sheets_employee_id_idx        ON hr.charge_sheets (employee_id);
CREATE INDEX charge_sheets_inquiry_officer_id_idx ON hr.charge_sheets (inquiry_officer_id);
CREATE INDEX charge_sheets_created_by_idx         ON hr.charge_sheets (created_by);
CREATE INDEX charge_sheets_issued_by_idx          ON hr.charge_sheets (issued_by);
CREATE INDEX charge_sheets_letter_document_id_idx ON hr.charge_sheets (letter_document_id);
SELECT hr.attach_standard_triggers('hr.charge_sheets');

-- reply_received needs reply_received_on; decided needs decision, decision_on and
-- decision_order_no.
CREATE FUNCTION hr.check_charge_sheet_rules() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
BEGIN
  IF NEW.status = 'reply_received' AND NEW.reply_received_on IS NULL THEN
    RAISE EXCEPTION 'Charge sheet %: reply_received needs reply_received_on', NEW.order_no
      USING ERRCODE = 'check_violation';
  END IF;
  IF NEW.status = 'decided'
     AND (NEW.decision IS NULL OR NEW.decision_on IS NULL OR NEW.decision_order_no IS NULL) THEN
    RAISE EXCEPTION 'Charge sheet %: decided needs decision, decision_on and decision_order_no', NEW.order_no
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_10_order_no BEFORE INSERT ON hr.charge_sheets
  FOR EACH ROW EXECUTE FUNCTION hr.set_order_no();
CREATE TRIGGER trg_10_order_status BEFORE UPDATE ON hr.charge_sheets
  FOR EACH ROW EXECUTE FUNCTION hr.check_order_status();
CREATE TRIGGER trg_15_new_order BEFORE INSERT ON hr.charge_sheets
  FOR EACH ROW EXECUTE FUNCTION hr.check_new_order();
CREATE TRIGGER trg_20_charge_sheet_rules BEFORE INSERT OR UPDATE ON hr.charge_sheets
  FOR EACH ROW EXECUTE FUNCTION hr.check_charge_sheet_rules();

-- =====================================================================================
-- D. Punishments (resource disciplinary_cases)
-- =====================================================================================

CREATE TABLE hr.punishments (
  id                     uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  order_no               TEXT        NOT NULL UNIQUE,
  order_date             DATE        NOT NULL,
  employee_id            uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  charge_sheet_id        uuid        NULL REFERENCES hr.charge_sheets (id) ON DELETE RESTRICT,
  punishment_kind        TEXT        NOT NULL
                           CHECK (punishment_kind IN ('censure', 'withholding_increment',
                                  'withholding_promotion', 'recovery_from_pay',
                                  'reduction_lower_scale', 'reduction_lower_grade',
                                  'reduction_lower_post', 'compulsory_retirement',
                                  'removal', 'dismissal')),
  severity               TEXT        GENERATED ALWAYS AS (
                           CASE WHEN punishment_kind IN ('censure', 'withholding_increment',
                                                         'withholding_promotion', 'recovery_from_pay')
                                THEN 'minor' ELSE 'major' END) STORED,
  effective_from         DATE        NOT NULL,
  effective_to           DATE        NULL,
  increments_withheld    SMALLINT    NULL CHECK (increments_withheld > 0),
  recovery_amount_poisha BIGINT      NULL CHECK (recovery_amount_poisha > 0),
  currency_code          CHAR(3)     NOT NULL DEFAULT 'BDT',
  details                TEXT        NULL,
  status                 TEXT        NOT NULL DEFAULT 'draft'
                           CHECK (status IN ('draft', 'issued', 'cancelled')),
  created_by             uuid        NOT NULL DEFAULT hr.current_user_id()
                           REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  issued_by              uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  issued_at              timestamptz NULL,
  letter_document_id     uuid        NULL REFERENCES hr.documents (id) ON DELETE RESTRICT,
  cancel_reason          TEXT        NULL,
  comments               TEXT        NULL,
  created_at             timestamptz NOT NULL DEFAULT now(),
  updated_at             timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT punishments_increments_ck
    CHECK (punishment_kind <> 'withholding_increment' OR increments_withheld IS NOT NULL),
  CONSTRAINT punishments_recovery_ck
    CHECK (punishment_kind <> 'recovery_from_pay' OR recovery_amount_poisha IS NOT NULL),
  CONSTRAINT punishments_major_needs_sheet_ck
    CHECK (punishment_kind IN ('censure', 'withholding_increment', 'withholding_promotion',
                               'recovery_from_pay')
           OR charge_sheet_id IS NOT NULL)
);
CREATE INDEX punishments_employee_id_idx        ON hr.punishments (employee_id);
CREATE INDEX punishments_charge_sheet_id_idx    ON hr.punishments (charge_sheet_id);
CREATE INDEX punishments_created_by_idx         ON hr.punishments (created_by);
CREATE INDEX punishments_issued_by_idx          ON hr.punishments (issued_by);
CREATE INDEX punishments_letter_document_id_idx ON hr.punishments (letter_document_id);
SELECT hr.attach_standard_triggers('hr.punishments');

CREATE TRIGGER trg_10_order_no BEFORE INSERT ON hr.punishments
  FOR EACH ROW EXECUTE FUNCTION hr.set_order_no();
CREATE TRIGGER trg_10_order_status BEFORE UPDATE ON hr.punishments
  FOR EACH ROW EXECUTE FUNCTION hr.check_order_status();
CREATE TRIGGER trg_15_new_order BEFORE INSERT ON hr.punishments
  FOR EACH ROW EXECUTE FUNCTION hr.check_new_order();

-- Deferred 'punished' check: fires at COMMIT (or at SET CONSTRAINTS ... IMMEDIATE) for a
-- charge sheet decided 'punished', and requires an issued punishment linked to it by
-- then. Read-only; SECURITY DEFINER so it sees every punishment row.
CREATE FUNCTION hr.check_punished_has_punishment() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM hr.punishments p
                  WHERE p.charge_sheet_id = NEW.id AND p.status = 'issued') THEN
    RAISE EXCEPTION 'Charge sheet % is decided ''punished'' but has no issued punishment', NEW.order_no
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NULL;
END
$$;

CREATE CONSTRAINT TRIGGER trg_charge_sheet_punished
  AFTER INSERT OR UPDATE ON hr.charge_sheets
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW WHEN (NEW.status = 'decided' AND NEW.decision = 'punished')
  EXECUTE FUNCTION hr.check_punished_has_punishment();

-- =====================================================================================
-- B. Suspensions (resource disciplinary_cases)
-- =====================================================================================

CREATE TABLE hr.suspensions (
  id                 uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  order_no           TEXT        NOT NULL UNIQUE,
  order_date         DATE        NOT NULL,
  employee_id        uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  charge_sheet_id    uuid        NULL REFERENCES hr.charge_sheets (id) ON DELETE RESTRICT,
  reason             TEXT        NOT NULL,
  effective_from     DATE        NOT NULL,
  subsistence_bps    INTEGER     NOT NULL DEFAULT 5000 CHECK (subsistence_bps BETWEEN 0 AND 10000),
  revoke_order_no    TEXT        NULL,
  revoked_on         DATE        NULL,
  revoke_outcome     TEXT        NULL
                       CHECK (revoke_outcome IN ('reinstated', 'reinstated_full_pay', 'separated')),
  status             TEXT        NOT NULL DEFAULT 'draft'
                       CHECK (status IN ('draft', 'issued', 'revoked', 'cancelled')),
  created_by         uuid        NOT NULL DEFAULT hr.current_user_id()
                       REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  issued_by          uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  issued_at          timestamptz NULL,
  letter_document_id uuid        NULL REFERENCES hr.documents (id) ON DELETE RESTRICT,
  cancel_reason      TEXT        NULL,
  comments           TEXT        NULL,
  created_at         timestamptz NOT NULL DEFAULT now(),
  updated_at         timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX suspensions_employee_id_idx        ON hr.suspensions (employee_id);
CREATE UNIQUE INDEX suspensions_one_issued_uq   ON hr.suspensions (employee_id) WHERE status = 'issued';
CREATE INDEX suspensions_charge_sheet_id_idx    ON hr.suspensions (charge_sheet_id);
CREATE INDEX suspensions_created_by_idx         ON hr.suspensions (created_by);
CREATE INDEX suspensions_issued_by_idx          ON hr.suspensions (issued_by);
CREATE INDEX suspensions_letter_document_id_idx ON hr.suspensions (letter_document_id);
SELECT hr.attach_standard_triggers('hr.suspensions');

-- On issue: active employee, no open order. On revoke: date rule, outcome required;
-- 'separated' needs an issued separation dated revoked_on. SECURITY DEFINER so it sees
-- every order and status row; it changes nothing.
CREATE FUNCTION hr.check_suspension_rules() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_kind text;
BEGIN
  IF TG_OP = 'UPDATE' AND OLD.status = 'draft' AND NEW.status = 'issued' THEN
    SELECT s.status_kind INTO v_kind
      FROM hr.employees e JOIN hr.employment_statuses s ON s.id = e.current_status_id
     WHERE e.id = NEW.employee_id;
    IF v_kind IS DISTINCT FROM 'active' THEN
      RAISE EXCEPTION 'Only an active employee can be suspended (status kind is %)', coalesce(v_kind, 'none')
        USING ERRCODE = 'check_violation';
    END IF;
    IF hr.has_open_order(NEW.employee_id) THEN
      RAISE EXCEPTION 'The employee has an open transfer or promotion order'
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  IF TG_OP = 'UPDATE' AND OLD.status = 'issued' AND NEW.status = 'revoked' THEN
    IF NEW.revoked_on IS NULL OR NEW.revoke_outcome IS NULL THEN
      RAISE EXCEPTION 'Revoking suspension % needs revoked_on and revoke_outcome', NEW.order_no
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.revoked_on < NEW.effective_from THEN
      RAISE EXCEPTION 'A suspension cannot be revoked (%) before it started (%)', NEW.revoked_on, NEW.effective_from
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.revoke_outcome = 'separated'
       AND NOT EXISTS (SELECT 1 FROM hr.separations sp
                        WHERE sp.employee_id = NEW.employee_id AND sp.status = 'issued'
                          AND sp.effective_date = NEW.revoked_on) THEN
      RAISE EXCEPTION 'Outcome separated needs an issued separation effective %', NEW.revoked_on
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  RETURN NEW;
END
$$;

-- Issued: status 'suspended' from effective_from. Revoked as reinstated: status
-- 'employed' from revoked_on. (Outcome 'separated' changes nothing here: the separation
-- has already set the status.) Checks the caller first.
CREATE FUNCTION hr.suspension_effects() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
BEGIN
  IF OLD.status = 'draft' AND NEW.status = 'issued' THEN
    PERFORM hr.assert_can_edit_employee('disciplinary_cases', NEW.employee_id);
    PERFORM hr.close_status_and_insert(NEW.employee_id, 'suspended', NEW.effective_from,
                                       NEW.order_no, NEW.reason);
    PERFORM hr.refresh_employee_current(current_date, NEW.employee_id);
  ELSIF OLD.status = 'issued' AND NEW.status = 'revoked'
        AND NEW.revoke_outcome IN ('reinstated', 'reinstated_full_pay') THEN
    PERFORM hr.assert_can_edit_employee('disciplinary_cases', NEW.employee_id);
    PERFORM hr.close_status_and_insert(NEW.employee_id, 'employed', NEW.revoked_on,
                                       NEW.revoke_order_no, 'Suspension revoked');
    PERFORM hr.refresh_employee_current(current_date, NEW.employee_id);
  END IF;
  RETURN NULL;
END
$$;

CREATE TRIGGER trg_10_order_no BEFORE INSERT ON hr.suspensions
  FOR EACH ROW EXECUTE FUNCTION hr.set_order_no();
CREATE TRIGGER trg_10_order_status BEFORE UPDATE ON hr.suspensions
  FOR EACH ROW EXECUTE FUNCTION hr.check_order_status();
CREATE TRIGGER trg_15_new_order BEFORE INSERT ON hr.suspensions
  FOR EACH ROW EXECUTE FUNCTION hr.check_new_order();
CREATE TRIGGER trg_20_suspension_rules BEFORE INSERT OR UPDATE ON hr.suspensions
  FOR EACH ROW EXECUTE FUNCTION hr.check_suspension_rules();
CREATE TRIGGER trg_40_suspension_effects AFTER UPDATE ON hr.suspensions
  FOR EACH ROW WHEN (OLD.status IS DISTINCT FROM NEW.status)
  EXECUTE FUNCTION hr.suspension_effects();

-- =====================================================================================
-- E. Separations (resource service_events)
-- =====================================================================================

CREATE TABLE hr.separations (
  id                 uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  order_no           TEXT        NOT NULL UNIQUE,
  order_date         DATE        NOT NULL,
  employee_id        uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  separation_kind    TEXT        NOT NULL
                       CHECK (separation_kind IN ('resigned', 'retired', 'self_retired', 'terminated',
                                                  'force_terminated', 'dismissed', 'removed', 'deceased')),
  effective_date     DATE        NOT NULL,
  reason             TEXT        NULL,
  punishment_id      uuid        NULL REFERENCES hr.punishments (id) ON DELETE RESTRICT,
  date_of_death      DATE        NULL,
  status             TEXT        NOT NULL DEFAULT 'draft'
                       CHECK (status IN ('draft', 'issued', 'cancelled')),
  created_by         uuid        NOT NULL DEFAULT hr.current_user_id()
                       REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  issued_by          uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  issued_at          timestamptz NULL,
  letter_document_id uuid        NULL REFERENCES hr.documents (id) ON DELETE RESTRICT,
  cancel_reason      TEXT        NULL,
  comments           TEXT        NULL,
  created_at         timestamptz NOT NULL DEFAULT now(),
  updated_at         timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX separations_employee_id_idx        ON hr.separations (employee_id);
CREATE UNIQUE INDEX separations_one_issued_uq   ON hr.separations (employee_id) WHERE status = 'issued';
CREATE INDEX separations_punishment_id_idx      ON hr.separations (punishment_id);
CREATE INDEX separations_created_by_idx         ON hr.separations (created_by);
CREATE INDEX separations_issued_by_idx          ON hr.separations (issued_by);
CREATE INDEX separations_letter_document_id_idx ON hr.separations (letter_document_id);
SELECT hr.attach_standard_triggers('hr.separations');

-- deceased: date_of_death = effective_date (always). On issue: dismissed / removed need
-- an issued punishment of kind dismissal / removal; no open transfer or promotion order.
-- SECURITY DEFINER so it sees every punishment and order; it changes nothing.
CREATE FUNCTION hr.check_separation_rules() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_needed text;
BEGIN
  IF NEW.separation_kind = 'deceased' AND NEW.date_of_death IS DISTINCT FROM NEW.effective_date THEN
    RAISE EXCEPTION 'A deceased separation needs date_of_death equal to effective_date'
      USING ERRCODE = 'check_violation';
  END IF;

  IF TG_OP = 'UPDATE' AND OLD.status = 'draft' AND NEW.status = 'issued' THEN
    v_needed := CASE NEW.separation_kind WHEN 'dismissed' THEN 'dismissal'
                                         WHEN 'removed'   THEN 'removal' END;
    IF v_needed IS NOT NULL AND NOT EXISTS (
         SELECT 1 FROM hr.punishments p
          WHERE p.employee_id = NEW.employee_id AND p.status = 'issued'
            AND p.punishment_kind = v_needed
            AND (NEW.punishment_id IS NULL OR p.id = NEW.punishment_id)) THEN
      RAISE EXCEPTION 'A % separation needs an issued % punishment', NEW.separation_kind, v_needed
        USING ERRCODE = 'check_violation';
    END IF;
    IF hr.has_open_order(NEW.employee_id) THEN
      RAISE EXCEPTION 'The employee has an open transfer or promotion order'
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  RETURN NEW;
END
$$;

-- On issue: close the posting (if it started before effective_date) and the status row
-- on effective_date, insert the new status, revoke any issued suspension as
-- 'separated', refresh current_*. Checks the caller first, except for rows issued by
-- the PRL/retirement job (issued_by = created_by is only possible through its
-- exemption; the job checks edit on service_events itself).
CREATE FUNCTION hr.separation_effects() RETURNS trigger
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

  PERFORM hr.refresh_employee_current(current_date, NEW.employee_id);
  RETURN NULL;
END
$$;

CREATE TRIGGER trg_10_order_no BEFORE INSERT ON hr.separations
  FOR EACH ROW EXECUTE FUNCTION hr.set_order_no();
CREATE TRIGGER trg_10_order_status BEFORE UPDATE ON hr.separations
  FOR EACH ROW EXECUTE FUNCTION hr.check_order_status();
CREATE TRIGGER trg_15_new_order BEFORE INSERT ON hr.separations
  FOR EACH ROW EXECUTE FUNCTION hr.check_new_order();
CREATE TRIGGER trg_20_separation_rules BEFORE INSERT OR UPDATE ON hr.separations
  FOR EACH ROW EXECUTE FUNCTION hr.check_separation_rules();
CREATE TRIGGER trg_40_separation_effects AFTER UPDATE ON hr.separations
  FOR EACH ROW WHEN (OLD.status = 'draft' AND NEW.status = 'issued')
  EXECUTE FUNCTION hr.separation_effects();

-- =====================================================================================
-- F. Last office after separation
-- =====================================================================================

-- As in 006, plus: when no posting is valid on p_as_of and the status valid on p_as_of
-- is of kind 'separated', office, department, designation and post come from the
-- employee's last posting.
CREATE OR REPLACE FUNCTION hr.refresh_employee_current(p_as_of date DEFAULT current_date,
                                                       p_employee_id uuid DEFAULT NULL) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_rows int;
BEGIN
  WITH src AS (
    SELECT e.id,
           CASE WHEN p.id IS NULL AND st.status_kind = 'separated' THEN lp.office_id      ELSE p.office_id      END AS office_id,
           CASE WHEN p.id IS NULL AND st.status_kind = 'separated' THEN lp.department_id  ELSE p.department_id  END AS department_id,
           CASE WHEN p.id IS NULL AND st.status_kind = 'separated' THEN lp.designation_id ELSE p.designation_id END AS designation_id,
           CASE WHEN p.id IS NULL AND st.status_kind = 'separated' THEN lp.post_id        ELSE p.post_id        END AS post_id,
           s.status_id,
           c.class_id
      FROM hr.employees e
      LEFT JOIN hr.employee_postings p
             ON p.employee_id = e.id
            AND p.effective_from <= p_as_of
            AND (p.effective_to IS NULL OR p_as_of < p.effective_to)
      LEFT JOIN hr.employee_status_history s
             ON s.employee_id = e.id
            AND s.effective_from <= p_as_of
            AND (s.effective_to IS NULL OR p_as_of < s.effective_to)
      LEFT JOIN hr.employment_statuses st ON st.id = s.status_id
      LEFT JOIN hr.employee_class_history c
             ON c.employee_id = e.id
            AND c.effective_from <= p_as_of
            AND (c.effective_to IS NULL OR p_as_of < c.effective_to)
      LEFT JOIN LATERAL (
             SELECT lp1.office_id, lp1.department_id, lp1.designation_id, lp1.post_id
               FROM hr.employee_postings lp1
              WHERE lp1.employee_id = e.id
              ORDER BY lp1.effective_from DESC
              LIMIT 1) lp ON true
     WHERE p_employee_id IS NULL OR e.id = p_employee_id
  )
  UPDATE hr.employees e
     SET current_office_id      = src.office_id,
         current_department_id  = src.department_id,
         current_designation_id = src.designation_id,
         current_post_id        = src.post_id,
         current_status_id      = src.status_id,
         current_class_id       = src.class_id
    FROM src
   WHERE e.id = src.id
     AND (e.current_office_id      IS DISTINCT FROM src.office_id
       OR e.current_department_id  IS DISTINCT FROM src.department_id
       OR e.current_designation_id IS DISTINCT FROM src.designation_id
       OR e.current_post_id        IS DISTINCT FROM src.post_id
       OR e.current_status_id      IS DISTINCT FROM src.status_id
       OR e.current_class_id       IS DISTINCT FROM src.class_id);
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  RETURN v_rows;
END
$$;

-- =====================================================================================
-- G. PRL and retirement job
-- =====================================================================================

-- Status is read from the history row valid on p_as_of, so a second run for the same
-- date finds nothing to do. Checks edit on service_events first.
CREATE FUNCTION hr.apply_prl_and_retirement(p_as_of date DEFAULT current_date)
RETURNS TABLE (employee_id uuid, action text)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system uuid;
  v_sep    uuid;
  r        record;
BEGIN
  IF NOT hr.has_permission('service_events', 'edit') THEN
    RAISE EXCEPTION 'apply_prl_and_retirement needs edit permission on service_events'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT u.id INTO v_system FROM hr.app_users u WHERE u.username = 'superadmin';
  IF v_system IS NULL THEN
    RAISE EXCEPTION 'System user superadmin not found'
      USING ERRCODE = 'no_data_found';
  END IF;

  -- PRL: active or suspended on p_as_of and PRL start reached.
  FOR r IN
    SELECT e.id AS emp_id, e.prl_start_date
      FROM hr.employees e
      JOIN hr.employee_status_history sh
        ON sh.employee_id = e.id
       AND sh.effective_from <= p_as_of
       AND (sh.effective_to IS NULL OR p_as_of < sh.effective_to)
      JOIN hr.employment_statuses st ON st.id = sh.status_id
     WHERE st.status_kind IN ('active', 'suspended')
       AND e.prl_start_date <= p_as_of
     ORDER BY e.id
  LOOP
    PERFORM hr.close_status_and_insert(r.emp_id, 'prl', r.prl_start_date, NULL,
                                       'system: PRL/retirement job');
    PERFORM hr.refresh_employee_current(current_date, r.emp_id);
    employee_id := r.emp_id;
    action      := 'prl';
    RETURN NEXT;
  END LOOP;

  -- Retirement: on PRL on p_as_of and the retirement date has passed.
  FOR r IN
    SELECT e.id AS emp_id, e.retirement_date
      FROM hr.employees e
      JOIN hr.employee_status_history sh
        ON sh.employee_id = e.id
       AND sh.effective_from <= p_as_of
       AND (sh.effective_to IS NULL OR p_as_of < sh.effective_to)
      JOIN hr.employment_statuses st ON st.id = sh.status_id
     WHERE st.status_kind = 'prl'
       AND e.retirement_date < p_as_of
     ORDER BY e.id
  LOOP
    INSERT INTO hr.separations (order_date, employee_id, separation_kind, effective_date,
                                reason, created_by, comments)
    VALUES (p_as_of, r.emp_id, 'retired', r.retirement_date + 1,
            'Retirement on completion of PRL', v_system, 'system: PRL/retirement job')
    RETURNING id INTO v_sep;
    UPDATE hr.separations SET status = 'issued' WHERE id = v_sep;
    employee_id := r.emp_id;
    action      := 'retired';
    RETURN NEXT;
  END LOOP;
END
$$;

-- =====================================================================================
-- H. Legacy service book entries (resource service_events)
-- =====================================================================================

CREATE TABLE hr.service_book_legacy (
  id                 uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id        uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  event_date         DATE        NOT NULL,
  particulars        TEXT        NOT NULL,
  office_text        TEXT        NULL,
  post_text          TEXT        NULL,
  designation_text   TEXT        NULL,
  appointment_nature TEXT        NULL
                       CHECK (appointment_nature IN ('substantive', 'officiating',
                                                     'current_charge', 'additional_charge')),
  pay_text           TEXT        NULL,
  order_no           TEXT        NULL,
  remarks            TEXT        NULL,
  source_page        TEXT        NULL,             -- paper book page reference
  created_at         timestamptz NOT NULL DEFAULT now(),
  updated_at         timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX service_book_legacy_employee_id_idx ON hr.service_book_legacy (employee_id);
SELECT hr.attach_standard_triggers('hr.service_book_legacy');

-- A legacy entry must be dated before the employee's first posting (allowed when the
-- employee has no posting yet).
CREATE FUNCTION hr.check_legacy_entry() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_first date;
BEGIN
  SELECT min(p.effective_from) INTO v_first
    FROM hr.employee_postings p WHERE p.employee_id = NEW.employee_id;
  IF v_first IS NOT NULL AND NEW.event_date >= v_first THEN
    RAISE EXCEPTION 'A legacy entry must be dated before the first posting (%); got %', v_first, NEW.event_date
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_legacy_rules BEFORE INSERT OR UPDATE ON hr.service_book_legacy
  FOR EACH ROW EXECUTE FUNCTION hr.check_legacy_entry();

-- =====================================================================================
-- I. Service book (derived; RLS applies through security_invoker)
-- =====================================================================================

CREATE VIEW hr.v_service_book WITH (security_invoker = true) AS
-- Legacy entries from the paper book
SELECT l.employee_id,
       l.event_date,
       'legacy'::text            AS event_kind,
       l.particulars,
       l.office_text             AS office_name,
       l.post_text               AS post_name,
       l.designation_text        AS designation_name,
       l.appointment_nature,
       l.order_no,
       l.remarks,
       0                         AS sort_key
  FROM hr.service_book_legacy l
UNION ALL
-- Postings: charge by nature, otherwise by source
SELECT p.employee_id,
       p.effective_from,
       CASE WHEN p.appointment_nature IN ('current_charge', 'additional_charge') THEN 'charge'
            WHEN p.source = 'appointment' THEN 'appointment'
            WHEN p.source = 'transfer'    THEN 'transfer'
            WHEN p.source = 'promotion'   THEN 'promotion'
            ELSE 'posting_correction' END,
       CASE WHEN p.appointment_nature IN ('current_charge', 'additional_charge')
                 THEN 'Given ' || replace(p.appointment_nature, '_', ' ') || ' of '
                      || coalesce(cp.name_en, 'a post') || ' at ' || o.name_en
            WHEN p.source = 'appointment'
                 THEN 'Appointed as ' || d.name_en || ' (' || po.name_en || ') at ' || o.name_en
            WHEN p.source = 'transfer'
                 THEN 'Transferred to ' || o.name_en || ' as ' || po.name_en
            WHEN p.source = 'promotion'
                 THEN 'Promoted to ' || d.name_en || ' at ' || o.name_en
            ELSE 'Posting corrected: ' || po.name_en || ' at ' || o.name_en END,
       o.name_en,
       po.name_en,
       d.name_en,
       p.appointment_nature,
       p.order_no,
       NULL::text,
       CASE WHEN p.appointment_nature IN ('current_charge', 'additional_charge') THEN 25
            WHEN p.source = 'appointment' THEN 10
            ELSE 20 END
  FROM hr.employee_postings p
  JOIN hr.offices      o  ON o.id  = p.office_id
  JOIN hr.posts        po ON po.id = p.post_id
  JOIN hr.designations d  ON d.id  = p.designation_id
  LEFT JOIN hr.posts   cp ON cp.id = p.charge_of_post_id
UNION ALL
-- Suspensions (issued, including later revoked)
SELECT s.employee_id, s.effective_from, 'suspension',
       'Suspended: ' || s.reason,
       NULL, NULL, NULL, NULL, s.order_no, NULL, 40
  FROM hr.suspensions s
 WHERE s.status IN ('issued', 'revoked')
UNION ALL
-- Suspension revocations
SELECT s.employee_id, s.revoked_on, 'suspension_revoked',
       'Suspension revoked: ' || CASE s.revoke_outcome
                                   WHEN 'reinstated'          THEN 'reinstated'
                                   WHEN 'reinstated_full_pay' THEN 'reinstated with full pay'
                                   ELSE 'separated' END,
       NULL, NULL, NULL, NULL, s.revoke_order_no, NULL, 70
  FROM hr.suspensions s
 WHERE s.status = 'revoked'
UNION ALL
-- Charge sheets (issued and later)
SELECT c.employee_id, c.order_date, 'charge_sheet',
       'Charge sheet issued (' || replace(c.source, '_', ' ') || ')',
       NULL, NULL, NULL, NULL, c.order_no, NULL, 30
  FROM hr.charge_sheets c
 WHERE c.status IN ('issued', 'reply_received', 'under_inquiry', 'decided')
UNION ALL
-- Charge sheet decisions
SELECT c.employee_id, c.decision_on, 'charge_sheet_decision',
       'Charge sheet decided: ' || c.decision,
       NULL, NULL, NULL, NULL, c.decision_order_no, NULL, 50
  FROM hr.charge_sheets c
 WHERE c.status = 'decided'
UNION ALL
-- Punishments (issued)
SELECT pu.employee_id, pu.effective_from, 'punishment',
       'Punishment: ' || replace(pu.punishment_kind, '_', ' ')
         || CASE WHEN pu.increments_withheld IS NOT NULL
                 THEN ' (' || pu.increments_withheld || ' increments)' ELSE '' END,
       NULL, NULL, NULL, NULL, pu.order_no, pu.details, 60
  FROM hr.punishments pu
 WHERE pu.status = 'issued'
UNION ALL
-- PRL status rows
SELECT sh.employee_id, sh.effective_from, 'prl',
       'Went on post-retirement leave',
       NULL, NULL, NULL, NULL, sh.order_no, NULL, 80
  FROM hr.employee_status_history sh
  JOIN hr.employment_statuses st ON st.id = sh.status_id
 WHERE st.status_kind = 'prl'
UNION ALL
-- Separations (issued)
SELECT sp.employee_id, sp.effective_date, 'separation',
       CASE sp.separation_kind
         WHEN 'resigned'         THEN 'Resigned'
         WHEN 'retired'          THEN 'Retired'
         WHEN 'self_retired'     THEN 'Retired voluntarily'
         WHEN 'terminated'       THEN 'Terminated'
         WHEN 'force_terminated' THEN 'Force terminated'
         WHEN 'dismissed'        THEN 'Dismissed'
         WHEN 'removed'          THEN 'Removed from service'
         ELSE 'Died' END,
       NULL, NULL, NULL, NULL, sp.order_no, sp.reason, 90
  FROM hr.separations sp
 WHERE sp.status = 'issued';

-- One employee's service book in order.
CREATE FUNCTION hr.service_book(p_employee_id uuid) RETURNS SETOF hr.v_service_book
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
  SELECT v.*
    FROM hr.v_service_book v
   WHERE v.employee_id = p_employee_id
   ORDER BY v.event_date, v.sort_key
$$;

-- =====================================================================================
-- Row-level security
-- =====================================================================================

ALTER TABLE hr.charge_sheets       ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.charge_sheets       FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.punishments         ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.punishments         FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.suspensions         ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.suspensions         FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.separations         ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.separations         FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.service_book_legacy ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.service_book_legacy FORCE ROW LEVEL SECURITY;

CREATE POLICY owner_all ON hr.charge_sheets       FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.punishments         FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.suspensions         FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.separations         FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.service_book_legacy FOR ALL TO rakub_owner USING (true) WITH CHECK (true);

-- Disciplinary tables: the employee in view AND view on disciplinary_cases to read.
CREATE POLICY charge_sheets_select ON hr.charge_sheets FOR SELECT TO rakub_app, rakub_report
  USING (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('disciplinary_cases', 'view')));
CREATE POLICY charge_sheets_insert ON hr.charge_sheets FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('disciplinary_cases', 'create')));
CREATE POLICY charge_sheets_update ON hr.charge_sheets FOR UPDATE TO rakub_app, rakub_report
  USING      (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('disciplinary_cases', 'edit')))
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('disciplinary_cases', 'edit')));

CREATE POLICY punishments_select ON hr.punishments FOR SELECT TO rakub_app, rakub_report
  USING (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('disciplinary_cases', 'view')));
CREATE POLICY punishments_insert ON hr.punishments FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('disciplinary_cases', 'create')));
CREATE POLICY punishments_update ON hr.punishments FOR UPDATE TO rakub_app, rakub_report
  USING      (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('disciplinary_cases', 'edit')))
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('disciplinary_cases', 'edit')));

CREATE POLICY suspensions_select ON hr.suspensions FOR SELECT TO rakub_app, rakub_report
  USING (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('disciplinary_cases', 'view')));
CREATE POLICY suspensions_insert ON hr.suspensions FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('disciplinary_cases', 'create')));
CREATE POLICY suspensions_update ON hr.suspensions FOR UPDATE TO rakub_app, rakub_report
  USING      (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('disciplinary_cases', 'edit')))
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('disciplinary_cases', 'edit')));

-- Separations and legacy entries: resource service_events.
CREATE POLICY separations_select ON hr.separations FOR SELECT TO rakub_app, rakub_report
  USING (hr.can_see_employee(employee_id));
CREATE POLICY separations_insert ON hr.separations FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('service_events', 'create')));
CREATE POLICY separations_update ON hr.separations FOR UPDATE TO rakub_app, rakub_report
  USING      (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('service_events', 'edit')))
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('service_events', 'edit')));

CREATE POLICY service_book_legacy_select ON hr.service_book_legacy FOR SELECT TO rakub_app, rakub_report
  USING (hr.can_see_employee(employee_id));
CREATE POLICY service_book_legacy_insert ON hr.service_book_legacy FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('service_events', 'create')));
CREATE POLICY service_book_legacy_update ON hr.service_book_legacy FOR UPDATE TO rakub_app, rakub_report
  USING      (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('service_events', 'edit')))
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('service_events', 'edit')));

-- =====================================================================================
-- Grants
-- =====================================================================================

-- Default privileges gave rakub_app INSERT and UPDATE on the view too; it is read-only.
REVOKE INSERT, UPDATE ON hr.v_service_book FROM rakub_app;
GRANT SELECT ON hr.v_service_book TO rakub_app, rakub_report;

GRANT EXECUTE ON FUNCTION hr.service_book(uuid)             TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.apply_prl_and_retirement(date) TO rakub_app;
-- hr.has_open_order, hr.assert_can_edit_employee, hr.close_status_and_insert,
-- hr.check_punished_has_punishment and the trigger functions: no grants.

SELECT hr.assert_rls_conventions();

COMMIT;
