-- 021_discipline_audit.sql  (spec 17 - Complaints, audit observations and disciplinary
-- registers (M15, M24); numbered 021 because 017 is 017_medical_rewards and 018-020
-- were built first)
-- Run as rakub_owner (via db/tools/migrate.ps1).
-- Audits and the observations or complaints raised from them, classified by the ICC
-- three-part rule; listed persons and liabilities; responses at four levels; show
-- causes with reply and decision; Part 1 cases turned into charge sheets; the audit and
-- disciplinary registers.
-- Number sequences audit_no and show_cause_no: db/seed/017_audit.sql.
--
-- Actors are recognised by identity:
--   own    - the employee linked to the current user (hr.current_employee_id());
--   system - current_user = rakub_owner, i.e. inside the SECURITY DEFINER functions of
--            this migration (and seed scripts); it alone takes the automatic steps
--            (show_cause_issued, reply_received, charge_sheet_proposed); business rules
--            still apply to it, permission and different-user checks do not.
-- Who may take each step (resource audit_observations unless stated):
--   audits         - create to add; edit to change or close;
--   observations   - create to add; edit to change while not final, to close a part_3
--                    with no objection and to settle; approve (not the creator) to
--                    classify and to send a part_1 case to HRD; approve to reclassify
--                    part_2 -> part_1 and to drop;
--   persons        - create or edit to add; edit to change;
--   responses      - view and the observation visible; 'branch' level also needs the
--                    concerned office in scope;
--   show causes    - create to add; approve (not the creator) to issue; the addressed
--                    employee, a user whose scope covers the addressed office, or edit to
--                    record the reply; approve to decide; edit or the creator to cancel;
--   charge sheets  - disciplinary_cases create to propose one from an observation.
--
-- Additions beyond spec 17's column lists (approved with the plan):
--   * hr.audit_observations.sent_to_hrd_on DATE, set when a part_1 case is sent to HRD
--     (the Part 1 register of G shows the sent-to-HRD date);
--   * settled_on is also set (default today) when an observation is closed with no
--     objection or dropped, so the Bangladesh Bank report has one settled date;
--   * hr.v_retired_liabilities has the 'source' column and the loan rows that spec 20 F
--     asked for (020 could not add them before this view existed).
--
-- Checks that must read rows the caller may not see (open observations of an audit,
-- linked charge sheets, the latest show cause decision) use SECURITY DEFINER helpers
-- that return only counts, a part, a status or a decision.
--
-- RLS recursion: policies call hr.has_permission, hr.can_see_office (SECURITY DEFINER)
-- and hr.can_see_employee / hr.current_employee_id (read employees, app_users). The
-- person and response policies read hr.audit_observations, whose policies read neither.

BEGIN;

-- =====================================================================================
-- A. Audits
-- =====================================================================================

CREATE TABLE hr.audits (
  id                 uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  audit_no           TEXT        NOT NULL UNIQUE,
  audit_kind         TEXT        NOT NULL
                       CHECK (audit_kind IN ('internal', 'special', 'bangladesh_bank', 'commercial',
                                             'icc_inspection', 'other')),
  audited_office_id  uuid        NOT NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  auditor_office_id  uuid        NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  auditor_text       TEXT        NULL,
  period_from        DATE        NOT NULL,
  period_to          DATE        NOT NULL,
  report_received_on DATE        NOT NULL,
  fiscal_year        SMALLINT    NOT NULL,
  report_document_id uuid        NULL REFERENCES hr.documents (id) ON DELETE RESTRICT,
  status             TEXT        NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'closed')),
  remarks            TEXT        NULL,
  created_at         timestamptz NOT NULL DEFAULT now(),
  updated_at         timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT audits_period_ck  CHECK (period_to >= period_from),
  CONSTRAINT audits_auditor_ck CHECK (auditor_office_id IS NOT NULL OR nullif(btrim(auditor_text), '') IS NOT NULL)
);
CREATE INDEX audits_audited_office_id_idx  ON hr.audits (audited_office_id, report_received_on);
CREATE INDEX audits_auditor_office_id_idx  ON hr.audits (auditor_office_id);
CREATE INDEX audits_report_document_id_idx ON hr.audits (report_document_id);
CREATE INDEX audits_kind_received_idx      ON hr.audits (audit_kind, report_received_on);
SELECT hr.attach_standard_triggers('hr.audits');

-- =====================================================================================
-- B. Observations and complaints
-- =====================================================================================

CREATE TABLE hr.audit_observations (
  id                         uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  audit_id                   uuid        NULL REFERENCES hr.audits (id) ON DELETE RESTRICT,
  source_kind                TEXT        NOT NULL CHECK (source_kind IN ('audit_para', 'complaint')),
  para_no                    TEXT        NULL,
  raised_by_kind             TEXT        NOT NULL
                               CHECK (raised_by_kind IN ('hrd', 'icc', 'mvc', 'lad_1', 'gm_office',
                                                         'div_audit_office', 'zm_office', 'za_office',
                                                         'branch', 'other')),
  raised_by_office_id        uuid        NOT NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  concerned_office_id        uuid        NOT NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  department_text            TEXT        NULL,
  title                      TEXT        NOT NULL,
  description                TEXT        NOT NULL,
  irregularity_amount_poisha BIGINT      NULL CHECK (irregularity_amount_poisha >= 0),
  icc_part                   TEXT        NULL CHECK (icc_part IN ('part_1', 'part_2', 'part_3')),
  classified_by              uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  classified_at              timestamptz NULL,
  reclassify_reason          TEXT        NULL,
  compliance_date            DATE        NULL,
  bilateral_meeting_on       DATE        NULL,
  trilateral_meeting_on      DATE        NULL,
  status                     TEXT        NOT NULL DEFAULT 'open'
                               CHECK (status IN ('open', 'classified', 'show_cause_issued', 'reply_received',
                                                 'charge_sheet_proposed', 'sent_to_hrd', 'settled',
                                                 'closed_no_objection', 'dropped')),
  sent_to_hrd_on             DATE        NULL,
  settled_on                 DATE        NULL,
  settlement_note            TEXT        NULL,
  created_by                 uuid        NOT NULL DEFAULT hr.current_user_id()
                               REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  currency_code              CHAR(3)     NOT NULL DEFAULT 'BDT',
  created_at                 timestamptz NOT NULL DEFAULT now(),
  updated_at                 timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT audit_observations_para_ck
    CHECK (source_kind <> 'audit_para' OR (audit_id IS NOT NULL AND nullif(btrim(para_no), '') IS NOT NULL)),
  CONSTRAINT audit_observations_complaint_ck
    CHECK (source_kind <> 'complaint' OR audit_id IS NULL),
  CONSTRAINT audit_observations_settled_ck
    CHECK (status <> 'settled' OR (settled_on IS NOT NULL AND nullif(btrim(settlement_note), '') IS NOT NULL)),
  CONSTRAINT audit_observations_dropped_ck
    CHECK (status <> 'dropped' OR nullif(btrim(settlement_note), '') IS NOT NULL),
  CONSTRAINT audit_observations_classified_ck
    CHECK (status = 'open' OR icc_part IS NOT NULL OR status = 'dropped')
);
-- Also serves the audit_id foreign key.
CREATE UNIQUE INDEX audit_observations_audit_para_uq ON hr.audit_observations (audit_id, para_no)
  WHERE audit_id IS NOT NULL;
