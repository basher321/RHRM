-- 044_design_audit.sql  (design conformance: Complaint / Audit / Show Cause and the
-- Disciplinary Action registers of HRMS_TECHNICAL.html; spec Annex-II 14 and 23 a-e;
-- also the design's single-amount T.A. bill, spec 40)
-- Run as rakub_owner (via db/tools/migrate.ps1).

BEGIN;

-- =====================================================================================
-- Audit observations: the design's registers enter a para directly against a branch,
-- without an audit report record (source_kind 'audit_register', register_kind = the
-- screen). The design's Classification is a proposal (proposed_part); a different user
-- with approve still classifies it (maker-checker kept).
-- =====================================================================================

ALTER TABLE hr.audit_observations DROP CONSTRAINT audit_observations_source_kind_check;
ALTER TABLE hr.audit_observations ADD CONSTRAINT audit_observations_source_kind_check
  CHECK (source_kind IN ('audit_para', 'complaint', 'audit_register'));

ALTER TABLE hr.audit_observations
  ADD COLUMN register_kind          TEXT NULL CHECK (register_kind IN ('internal', 'part1', 'commercial', 'retired')),
  ADD COLUMN proposed_part          TEXT NULL CHECK (proposed_part IN ('part_1', 'part_2', 'part_3')),
  ADD COLUMN received_on            DATE NULL,
  ADD COLUMN duration_text          TEXT NULL,
  ADD COLUMN audit_type_text        TEXT NULL,
  ADD COLUMN charged_employee_text  TEXT NULL,
  ADD COLUMN charged_designation_id uuid NULL REFERENCES hr.designations (id) ON DELETE RESTRICT,
  ADD COLUMN prl_date               DATE NULL,
  ADD COLUMN reported_to_hrd_on     DATE NULL,
  ADD COLUMN dealing_officer_text   TEXT NULL,
  ADD COLUMN comments               TEXT NULL;
ALTER TABLE hr.audit_observations ADD CONSTRAINT audit_observations_register_ck
  CHECK ((source_kind = 'audit_register') = (register_kind IS NOT NULL));
CREATE INDEX audit_observations_charged_designation_id_idx ON hr.audit_observations (charged_designation_id);
CREATE INDEX audit_observations_register_kind_idx ON hr.audit_observations (register_kind, concerned_office_id);

-- Audit Observation Register (design comp.comp): a complaint from a source, against a
-- branch / office and optionally an employee, with a proposed classification.
CREATE FUNCTION hr.add_design_observation(p_raised_by_kind text, p_office_id uuid, p_employee_id uuid,
                                          p_part text, p_received_on date, p_description text,
                                          p_comments text)
RETURNS uuid
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_office uuid := p_office_id;
  v_id     uuid;
BEGIN
  IF v_office IS NULL AND p_employee_id IS NOT NULL THEN
    v_office := hr.office_on(p_employee_id, current_date);
  END IF;
  IF v_office IS NULL AND hr.current_employee_id() IS NOT NULL THEN
    v_office := hr.office_on(hr.current_employee_id(), current_date);
  END IF;
  IF v_office IS NULL THEN
    RAISE EXCEPTION 'Choose the Branch / Office' USING ERRCODE = 'check_violation';
  END IF;
  INSERT INTO hr.audit_observations (source_kind, raised_by_kind, raised_by_office_id, concerned_office_id,
                                     title, description, proposed_part, received_on, comments)
  VALUES ('complaint', p_raised_by_kind, v_office, v_office,
          left(split_part(btrim(p_description), E'\n', 1), 200), p_description, p_part,
          coalesce(p_received_on, current_date), p_comments)
  RETURNING id INTO v_id;
  IF p_employee_id IS NOT NULL THEN
    INSERT INTO hr.observation_persons (observation_id, employee_id, person_role)
    VALUES (v_id, p_employee_id, 'concerned');
  END IF;
  RETURN v_id;
END
$$;

-- Internal Audit Report (design disc.int): the para with the branch's answer and the
-- comments of the controlling authority and head office (kept as responses).
CREATE FUNCTION hr.add_design_internal_audit(p_office_id uuid, p_duration text, p_title text,
                                             p_branch_answer text, p_ca_comment text, p_ho_comment text)
RETURNS uuid
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_id uuid;
BEGIN
  INSERT INTO hr.audit_observations (source_kind, register_kind, raised_by_kind, raised_by_office_id,
                                     concerned_office_id, title, description, duration_text, received_on)
  VALUES ('audit_register', 'internal', 'div_audit_office', p_office_id, p_office_id,
          left(split_part(btrim(p_title), E'\n', 1), 200), p_title, p_duration, current_date)
  RETURNING id INTO v_id;
  INSERT INTO hr.observation_responses (observation_id, response_level, response_text, responded_on)
  SELECT v_id, x.lvl, x.txt, current_date
    FROM (VALUES ('branch', p_branch_answer), ('controlling_authority', p_ca_comment),
                 ('head_office', p_ho_comment)) AS x (lvl, txt)
   WHERE nullif(btrim(x.txt), '') IS NOT NULL;
  RETURN v_id;
END
$$;

-- =====================================================================================
-- Register views read the design entries too (columns added at the end).
-- =====================================================================================

CREATE OR REPLACE VIEW hr.v_internal_audit_register WITH (security_invoker = true) AS
SELECT o.id                                          AS observation_id,
       a.id                                          AS audit_id,
       a.audit_no,
       coalesce(a.audited_office_id, o.concerned_office_id) AS office_id,
       ao.name_en                                    AS office_name,
       a.period_from,
       a.period_to,
       coalesce(a.report_received_on, o.received_on, o.created_at::date) AS report_received_on,
       o.para_no,
       o.title,
       o.description,
       o.icc_part,
       o.status,
       br.response_text                              AS branch_answer,
       ca.response_text                              AS controlling_authority_comment,
       dh.response_text                              AS division_ho_comment,
       coalesce(o.duration_text, a.period_from::text || ' - ' || a.period_to::text) AS duration_text,
       o.comments
  FROM hr.audit_observations o
  LEFT JOIN hr.audits a ON a.id = o.audit_id
  JOIN hr.offices ao ON ao.id = coalesce(a.audited_office_id, o.concerned_office_id)
  LEFT JOIN LATERAL (SELECT r.response_text FROM hr.observation_responses r
                      WHERE r.observation_id = o.id AND r.response_level = 'branch'
                      ORDER BY r.responded_on DESC, r.created_at DESC LIMIT 1) br ON true
  LEFT JOIN LATERAL (SELECT r.response_text FROM hr.observation_responses r
                      WHERE r.observation_id = o.id AND r.response_level = 'controlling_authority'
                      ORDER BY r.responded_on DESC, r.created_at DESC LIMIT 1) ca ON true
  LEFT JOIN LATERAL (SELECT r.response_text FROM hr.observation_responses r
                      WHERE r.observation_id = o.id AND r.response_level IN ('division', 'head_office')
                      ORDER BY r.responded_on DESC, r.created_at DESC LIMIT 1) dh ON true
 WHERE a.audit_kind = 'internal' OR o.register_kind = 'internal';

CREATE OR REPLACE VIEW hr.v_commercial_audit_register WITH (security_invoker = true) AS
SELECT o.id                                          AS observation_id,
       a.id                                          AS audit_id,
       a.audit_no,
       coalesce(a.audited_office_id, o.concerned_office_id) AS office_id,
       ao.name_en                                    AS office_name,
       a.auditor_text,
       a.period_from,
       a.period_to,
       coalesce(a.report_received_on, o.received_on, o.created_at::date) AS report_received_on,
       o.para_no,
       o.department_text,
       o.title,
       o.description,
       o.irregularity_amount_poisha,
       o.compliance_date,
       o.bilateral_meeting_on,
       o.trilateral_meeting_on,
       o.icc_part,
       o.status,
       coalesce(o.duration_text, a.period_from::text || ' - ' || a.period_to::text) AS duration_text,
       o.comments
  FROM hr.audit_observations o
  LEFT JOIN hr.audits a ON a.id = o.audit_id
  JOIN hr.offices ao ON ao.id = coalesce(a.audited_office_id, o.concerned_office_id)
 WHERE a.audit_kind = 'commercial' OR o.register_kind = 'commercial';

CREATE OR REPLACE VIEW hr.v_part1_special_objections WITH (security_invoker = true) AS
SELECT o.id                                          AS observation_id,
       o.concerned_office_id                         AS branch_id,
       bo.name_en                                    AS branch_name,
       zo.id                                         AS zone_id,
       zo.name_en                                    AS zone_name,
       a.audit_no,
       coalesce(a.audit_kind, o.audit_type_text)     AS audit_kind,
       coalesce(a.report_received_on, o.received_on, o.created_at::date) AS report_received_on,
       a.period_from,
       a.period_to,
       o.para_no,
       o.title,
       o.irregularity_amount_poisha,
       cs.id                                         AS charge_sheet_id,
       cs.employee_id,
       e.employee_no,
       coalesce(nm.name_en, o.charged_employee_text) AS employee_name_en,
       coalesce(d.name_en, cd.name_en)               AS designation_name_en,
       eo.name_en                                    AS employee_office_name,
       coalesce(e.prl_start_date, o.prl_date)        AS prl_start_date,
       coalesce(o.sent_to_hrd_on, o.reported_to_hrd_on) AS sent_to_hrd_on,
       coalesce(o.dealing_officer_text, u.display_name) AS dealing_officer,
       coalesce(o.comments, o.settlement_note, o.reclassify_reason) AS comments,
       o.status,
       o.description,
       o.charged_designation_id
  FROM hr.audit_observations o
  JOIN hr.offices bo ON bo.id = o.concerned_office_id
  LEFT JOIN hr.offices zo ON zo.id = hr.office_of_level(o.concerned_office_id, 'zone')
  LEFT JOIN hr.audits a ON a.id = o.audit_id
  LEFT JOIN hr.charge_sheets cs ON cs.observation_id = o.id AND cs.status <> 'cancelled'
  LEFT JOIN hr.employees e ON e.id = cs.employee_id
  LEFT JOIN hr.employee_names nm ON nm.employee_id = e.id AND nm.effective_from <= current_date
                                 AND (nm.effective_to IS NULL OR current_date < nm.effective_to)
  LEFT JOIN hr.designations d ON d.id = e.current_designation_id
  LEFT JOIN hr.designations cd ON cd.id = o.charged_designation_id
  LEFT JOIN hr.offices eo ON eo.id = e.current_office_id
  LEFT JOIN hr.app_users u ON u.id = o.created_by
 WHERE coalesce(o.icc_part, o.proposed_part) = 'part_1';

CREATE OR REPLACE VIEW hr.v_retired_liabilities WITH (security_invoker = true) AS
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
       x.outstanding_poisha,
       x.comments
  FROM (SELECT 'audit'::text AS source, op.employee_id, o.concerned_office_id AS office_id, a.audit_kind,
               a.period_from, a.period_to, o.para_no, o.title,
               CASE WHEN a.id IS NOT NULL THEN a.audit_no || ' para ' || o.para_no ELSE o.title END AS reference,
               o.id AS observation_id, NULL::uuid AS loan_id,
               op.liability_amount_poisha AS liability_poisha,
               op.liability_recovered_poisha AS recovered_poisha,
               GREATEST(op.liability_amount_poisha - op.liability_recovered_poisha, 0::bigint) AS outstanding_poisha,
               o.comments
          FROM hr.observation_persons op
          JOIN hr.audit_observations o ON o.id = op.observation_id
          LEFT JOIN hr.audits a ON a.id = o.audit_id
         WHERE op.liability_amount_poisha IS NOT NULL
        UNION ALL
        SELECT 'loan'::text, lb.employee_id, le.current_office_id, NULL::text, NULL::date, NULL::date,
               NULL::text, lb.loan_type, lb.loan_no, NULL::uuid, lb.loan_id,
               lb.sanctioned_amount_poisha, lb.principal_recovered_poisha,
               GREATEST(lb.outstanding_poisha, 0::bigint), NULL::text
          FROM hr.v_loan_balance_statement lb
          JOIN hr.employees le ON le.id = lb.employee_id
         WHERE lb.outstanding_poisha > 0
        UNION ALL
        -- Design entries (Retired Employees Liabilities screen): per branch, no employee.
        SELECT 'register'::text, NULL::uuid, o.concerned_office_id, o.audit_type_text, NULL::date, NULL::date,
               o.para_no, o.title, o.title, o.id, NULL::uuid,
               coalesce(o.irregularity_amount_poisha, 0), 0::bigint,
               CASE WHEN o.status IN ('settled', 'closed_no_objection', 'dropped') THEN 0::bigint
                    ELSE coalesce(o.irregularity_amount_poisha, 0) END,
               o.comments
          FROM hr.audit_observations o
         WHERE o.register_kind = 'retired' AND o.status <> 'dropped') x
  LEFT JOIN hr.employees e ON e.id = x.employee_id
  LEFT JOIN hr.employment_statuses st ON st.id = e.current_status_id
  LEFT JOIN hr.offices ofc ON ofc.id = x.office_id
  LEFT JOIN hr.employee_names nm ON nm.employee_id = e.id AND nm.effective_from <= current_date
                                 AND (nm.effective_to IS NULL OR current_date < nm.effective_to)
 WHERE x.source = 'register' OR st.status_kind IN ('prl', 'separated');

-- =====================================================================================
-- Bangladesh Bank Audit Report (design disc.bb; spec 23 c): a monthly statement per
-- branch. The counts default from hr.bb_audit_report() and may be corrected.
-- =====================================================================================

CREATE TABLE hr.bb_audit_statements (
  id                        uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  office_id                 uuid        NOT NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  statement_month           DATE        NOT NULL CHECK (extract(day FROM statement_month) = 1),
  unsettled_fy_start_paras  INTEGER     NOT NULL DEFAULT 0 CHECK (unsettled_fy_start_paras >= 0),
  received_paras            INTEGER     NOT NULL DEFAULT 0 CHECK (received_paras >= 0),
  settled_paras             INTEGER     NOT NULL DEFAULT 0 CHECK (settled_paras >= 0),
  unsettled_month_end_paras INTEGER     NOT NULL DEFAULT 0 CHECK (unsettled_month_end_paras >= 0),
  comments                  TEXT        NULL,
  is_active                 BOOLEAN     NOT NULL DEFAULT true,
  created_by                uuid        NOT NULL DEFAULT hr.current_user_id()
                                        REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  created_at                timestamptz NOT NULL DEFAULT now(),
  updated_at                timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT bb_audit_statements_office_month_uq UNIQUE (office_id, statement_month)
);
CREATE INDEX bb_audit_statements_created_by_idx ON hr.bb_audit_statements (created_by);
CREATE INDEX bb_audit_statements_month_idx ON hr.bb_audit_statements (statement_month);
SELECT hr.attach_standard_triggers('hr.bb_audit_statements');

ALTER TABLE hr.bb_audit_statements ENABLE ROW LEVEL SECURITY;
CREATE POLICY owner_all ON hr.bb_audit_statements FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY bb_audit_statements_select ON hr.bb_audit_statements FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('audit_observations', 'view')) AND hr.can_see_office(office_id));
CREATE POLICY bb_audit_statements_insert ON hr.bb_audit_statements FOR INSERT TO rakub_app
  WITH CHECK ((SELECT hr.has_permission('audit_observations', 'create')) AND hr.can_see_office(office_id)
              AND created_by = (SELECT hr.current_user_id()));