CREATE INDEX audit_observations_raised_by_office_id_idx ON hr.audit_observations (raised_by_office_id);
CREATE INDEX audit_observations_concerned_office_id_idx ON hr.audit_observations (concerned_office_id);
CREATE INDEX audit_observations_classified_by_idx       ON hr.audit_observations (classified_by);
CREATE INDEX audit_observations_created_by_idx          ON hr.audit_observations (created_by);
CREATE INDEX audit_observations_status_idx              ON hr.audit_observations (status);
SELECT hr.attach_standard_triggers('hr.audit_observations');

-- =====================================================================================
-- C. Listed persons and liabilities
-- =====================================================================================

CREATE TABLE hr.observation_persons (
  id                         uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  observation_id             uuid        NOT NULL REFERENCES hr.audit_observations (id) ON DELETE RESTRICT,
  employee_id                uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  person_role                TEXT        NOT NULL CHECK (person_role IN ('responsible', 'concerned', 'witness')),
  liability_amount_poisha    BIGINT      NULL CHECK (liability_amount_poisha > 0),
  liability_recovered_poisha BIGINT      NOT NULL DEFAULT 0 CHECK (liability_recovered_poisha >= 0),
  remarks                    TEXT        NULL,
  currency_code              CHAR(3)     NOT NULL DEFAULT 'BDT',
  created_at                 timestamptz NOT NULL DEFAULT now(),
  updated_at                 timestamptz NOT NULL DEFAULT now(),
  -- Also serves the observation_id foreign key.
  CONSTRAINT observation_persons_observation_employee_uq UNIQUE (observation_id, employee_id),
  CONSTRAINT observation_persons_recovered_ck
    CHECK (liability_recovered_poisha <= coalesce(liability_amount_poisha, 0))
);
CREATE INDEX observation_persons_employee_id_idx ON hr.observation_persons (employee_id);
SELECT hr.attach_standard_triggers('hr.observation_persons');

-- =====================================================================================
-- D. Responses (rows never change: no updated_at, no update policy)
-- =====================================================================================

CREATE TABLE hr.observation_responses (
  id             uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  observation_id uuid        NOT NULL REFERENCES hr.audit_observations (id) ON DELETE RESTRICT,
  response_level TEXT        NOT NULL
                   CHECK (response_level IN ('branch', 'controlling_authority', 'division', 'head_office')),
  response_text  TEXT        NOT NULL,
  responded_on   DATE        NOT NULL,
  responded_by   uuid        NOT NULL DEFAULT hr.current_user_id()
                   REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  created_at     timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX observation_responses_observation_idx   ON hr.observation_responses (observation_id, response_level, responded_on);
CREATE INDEX observation_responses_responded_by_idx  ON hr.observation_responses (responded_by);
SELECT hr.attach_standard_triggers('hr.observation_responses');

-- =====================================================================================
-- E. Show causes
-- =====================================================================================

CREATE TABLE hr.show_causes (
  id                uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  show_cause_no     TEXT        NOT NULL UNIQUE,
  observation_id    uuid        NULL REFERENCES hr.audit_observations (id) ON DELETE RESTRICT,
  to_employee_id    uuid        NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  to_office_id      uuid        NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  subject           TEXT        NOT NULL,
  details           TEXT        NOT NULL,
  issue_date        DATE        NULL,
  reply_due_date    DATE        NULL,
  reply_text        TEXT        NULL,
  reply_received_on DATE        NULL,
  decision          TEXT        NULL CHECK (decision IN ('satisfactory', 'not_satisfactory')),
  decision_note     TEXT        NULL,
  decided_by        uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  status            TEXT        NOT NULL DEFAULT 'draft'
                      CHECK (status IN ('draft', 'issued', 'replied', 'decided', 'cancelled')),
  created_by        uuid        NOT NULL DEFAULT hr.current_user_id()
                      REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  issued_by         uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  issued_at         timestamptz NULL,
  created_at        timestamptz NOT NULL DEFAULT now(),
  updated_at        timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT show_causes_one_addressee_ck CHECK (num_nonnulls(to_employee_id, to_office_id) = 1)
);
CREATE INDEX show_causes_observation_id_idx ON hr.show_causes (observation_id);
CREATE INDEX show_causes_to_employee_id_idx ON hr.show_causes (to_employee_id);
CREATE INDEX show_causes_to_office_id_idx   ON hr.show_causes (to_office_id);
CREATE INDEX show_causes_decided_by_idx     ON hr.show_causes (decided_by);
CREATE INDEX show_causes_created_by_idx     ON hr.show_causes (created_by);
CREATE INDEX show_causes_issued_by_idx      ON hr.show_causes (issued_by);
SELECT hr.attach_standard_triggers('hr.show_causes');

-- =====================================================================================
-- F. Link from charge sheets
-- =====================================================================================

ALTER TABLE hr.charge_sheets
  ADD COLUMN observation_id uuid NULL REFERENCES hr.audit_observations (id) ON DELETE RESTRICT;
CREATE INDEX charge_sheets_observation_id_idx ON hr.charge_sheets (observation_id);

-- =====================================================================================
-- Helpers for the triggers (SECURITY DEFINER; they return only counts, a part, a
-- status or a decision; EXECUTE to rakub_app because the triggers run as the caller)
-- =====================================================================================

-- Observations of an audit that are not in a final status.
CREATE FUNCTION hr.audit_unfinished_observations(p_audit_id uuid) RETURNS integer
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  SELECT count(*)::integer
    FROM hr.audit_observations o
   WHERE o.audit_id = p_audit_id
     AND o.status NOT IN ('settled', 'closed_no_objection', 'dropped')
$$;

-- Part, status, linked charge sheets (not cancelled), linked charge sheets still open
-- (neither decided nor cancelled) and the decision of the latest decided show cause.
CREATE FUNCTION hr.observation_link_state(p_observation_id uuid,
                                          OUT icc_part text, OUT status text,
                                          OUT charge_sheets integer, OUT open_charge_sheets integer,
                                          OUT latest_decision text)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  SELECT o.icc_part,
         o.status,
         (SELECT count(*)::integer FROM hr.charge_sheets c
           WHERE c.observation_id = o.id AND c.status <> 'cancelled'),
         (SELECT count(*)::integer FROM hr.charge_sheets c
           WHERE c.observation_id = o.id AND c.status NOT IN ('decided', 'cancelled')),
         (SELECT s.decision FROM hr.show_causes s
           WHERE s.observation_id = o.id AND s.status = 'decided'
           ORDER BY s.issued_at DESC NULLS LAST, s.created_at DESC
           LIMIT 1)
    FROM hr.audit_observations o
   WHERE o.id = p_observation_id
$$;

-- =====================================================================================
-- Triggers
-- =====================================================================================

-- Audits. Insert: open; create on audit_observations; audit_no from the sequence when
-- empty; fiscal_year from report_received_on. A closed audit never changes; closing
-- needs every observation in a final status.
CREATE FUNCTION hr.check_audit() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system boolean := current_user = 'rakub_owner';
  v_open   integer;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'open' THEN
      RAISE EXCEPTION 'A new audit must start as open'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system AND NOT hr.has_permission('audit_observations', 'create') THEN
      RAISE EXCEPTION 'Recording an audit needs create on audit_observations'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF nullif(btrim(NEW.audit_no), '') IS NULL THEN
      NEW.audit_no := hr.next_number('audit_no');
    END IF;
  ELSE
    IF OLD.status = 'closed' THEN
      RAISE EXCEPTION 'Audit % is closed; it can no longer change', OLD.audit_no
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system AND NOT hr.has_permission('audit_observations', 'edit') THEN
      RAISE EXCEPTION 'Changing or closing an audit needs edit on audit_observations'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF NEW.status = 'closed' THEN
      v_open := hr.audit_unfinished_observations(OLD.id);
      IF v_open > 0 THEN
        RAISE EXCEPTION 'Audit % has % open observation(s); every observation must be settled, closed or dropped first',
          OLD.audit_no, v_open
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
  END IF;
  NEW.fiscal_year := hr.fiscal_year_of(NEW.report_received_on);
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_audit BEFORE INSERT OR UPDATE ON hr.audits
  FOR EACH ROW EXECUTE FUNCTION hr.check_audit();

-- Observations: see the header for who may take each step and spec 17 B for the steps.
CREATE FUNCTION hr.check_audit_observation() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system  boolean := current_user = 'rakub_owner';
  v_me      uuid    := hr.current_user_id();
  v_move    text;
  v_part    text;
  v_allowed text[];
  v_link    record;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'open' OR NEW.icc_part IS NOT NULL OR NEW.classified_by IS NOT NULL
       OR NEW.classified_at IS NOT NULL OR NEW.reclassify_reason IS NOT NULL
       OR NEW.sent_to_hrd_on IS NOT NULL OR NEW.settled_on IS NOT NULL OR NEW.settlement_note IS NOT NULL THEN
      RAISE EXCEPTION 'A new observation must start as open, unclassified and unsettled'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system THEN
      IF NEW.created_by IS DISTINCT FROM v_me THEN
        RAISE EXCEPTION 'created_by must be the current user'
          USING ERRCODE = 'check_violation';
      END IF;
      IF NOT hr.has_permission('audit_observations', 'create') THEN
        RAISE EXCEPTION 'Recording an observation needs create on audit_observations'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
    END IF;
    RETURN NEW;
  END IF;

  -- Update ------------------------------------------------------------------------------
  IF OLD.status IN ('settled', 'closed_no_objection', 'dropped') THEN
    RAISE EXCEPTION 'Observation % is %; it can no longer change', OLD.id, OLD.status
      USING ERRCODE = 'check_violation';
  END IF;
  IF NEW.created_by IS DISTINCT FROM OLD.created_by THEN
    RAISE EXCEPTION 'created_by of an observation cannot change'
      USING ERRCODE = 'check_violation';
  END IF;
  IF NEW.classified_by IS DISTINCT FROM OLD.classified_by OR NEW.classified_at IS DISTINCT FROM OLD.classified_at THEN
    IF NOT (OLD.status = 'open' AND NEW.status = 'classified') THEN
      RAISE EXCEPTION 'classified_by and classified_at are set only by classifying'
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  -- Reclassification part_2 -> part_1 (status back to classified).
  IF OLD.icc_part = 'part_2' AND NEW.icc_part = 'part_1' THEN
    IF OLD.status NOT IN ('show_cause_issued', 'reply_received') OR NEW.status <> 'classified' THEN
      RAISE EXCEPTION 'Reclassification to part_1 is possible only from show_cause_issued or reply_received, back to classified'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system AND NOT hr.has_permission('audit_observations', 'approve') THEN
      RAISE EXCEPTION 'Reclassifying an observation needs approve on audit_observations'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF nullif(btrim(NEW.reclassify_reason), '') IS NULL OR NEW.reclassify_reason IS NOT DISTINCT FROM OLD.reclassify_reason THEN
      RAISE EXCEPTION 'Reclassification to part_1 needs a (new) reclassify_reason'
        USING ERRCODE = 'check_violation';
    END IF;
    SELECT * INTO v_link FROM hr.observation_link_state(OLD.id);
    IF v_link.latest_decision IS DISTINCT FROM 'not_satisfactory' THEN
      RAISE EXCEPTION 'Reclassification to part_1 needs the latest show cause decision to be not_satisfactory (it is %)',
        coalesce(v_link.latest_decision, 'not decided')
        USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
  END IF;

  IF NEW.icc_part IS DISTINCT FROM OLD.icc_part AND NOT (OLD.status = 'open' AND NEW.status = 'classified') THEN
    RAISE EXCEPTION 'icc_part changes only by classifying (open -> classified) or by reclassifying part_2 to part_1'
      USING ERRCODE = 'check_violation';
  END IF;
  IF NEW.reclassify_reason IS DISTINCT FROM OLD.reclassify_reason THEN
    RAISE EXCEPTION 'reclassify_reason is set only by reclassifying'
      USING ERRCODE = 'check_violation';
  END IF;

  -- No status change: details only.
  IF NEW.status = OLD.status THEN
    IF NEW.settled_on IS DISTINCT FROM OLD.settled_on OR NEW.settlement_note IS DISTINCT FROM OLD.settlement_note
       OR NEW.sent_to_hrd_on IS DISTINCT FROM OLD.sent_to_hrd_on THEN
      RAISE EXCEPTION 'Settlement data and sent_to_hrd_on are set only by their steps'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system AND NOT hr.has_permission('audit_observations', 'edit') THEN
      RAISE EXCEPTION 'Changing an observation needs edit on audit_observations'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    RETURN NEW;
  END IF;

  v_move := OLD.status || '>' || NEW.status;
  IF NEW.sent_to_hrd_on IS DISTINCT FROM OLD.sent_to_hrd_on AND v_move <> 'charge_sheet_proposed>sent_to_hrd' THEN
    RAISE EXCEPTION 'sent_to_hrd_on is set only by sending to HRD'
      USING ERRCODE = 'check_violation';
  END IF;

  -- Classification.
  IF v_move = 'open>classified' THEN
    IF NEW.icc_part IS NULL THEN
      RAISE EXCEPTION 'Classifying an observation needs icc_part'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system THEN
      IF NOT hr.has_permission('audit_observations', 'approve') THEN
        RAISE EXCEPTION 'Classifying an observation needs approve on audit_observations'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      IF v_me IS NOT DISTINCT FROM OLD.created_by THEN
        RAISE EXCEPTION 'The creator cannot classify their own observation (%)', OLD.id
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
    NEW.classified_by := v_me;
    NEW.classified_at := now();
    RETURN NEW;
  END IF;

  -- Dropping: from any non-final status.
  IF NEW.status = 'dropped' THEN
    IF NOT v_system AND NOT hr.has_permission('audit_observations', 'approve') THEN
      RAISE EXCEPTION 'Dropping an observation needs approve on audit_observations'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    NEW.settled_on := coalesce(NEW.settled_on, current_date);
    RETURN NEW;
  END IF;

  -- Steps by part.
  v_part := OLD.icc_part;
  v_allowed := CASE v_part
    WHEN 'part_3' THEN ARRAY['classified>closed_no_objection']
    WHEN 'part_2' THEN ARRAY['classified>show_cause_issued', 'show_cause_issued>reply_received',
                             'show_cause_issued>settled', 'reply_received>settled']
    WHEN 'part_1' THEN ARRAY['classified>charge_sheet_proposed', 'charge_sheet_proposed>sent_to_hrd',
                             'sent_to_hrd>settled']
    ELSE ARRAY[]::text[]
  END;
  IF NOT (v_move = ANY (v_allowed)) THEN
    RAISE EXCEPTION 'A % observation cannot go from % to %', coalesce(v_part, 'unclassified'), OLD.status, NEW.status
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.status IN ('show_cause_issued', 'reply_received', 'charge_sheet_proposed') THEN
    IF NOT v_system THEN
      RAISE EXCEPTION 'Status % is set automatically (by the show cause or the charge sheet proposal), not directly', NEW.status
        USING ERRCODE = 'check_violation';
    END IF;

  ELSIF NEW.status = 'closed_no_objection' THEN
    IF NOT v_system AND NOT (hr.has_permission('audit_observations', 'edit')
                             OR hr.has_permission('audit_observations', 'approve')) THEN
      RAISE EXCEPTION 'Closing an observation needs edit on audit_observations'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    NEW.settled_on := coalesce(NEW.settled_on, current_date);

  ELSIF NEW.status = 'sent_to_hrd' THEN
    IF NOT v_system THEN
      IF NOT hr.has_permission('audit_observations', 'approve') THEN
        RAISE EXCEPTION 'Sending a part_1 case to HRD needs approve on audit_observations'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      IF v_me IS NOT DISTINCT FROM OLD.created_by THEN
        RAISE EXCEPTION 'The creator cannot send their own observation to HRD (%)', OLD.id
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
    SELECT * INTO v_link FROM hr.observation_link_state(OLD.id);
    IF coalesce(v_link.charge_sheets, 0) < 1 THEN
      RAISE EXCEPTION 'A part_1 case goes to HRD only with at least one charge sheet'
        USING ERRCODE = 'check_violation';
    END IF;
    NEW.sent_to_hrd_on := coalesce(NEW.sent_to_hrd_on, current_date);

  ELSIF NEW.status = 'settled' THEN
    IF NOT v_system AND NOT (hr.has_permission('audit_observations', 'edit')
                             OR hr.has_permission('audit_observations', 'approve')) THEN
      RAISE EXCEPTION 'Settling an observation needs edit on audit_observations'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF v_part = 'part_1' THEN
      SELECT * INTO v_link FROM hr.observation_link_state(OLD.id);
      IF coalesce(v_link.open_charge_sheets, 0) > 0 THEN
        RAISE EXCEPTION 'A part_1 case settles only when every linked charge sheet is decided or cancelled (% still open)',
          v_link.open_charge_sheets
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_audit_observation BEFORE INSERT OR UPDATE ON hr.audit_observations
  FOR EACH ROW EXECUTE FUNCTION hr.check_audit_observation();

-- Persons: the employee and observation of a listed person never change.
CREATE FUNCTION hr.check_observation_person() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
BEGIN
  IF NEW.observation_id IS DISTINCT FROM OLD.observation_id OR NEW.employee_id IS DISTINCT FROM OLD.employee_id THEN
    RAISE EXCEPTION 'The observation and employee of a listed person cannot change'
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_observation_person BEFORE UPDATE ON hr.observation_persons
  FOR EACH ROW EXECUTE FUNCTION hr.check_observation_person();

-- Responses: responded_by = current user; the observation must be visible to the
-- responder; a 'branch' response needs the concerned office in the responder's scope.
CREATE FUNCTION hr.check_observation_response() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system    boolean := current_user = 'rakub_owner';
  v_concerned uuid;
BEGIN
  IF v_system THEN
    RETURN NEW;
  END IF;
  IF NEW.responded_by IS DISTINCT FROM hr.current_user_id() THEN
    RAISE EXCEPTION 'responded_by must be the current user'
      USING ERRCODE = 'check_violation';
  END IF;
  SELECT o.concerned_office_id INTO v_concerned FROM hr.audit_observations o WHERE o.id = NEW.observation_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Observation % does not exist or is not visible to you', NEW.observation_id
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NEW.response_level = 'branch' AND NOT hr.can_see_office(v_concerned) THEN
    RAISE EXCEPTION 'A branch response needs the concerned office in your scope'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_observation_response BEFORE INSERT ON hr.observation_responses
  FOR EACH ROW EXECUTE FUNCTION hr.check_observation_response();

-- Show causes: see the header for who may take each step. A linked observation must be
-- part_2 or part_1 (checked on insert and on issue). Each step changes only its own
-- columns; decided and cancelled never change.
CREATE FUNCTION hr.check_show_cause() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system  boolean := current_user = 'rakub_owner';
  v_me      uuid    := hr.current_user_id();
  v_move    text;
  v_allowed text[];
  v_changed text[];
  v_link    record;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'draft' OR NEW.issue_date IS NOT NULL OR NEW.reply_text IS NOT NULL
       OR NEW.reply_received_on IS NOT NULL OR NEW.decision IS NOT NULL OR NEW.decision_note IS NOT NULL
       OR NEW.decided_by IS NOT NULL OR NEW.issued_by IS NOT NULL OR NEW.issued_at IS NOT NULL THEN
      RAISE EXCEPTION 'A new show cause must start as draft without issue, reply or decision data'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system THEN
      IF NEW.created_by IS DISTINCT FROM v_me THEN
        RAISE EXCEPTION 'created_by must be the current user'
          USING ERRCODE = 'check_violation';
      END IF;
      IF NOT hr.has_permission('audit_observations', 'create') THEN
        RAISE EXCEPTION 'Preparing a show cause needs create on audit_observations'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
    END IF;
    IF nullif(btrim(NEW.show_cause_no), '') IS NULL THEN
      NEW.show_cause_no := hr.next_number('show_cause_no');
    END IF;
  ELSE
    IF OLD.status IN ('decided', 'cancelled') THEN
      RAISE EXCEPTION 'Show cause % is %; it can no longer change', OLD.show_cause_no, OLD.status
        USING ERRCODE = 'check_violation';
    END IF;

    v_move := OLD.status || '>' || NEW.status;
    v_allowed := CASE v_move
      WHEN 'draft>draft'     THEN ARRAY['observation_id', 'to_employee_id', 'to_office_id', 'subject', 'details',
                                        'reply_due_date']
      WHEN 'draft>issued'    THEN ARRAY['status', 'issue_date', 'reply_due_date', 'issued_by', 'issued_at']
      WHEN 'draft>cancelled' THEN ARRAY['status']
      WHEN 'issued>replied'  THEN ARRAY['status', 'reply_text', 'reply_received_on']
      WHEN 'replied>decided' THEN ARRAY['status', 'decision', 'decision_note', 'decided_by']
      ELSE NULL
    END;
    IF v_allowed IS NULL THEN
      RAISE EXCEPTION 'A show cause cannot go from % to %', OLD.status, NEW.status
        USING ERRCODE = 'check_violation';
    END IF;
    SELECT array_agg(n.key ORDER BY n.key) INTO v_changed
      FROM jsonb_each(to_jsonb(NEW)) AS n (key, value)
     WHERE (to_jsonb(OLD) -> n.key) IS DISTINCT FROM n.value
       AND n.key <> 'updated_at'
       AND n.key <> ALL (v_allowed);
    IF v_changed IS NOT NULL THEN
      RAISE EXCEPTION 'Show cause % (% -> %): % cannot be changed',
        OLD.show_cause_no, OLD.status, NEW.status, array_to_string(v_changed, ', ')
        USING ERRCODE = 'check_violation';
    END IF;

    IF v_move = 'draft>draft' OR v_move = 'draft>cancelled' THEN
      IF NOT v_system AND NOT hr.has_permission('audit_observations', 'edit') AND v_me IS DISTINCT FROM OLD.created_by THEN
        RAISE EXCEPTION 'Changing or cancelling a draft show cause needs edit on audit_observations, or being its creator'
          USING ERRCODE = 'insufficient_privilege';
      END IF;

    ELSIF v_move = 'draft>issued' THEN
      IF NOT v_system THEN
        IF NOT hr.has_permission('audit_observations', 'approve') THEN
          RAISE EXCEPTION 'Issuing a show cause needs approve on audit_observations'
            USING ERRCODE = 'insufficient_privilege';
        END IF;
        IF v_me IS NOT DISTINCT FROM OLD.created_by THEN
          RAISE EXCEPTION 'The maker cannot issue their own show cause (%)', OLD.show_cause_no
            USING ERRCODE = 'check_violation';
        END IF;
      END IF;
      IF NEW.reply_due_date IS NULL THEN
        RAISE EXCEPTION 'Issuing a show cause needs reply_due_date'
          USING ERRCODE = 'check_violation';
      END IF;
      NEW.issue_date := coalesce(NEW.issue_date, current_date);
      NEW.issued_by  := v_me;
      NEW.issued_at  := now();

    ELSIF v_move = 'issued>replied' THEN
      IF nullif(btrim(NEW.reply_text), '') IS NULL OR NEW.reply_received_on IS NULL THEN
        RAISE EXCEPTION 'Recording a reply needs reply_text and reply_received_on'
          USING ERRCODE = 'check_violation';
      END IF;
      IF NOT v_system
         AND NOT (OLD.to_employee_id IS NOT NULL AND OLD.to_employee_id IS NOT DISTINCT FROM hr.current_employee_id())
         AND NOT (OLD.to_office_id IS NOT NULL AND hr.can_see_office(OLD.to_office_id))
         AND NOT hr.has_permission('audit_observations', 'edit') THEN
        RAISE EXCEPTION 'The reply is recorded by the addressed employee, a user of the addressed office, or with edit on audit_observations'
          USING ERRCODE = 'insufficient_privilege';
      END IF;

    ELSIF v_move = 'replied>decided' THEN
      IF NOT v_system AND NOT hr.has_permission('audit_observations', 'approve') THEN
        RAISE EXCEPTION 'Deciding a show cause needs approve on audit_observations'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      IF NEW.decision IS NULL THEN
        RAISE EXCEPTION 'Deciding a show cause needs a decision'
          USING ERRCODE = 'check_violation';
      END IF;
      NEW.decided_by := v_me;
    END IF;
  END IF;

  -- A linked observation must be part_2 or part_1 (on insert, on issue, and when the
  -- link changes in a draft).
  IF NEW.observation_id IS NULL THEN
    RETURN NEW;
  END IF;
  IF TG_OP = 'UPDATE' THEN
    IF NOT (v_move = 'draft>issued' OR NEW.observation_id IS DISTINCT FROM OLD.observation_id) THEN
      RETURN NEW;
    END IF;
  END IF;
  SELECT * INTO v_link FROM hr.observation_link_state(NEW.observation_id);
  IF v_link.icc_part IS NULL OR v_link.icc_part NOT IN ('part_1', 'part_2') THEN
    RAISE EXCEPTION 'A show cause can be linked only to a part_2 (or part_1) observation (this one is %)',
      coalesce(v_link.icc_part, 'unclassified')
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_show_cause BEFORE INSERT OR UPDATE ON hr.show_causes
  FOR EACH ROW EXECUTE FUNCTION hr.check_show_cause();

-- Effects on a part_2 observation: issuing the show cause moves it from classified to
-- show_cause_issued; the reply moves it from show_cause_issued to reply_received.
-- SECURITY DEFINER (the addressed employee cannot see the observation).
CREATE FUNCTION hr.show_cause_effects() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
BEGIN
  IF NEW.observation_id IS NULL OR NEW.status = OLD.status THEN
    RETURN NULL;
  END IF;
  IF OLD.status = 'draft' AND NEW.status = 'issued' THEN
    UPDATE hr.audit_observations
       SET status = 'show_cause_issued'
     WHERE id = NEW.observation_id AND icc_part = 'part_2' AND status = 'classified';
  ELSIF OLD.status = 'issued' AND NEW.status = 'replied' THEN
    UPDATE hr.audit_observations
       SET status = 'reply_received'
     WHERE id = NEW.observation_id AND icc_part = 'part_2' AND status = 'show_cause_issued';
  END IF;
  RETURN NULL;
END
$$;

CREATE TRIGGER trg_40_show_cause_effects AFTER UPDATE ON hr.show_causes
  FOR EACH ROW EXECUTE FUNCTION hr.show_cause_effects();

-- =====================================================================================
-- F. Part 1 -> charge sheet
-- =====================================================================================

-- Creates a DRAFT charge sheet for a listed employee of a part_1 observation (classified
-- or charge_sheet_proposed) and moves the observation to charge_sheet_proposed. Needs
-- disciplinary_cases create and the concerned office in the caller's scope. The charge
-- sheet is created by the caller (created_by), so a second user issues it.
CREATE FUNCTION hr.propose_charge_sheet_from_observation(p_observation_id uuid, p_employee_id uuid,
                                                         p_allegations text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_obs  hr.audit_observations%ROWTYPE;
  v_kind text;
  v_no   text;
  v_id   uuid;
BEGIN
  IF NOT hr.has_permission('disciplinary_cases', 'create') THEN
    RAISE EXCEPTION 'Proposing a charge sheet needs create on disciplinary_cases'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT * INTO v_obs FROM hr.audit_observations WHERE id = p_observation_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Observation % does not exist', p_observation_id
      USING ERRCODE = 'no_data_found';
  END IF;
  IF NOT hr.can_see_office(v_obs.concerned_office_id) THEN
    RAISE EXCEPTION 'Proposing a charge sheet needs the concerned office in your scope'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF v_obs.icc_part IS DISTINCT FROM 'part_1' OR v_obs.status NOT IN ('classified', 'charge_sheet_proposed') THEN
    RAISE EXCEPTION 'A charge sheet is proposed only from a part_1 observation that is classified or charge_sheet_proposed (this one is % / %)',
      coalesce(v_obs.icc_part, 'unclassified'), v_obs.status
      USING ERRCODE = 'check_violation';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.observation_persons op
                  WHERE op.observation_id = p_observation_id AND op.employee_id = p_employee_id) THEN
    RAISE EXCEPTION 'Employee % is not listed on observation %', p_employee_id, p_observation_id
      USING ERRCODE = 'check_violation';
  END IF;
  IF nullif(btrim(p_allegations), '') IS NULL THEN
    RAISE EXCEPTION 'Proposing a charge sheet needs the allegations'
      USING ERRCODE = 'check_violation';
  END IF;

  IF v_obs.audit_id IS NOT NULL THEN
    SELECT a.audit_kind, a.audit_no INTO v_kind, v_no FROM hr.audits a WHERE a.id = v_obs.audit_id;
  END IF;

  INSERT INTO hr.charge_sheets (order_date, employee_id, allegations, source, source_ref, observation_id, created_by)
  VALUES (current_date, p_employee_id, p_allegations,
          CASE WHEN v_kind = 'special' THEN 'special_audit' ELSE 'audit_part1' END,
          CASE WHEN v_no IS NOT NULL THEN v_no || ' para ' || v_obs.para_no ELSE v_obs.title END,
          p_observation_id, hr.current_user_id())
  RETURNING id INTO v_id;

  IF v_obs.status = 'classified' THEN
    UPDATE hr.audit_observations SET status = 'charge_sheet_proposed' WHERE id = p_observation_id;
  END IF;
  RETURN v_id;
END
$$;

-- =====================================================================================
-- G. Reports
-- =====================================================================================

-- 23.a Internal audit register: one row per para of an internal audit, with the latest
-- response at each level in its own column (division and head office share one).
CREATE VIEW hr.v_internal_audit_register WITH (security_invoker = true) AS
SELECT o.id                    AS observation_id,
       a.id                    AS audit_id,
       a.audit_no,
       a.audited_office_id     AS office_id,
       ao.name_en              AS office_name,
       a.period_from,
       a.period_to,
       a.report_received_on,
       o.para_no,
       o.title,
       o.description,
       o.icc_part,
       o.status,
       br.response_text        AS branch_answer,
       ca.response_text        AS controlling_authority_comment,
       dh.response_text        AS division_ho_comment
  FROM hr.audit_observations o
  JOIN hr.audits  a  ON a.id  = o.audit_id
  JOIN hr.offices ao ON ao.id = a.audited_office_id
  LEFT JOIN LATERAL (SELECT r.response_text FROM hr.observation_responses r
                      WHERE r.observation_id = o.id AND r.response_level = 'branch'
                      ORDER BY r.responded_on DESC, r.created_at DESC LIMIT 1) br ON true
  LEFT JOIN LATERAL (SELECT r.response_text FROM hr.observation_responses r
                      WHERE r.observation_id = o.id AND r.response_level = 'controlling_authority'
                      ORDER BY r.responded_on DESC, r.created_at DESC LIMIT 1) ca ON true
  LEFT JOIN LATERAL (SELECT r.response_text FROM hr.observation_responses r
                      WHERE r.observation_id = o.id AND r.response_level IN ('division', 'head_office')
                      ORDER BY r.responded_on DESC, r.created_at DESC LIMIT 1) dh ON true
 WHERE a.audit_kind = 'internal';

-- 23.b Part 1 and special-audit objections: one row per part_1 observation and linked
-- charge sheet (not cancelled); an observation without a charge sheet has one row with
-- the employee columns empty.
CREATE VIEW hr.v_part1_special_objections WITH (security_invoker = true) AS
SELECT o.id                         AS observation_id,
       o.concerned_office_id        AS branch_id,
       bo.name_en                   AS branch_name,
       zo.id                        AS zone_id,
       zo.name_en                   AS zone_name,
       a.audit_no,
       a.audit_kind,
       coalesce(a.report_received_on, o.created_at::date) AS report_received_on,
       a.period_from,
       a.period_to,
       o.para_no,
       o.title,
       o.irregularity_amount_poisha,
       cs.id                        AS charge_sheet_id,
       cs.employee_id,
       e.employee_no,
       nm.name_en                   AS employee_name_en,
       d.name_en                    AS designation_name_en,
       eo.name_en                   AS employee_office_name,
       e.prl_start_date,
       o.sent_to_hrd_on,
       u.display_name               AS dealing_officer,
       coalesce(o.settlement_note, o.reclassify_reason) AS comments,
       o.status
  FROM hr.audit_observations o
  JOIN hr.offices bo ON bo.id = o.concerned_office_id
  LEFT JOIN hr.offices zo ON zo.id = hr.office_of_level(o.concerned_office_id, 'zone')
  LEFT JOIN hr.audits a ON a.id = o.audit_id
  LEFT JOIN hr.charge_sheets cs ON cs.observation_id = o.id AND cs.status <> 'cancelled'
  LEFT JOIN hr.employees e ON e.id = cs.employee_id
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = e.id
        AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to)
  LEFT JOIN hr.designations d ON d.id = e.current_designation_id
  LEFT JOIN hr.offices eo ON eo.id = e.current_office_id
  LEFT JOIN hr.app_users u ON u.id = o.created_by
 WHERE o.icc_part = 'part_1';