CREATE POLICY bb_audit_statements_update ON hr.bb_audit_statements FOR UPDATE TO rakub_app
  USING ((SELECT hr.has_permission('audit_observations', 'edit')) AND hr.can_see_office(office_id))
  WITH CHECK ((SELECT hr.has_permission('audit_observations', 'edit')) AND hr.can_see_office(office_id));

GRANT SELECT, INSERT, UPDATE ON hr.bb_audit_statements TO rakub_app;
GRANT SELECT ON hr.bb_audit_statements TO rakub_report;

-- =====================================================================================
-- T.A. Bill (design sal.ta): one amount claimed. The draft bill gets one summary line
-- (other amount = the claim), so the claimed amount still comes from the lines.
-- =====================================================================================

CREATE FUNCTION hr.add_design_ta_bill(p_employee_id uuid, p_office_id uuid, p_purpose text,
                                      p_comments text, p_amount_poisha bigint)
RETURNS uuid
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_id     uuid;
  v_office text;
BEGIN
  IF p_amount_poisha IS NULL OR p_amount_poisha <= 0 THEN
    RAISE EXCEPTION 'Amount Claimed must be more than zero' USING ERRCODE = 'check_violation';
  END IF;
  INSERT INTO hr.ta_bills (employee_id, office_id, purpose, comments)
  VALUES (p_employee_id, p_office_id, coalesce(nullif(btrim(p_purpose), ''), 'T.A. bill'), p_comments)
  RETURNING id INTO v_id;
  SELECT o.name_en INTO v_office FROM hr.ta_bills b JOIN hr.offices o ON o.id = b.office_id WHERE b.id = v_id;
  INSERT INTO hr.ta_bill_lines (bill_id, journey_date, from_place, to_place, travel_mode, other_poisha, remarks)
  VALUES (v_id, current_date, coalesce(v_office, 'Office'), 'As per bill', 'other', p_amount_poisha,
          'Amount claimed');
  RETURN v_id;
END
$$;

GRANT EXECUTE ON FUNCTION hr.add_design_observation(text, uuid, uuid, text, date, text, text) TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.add_design_internal_audit(uuid, text, text, text, text, text) TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.add_design_ta_bill(uuid, uuid, text, text, bigint) TO rakub_app;

COMMIT;