-- 23.c Bangladesh Bank audit report for the month of p_month, per audited office.
-- Counts paras of bangladesh_bank audits by report_received_on and by settled_on (set
-- for every final status). A para is unsettled on day D when its report was received
-- before D and it was not settled before D. Fiscal year of p_month (1 July - 30 June).
CREATE FUNCTION hr.bb_audit_report(p_month date)
RETURNS TABLE (office_id uuid, office_name text,
               fy_opening_reports integer, fy_opening_paras integer,
               unsettled_at_month_start integer, received_in_month integer,
               settled_in_month integer, settled_fy_to_date integer,
               unsettled_at_month_end integer, responses_in_month integer)
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
  WITH b AS (
    SELECT date_trunc('month', p_month)::date                                    AS ms,
           (date_trunc('month', p_month) + interval '1 month')::date             AS me,
           make_date(hr.fiscal_year_of(date_trunc('month', p_month)::date), 7, 1) AS fy
  ),
  p AS (
    SELECT a.id                 AS audit_id,
           a.audited_office_id  AS office_id,
           a.report_received_on AS recv,
           o.id                 AS obs_id,
           CASE WHEN o.status IN ('settled', 'closed_no_objection', 'dropped')
                THEN coalesce(o.settled_on, o.updated_at::date) END AS sdate
      FROM hr.audits a
      JOIN hr.audit_observations o ON o.audit_id = a.id
     WHERE a.audit_kind = 'bangladesh_bank'
  )
  SELECT p.office_id,
         ofc.name_en,
         count(DISTINCT p.audit_id) FILTER (WHERE p.recv < b.fy AND (p.sdate IS NULL OR p.sdate >= b.fy))::integer,
         count(*) FILTER (WHERE p.recv < b.fy AND (p.sdate IS NULL OR p.sdate >= b.fy))::integer,
         count(*) FILTER (WHERE p.recv < b.ms AND (p.sdate IS NULL OR p.sdate >= b.ms))::integer,
         count(*) FILTER (WHERE p.recv >= b.ms AND p.recv < b.me)::integer,
         count(*) FILTER (WHERE p.sdate >= b.ms AND p.sdate < b.me)::integer,
         count(*) FILTER (WHERE p.sdate >= b.fy AND p.sdate < b.me)::integer,
         count(*) FILTER (WHERE p.recv < b.me AND (p.sdate IS NULL OR p.sdate >= b.me))::integer,
         count(*) FILTER (WHERE EXISTS (SELECT 1 FROM hr.observation_responses r
                                         WHERE r.observation_id = p.obs_id
                                           AND r.responded_on >= b.ms AND r.responded_on < b.me))::integer
    FROM p
   CROSS JOIN b
    JOIN hr.offices ofc ON ofc.id = p.office_id
   GROUP BY p.office_id, ofc.name_en
$$;

-- 23.d Commercial audit register.
CREATE VIEW hr.v_commercial_audit_register WITH (security_invoker = true) AS
SELECT o.id                         AS observation_id,
       a.id                         AS audit_id,
       a.audit_no,
       a.audited_office_id          AS office_id,
       ao.name_en                   AS office_name,
       a.auditor_text,
       a.period_from,
       a.period_to,
       a.report_received_on,
       o.para_no,
       o.department_text,
       o.title,
       o.description,
       o.irregularity_amount_poisha,
       o.compliance_date,
       o.bilateral_meeting_on,
       o.trilateral_meeting_on,
       o.icc_part,
       o.status
  FROM hr.audit_observations o
  JOIN hr.audits  a  ON a.id  = o.audit_id
  JOIN hr.offices ao ON ao.id = a.audited_office_id
 WHERE a.audit_kind = 'commercial';

-- 23.e Liabilities of retired (PRL) or separated employees: audit liabilities from
-- hr.observation_persons (source 'audit') and loans with a balance (source 'loan',
-- spec 20 F: liability = sanctioned, recovered = principal recovered, outstanding =
-- balance). Outstanding is never negative.
CREATE VIEW hr.v_retired_liabilities WITH (security_invoker = true) AS
SELECT x.source,
       x.employee_id,
       e.employee_no,
       nm.name_en          AS employee_name_en,
       st.status_kind      AS employee_status_kind,
       x.office_id,
       ofc.name_en         AS office_name,
       x.audit_kind,
       x.period_from,
       x.period_to,
       x.para_no,
       x.title,
       x.reference,
       x.observation_id,
       x.loan_id,
       x.liability_poisha,
       x.recovered_poisha,
       x.outstanding_poisha
  FROM (
    SELECT 'audit'::text                                        AS source,
           op.employee_id,
           o.concerned_office_id                                AS office_id,
           a.audit_kind,
           a.period_from,
           a.period_to,
           o.para_no,
           o.title,
           CASE WHEN a.id IS NOT NULL THEN a.audit_no || ' para ' || o.para_no ELSE o.title END AS reference,
           o.id                                                 AS observation_id,
           NULL::uuid                                           AS loan_id,
           op.liability_amount_poisha                           AS liability_poisha,
           op.liability_recovered_poisha                        AS recovered_poisha,
           greatest(op.liability_amount_poisha - op.liability_recovered_poisha, 0) AS outstanding_poisha
      FROM hr.observation_persons op
      JOIN hr.audit_observations o ON o.id = op.observation_id
      LEFT JOIN hr.audits a ON a.id = o.audit_id
     WHERE op.liability_amount_poisha IS NOT NULL
    UNION ALL
    SELECT 'loan',
           lb.employee_id,
           le.current_office_id,
           NULL::text,
           NULL::date,
           NULL::date,
           NULL::text,
           lb.loan_type,
           lb.loan_no,
           NULL::uuid,
           lb.loan_id,
           lb.sanctioned_amount_poisha,
           lb.principal_recovered_poisha,
           greatest(lb.outstanding_poisha, 0)
      FROM hr.v_loan_balance_statement lb
      JOIN hr.employees le ON le.id = lb.employee_id
     WHERE lb.outstanding_poisha > 0
  ) x
  JOIN hr.employees e            ON e.id = x.employee_id
  JOIN hr.employment_statuses st ON st.id = e.current_status_id
  LEFT JOIN hr.offices ofc       ON ofc.id = x.office_id
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = e.id
        AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to)
 WHERE st.status_kind IN ('prl', 'separated');

-- Disciplinary action taken: decided charge sheets with the linked observation (audit
-- number and para) and the issued punishments.
CREATE VIEW hr.v_disciplinary_action_taken WITH (security_invoker = true) AS
SELECT cs.id                 AS charge_sheet_id,
       cs.order_no,
       cs.order_date,
       cs.employee_id,
       e.employee_no,
       nm.name_en            AS employee_name_en,
       d.name_en             AS designation_name_en,
       eo.name_en            AS office_name,
       cs.source,
       cs.source_ref,
       cs.allegations,
       cs.observation_id,
       a.audit_no,
       o.para_no,
       o.title               AS observation_title,
       cs.decision,
       cs.decision_on,
       cs.decision_order_no,
       pu.punishments
  FROM hr.charge_sheets cs
  JOIN hr.employees e ON e.id = cs.employee_id
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = e.id
        AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to)
  LEFT JOIN hr.designations d ON d.id = e.current_designation_id
  LEFT JOIN hr.offices eo     ON eo.id = e.current_office_id
  LEFT JOIN hr.audit_observations o ON o.id = cs.observation_id
  LEFT JOIN hr.audits a             ON a.id = o.audit_id
  LEFT JOIN LATERAL (SELECT string_agg(replace(p.punishment_kind, '_', ' '), ', ' ORDER BY p.effective_from, p.order_no)
                            AS punishments
                       FROM hr.punishments p
                      WHERE p.charge_sheet_id = cs.id AND p.status = 'issued') pu ON true
 WHERE cs.status = 'decided';

-- =====================================================================================
-- H. Row-level security
-- =====================================================================================

ALTER TABLE hr.audits                ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.audits                FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.audit_observations    ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.audit_observations    FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.observation_persons   ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.observation_persons   FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.observation_responses ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.observation_responses FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.show_causes           ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.show_causes           FORCE ROW LEVEL SECURITY;

CREATE POLICY owner_all ON hr.audits                FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.audit_observations    FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.observation_persons   FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.observation_responses FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.show_causes           FOR ALL TO rakub_owner USING (true) WITH CHECK (true);

-- Audits: view with the audited (or auditor) office in scope; create to add; edit to
-- change or close.
CREATE POLICY audits_select ON hr.audits FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('audit_observations', 'view'))
         AND (hr.can_see_office(audited_office_id)
              OR (auditor_office_id IS NOT NULL AND hr.can_see_office(auditor_office_id))));
CREATE POLICY audits_insert ON hr.audits FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('audit_observations', 'create')) AND hr.can_see_office(audited_office_id));
CREATE POLICY audits_update ON hr.audits FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('audit_observations', 'edit'))
         AND (hr.can_see_office(audited_office_id)
              OR (auditor_office_id IS NOT NULL AND hr.can_see_office(auditor_office_id))))
  WITH CHECK ((SELECT hr.has_permission('audit_observations', 'edit'))
              AND (hr.can_see_office(audited_office_id)
                   OR (auditor_office_id IS NOT NULL AND hr.can_see_office(auditor_office_id))));

-- Observations: view with the concerned or raised-by office in scope; create to add;
-- edit or approve to update (the trigger decides which step each may take).
CREATE POLICY audit_observations_select ON hr.audit_observations FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('audit_observations', 'view'))
         AND (hr.can_see_office(concerned_office_id) OR hr.can_see_office(raised_by_office_id)));
CREATE POLICY audit_observations_insert ON hr.audit_observations FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('audit_observations', 'create'))
              AND (hr.can_see_office(concerned_office_id) OR hr.can_see_office(raised_by_office_id)));
CREATE POLICY audit_observations_update ON hr.audit_observations FOR UPDATE TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('audit_observations', 'edit'))
          OR (SELECT hr.has_permission('audit_observations', 'approve')))
         AND (hr.can_see_office(concerned_office_id) OR hr.can_see_office(raised_by_office_id)))
  WITH CHECK (((SELECT hr.has_permission('audit_observations', 'edit'))
               OR (SELECT hr.has_permission('audit_observations', 'approve')))
              AND (hr.can_see_office(concerned_office_id) OR hr.can_see_office(raised_by_office_id)));

-- Persons: follow the observation. Create or edit to add; edit to change.
CREATE POLICY observation_persons_select ON hr.observation_persons FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('audit_observations', 'view'))
         AND EXISTS (SELECT 1 FROM hr.audit_observations o WHERE o.id = observation_persons.observation_id));
CREATE POLICY observation_persons_insert ON hr.observation_persons FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (((SELECT hr.has_permission('audit_observations', 'create'))
               OR (SELECT hr.has_permission('audit_observations', 'edit')))
              AND EXISTS (SELECT 1 FROM hr.audit_observations o WHERE o.id = observation_persons.observation_id));
CREATE POLICY observation_persons_update ON hr.observation_persons FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('audit_observations', 'edit'))
         AND EXISTS (SELECT 1 FROM hr.audit_observations o WHERE o.id = observation_persons.observation_id))
  WITH CHECK ((SELECT hr.has_permission('audit_observations', 'edit'))
              AND EXISTS (SELECT 1 FROM hr.audit_observations o WHERE o.id = observation_persons.observation_id));

-- Responses: follow the observation; added by the current user with view (the trigger
-- checks the branch level). No update policy.
CREATE POLICY observation_responses_select ON hr.observation_responses FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('audit_observations', 'view'))
         AND EXISTS (SELECT 1 FROM hr.audit_observations o WHERE o.id = observation_responses.observation_id));
CREATE POLICY observation_responses_insert ON hr.observation_responses FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('audit_observations', 'view'))
              AND responded_by = (SELECT hr.current_user_id())
              AND EXISTS (SELECT 1 FROM hr.audit_observations o WHERE o.id = observation_responses.observation_id));

-- Show causes: view with the addressed office or employee visible, or addressed to the
-- user's own employee. Create to add; update by those users (the trigger decides which
-- step each may take).
CREATE POLICY show_causes_select ON hr.show_causes FOR SELECT TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('audit_observations', 'view'))
          AND ((to_office_id IS NOT NULL AND hr.can_see_office(to_office_id))
               OR (to_employee_id IS NOT NULL AND hr.can_see_employee(to_employee_id))))
         OR to_employee_id = (SELECT hr.current_employee_id()));
CREATE POLICY show_causes_insert ON hr.show_causes FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('audit_observations', 'create'))
              AND ((to_office_id IS NOT NULL AND hr.can_see_office(to_office_id))
                   OR (to_employee_id IS NOT NULL AND hr.can_see_employee(to_employee_id))));
CREATE POLICY show_causes_update ON hr.show_causes FOR UPDATE TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('audit_observations', 'view'))
          AND ((to_office_id IS NOT NULL AND hr.can_see_office(to_office_id))
               OR (to_employee_id IS NOT NULL AND hr.can_see_employee(to_employee_id))))
         OR to_employee_id = (SELECT hr.current_employee_id()))
  WITH CHECK (((SELECT hr.has_permission('audit_observations', 'view'))
               AND ((to_office_id IS NOT NULL AND hr.can_see_office(to_office_id))
                    OR (to_employee_id IS NOT NULL AND hr.can_see_employee(to_employee_id))))
              OR to_employee_id = (SELECT hr.current_employee_id()));

-- =====================================================================================
-- Grants
-- =====================================================================================

-- Default privileges gave rakub_app INSERT and UPDATE on the views too; they are read-only.
REVOKE INSERT, UPDATE ON hr.v_internal_audit_register, hr.v_part1_special_objections,
                         hr.v_commercial_audit_register, hr.v_retired_liabilities,
                         hr.v_disciplinary_action_taken FROM rakub_app;
GRANT SELECT ON hr.v_internal_audit_register, hr.v_part1_special_objections,
                hr.v_commercial_audit_register, hr.v_retired_liabilities,
                hr.v_disciplinary_action_taken TO rakub_app, rakub_report;
-- Responses never change.
REVOKE UPDATE ON hr.observation_responses FROM rakub_app;

GRANT EXECUTE ON FUNCTION hr.audit_unfinished_observations(uuid)                   TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.observation_link_state(uuid)                          TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.propose_charge_sheet_from_observation(uuid, uuid, text) TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.bb_audit_report(date)                                 TO rakub_app, rakub_report;
-- Trigger and effect functions: no grants.

SELECT hr.assert_rls_conventions();

COMMIT;
