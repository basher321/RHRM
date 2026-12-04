-- 030_report_output.sql  (specs/41_report_output.md, Contract A)
-- Run as rakub_owner (via db/tools/migrate.ps1).
--
-- Report output in files: hr.report_runs gets a status and file columns (queued -> running
-- -> done / failed, set by the backend's background runner), letter runs (template_code,
-- record_id) and the csv format; hr.report_catalogue gets column labels; hr.letter_templates
-- lists the letters and certificates with the view that gives one row per record
-- (record_id). The letter views are security_invoker, so a user sees a letter's data only
-- for records row-level security lets them see. Parameters are seeded in
-- db/seed/030_report_settings.sql.

BEGIN;

-- =====================================================================================
-- hr.report_runs: status and file columns
-- =====================================================================================

ALTER TABLE hr.report_runs
  ADD COLUMN status        TEXT        NOT NULL DEFAULT 'done'
                             CHECK (status IN ('queued', 'running', 'done', 'failed')),
  ADD COLUMN error_text    TEXT        NULL,
  ADD COLUMN storage_key   TEXT        NULL,
  ADD COLUMN mime_type     TEXT        NULL,
  ADD COLUMN size_bytes    BIGINT      NULL CHECK (size_bytes >= 0),
  ADD COLUMN finished_at   timestamptz NULL,
  ADD COLUMN expires_at    timestamptz NULL,
  ADD COLUMN template_code TEXT        NULL,
  ADD COLUMN record_id     uuid        NULL;

ALTER TABLE hr.report_runs DROP CONSTRAINT report_runs_output_format_check;
ALTER TABLE hr.report_runs ADD CONSTRAINT report_runs_output_format_check
  CHECK (output_format IN ('screen', 'pdf', 'xlsx', 'docx', 'html', 'email', 'csv'));
ALTER TABLE hr.report_runs DROP CONSTRAINT report_runs_check;
ALTER TABLE hr.report_runs ADD CONSTRAINT report_runs_source_ck
  CHECK (num_nonnulls(report_code, saved_report_id, template_code) = 1);

CREATE INDEX report_runs_status_idx ON hr.report_runs (status) WHERE status IN ('queued', 'running');

ALTER TABLE hr.report_catalogue DROP CONSTRAINT report_catalogue_output_formats_check;
ALTER TABLE hr.report_catalogue ADD CONSTRAINT report_catalogue_output_formats_check
  CHECK (cardinality(output_formats) > 0
         AND output_formats <@ ARRAY['screen', 'pdf', 'xlsx', 'docx', 'html', 'csv']::text[]);
ALTER TABLE hr.report_catalogue ADD COLUMN column_labels jsonb NOT NULL DEFAULT '{}'
  CHECK (jsonb_typeof(column_labels) = 'object');

-- A run row is written once. Only the status and file columns change afterwards, and only
-- queued -> running -> done / failed (or queued -> failed when interrupted).
CREATE OR REPLACE FUNCTION hr.check_report_run() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_free text[] := ARRAY['status', 'error_text', 'storage_key', 'mime_type', 'size_bytes', 'finished_at',
                         'expires_at'];
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.status NOT IN ('queued', 'done') OR NEW.storage_key IS NOT NULL OR NEW.finished_at IS NOT NULL
       OR NEW.error_text IS NOT NULL THEN
      RAISE EXCEPTION 'A report run starts as queued (file) or done (screen), without file data'
        USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
  END IF;
  IF (to_jsonb(NEW) - v_free) IS DISTINCT FROM (to_jsonb(OLD) - v_free) THEN
    RAISE EXCEPTION 'Report run log rows never change (only status and file columns)'
      USING ERRCODE = 'check_violation';
  END IF;
  IF NOT (OLD.status || '>' || NEW.status) IN ('queued>running', 'queued>failed', 'running>running',
                                               'running>done', 'running>failed') THEN
    RAISE EXCEPTION 'A report run cannot go from % to %', OLD.status, NEW.status
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

DROP TRIGGER trg_20_report_run ON hr.report_runs;
CREATE TRIGGER trg_20_report_run BEFORE INSERT OR UPDATE ON hr.report_runs
  FOR EACH ROW EXECUTE FUNCTION hr.check_report_run();

-- The requesting user updates their own runs (the background runner works as that user).
GRANT UPDATE (status, error_text, storage_key, mime_type, size_bytes, finished_at, expires_at)
  ON hr.report_runs TO rakub_app;
CREATE POLICY report_runs_update ON hr.report_runs FOR UPDATE TO rakub_app, rakub_report
  USING (user_id = hr.current_user_id())
  WITH CHECK (user_id = hr.current_user_id());

-- A queued file run (report, saved ad-hoc report or letter); returns the stamp data.
CREATE FUNCTION hr.queue_report_run(p_report_code text, p_saved_report_id uuid, p_template_code text,
                                    p_record_id uuid, p_parameters jsonb, p_output_format text)
RETURNS TABLE (run_id uuid, operator_id text, operator_name text, run_at_local text)
LANGUAGE plpgsql SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_id uuid;
  v_at timestamptz;
BEGIN
  INSERT INTO hr.report_runs (report_code, saved_report_id, template_code, record_id, parameters,
                              output_format, status)
  VALUES (p_report_code, p_saved_report_id, p_template_code, p_record_id, coalesce(p_parameters, '{}'::jsonb),
          p_output_format, 'queued')
  RETURNING id, run_at INTO v_id, v_at;
  SELECT u.username, u.display_name INTO operator_id, operator_name FROM hr.app_users u
   WHERE u.id = hr.current_user_id();
  run_id       := v_id;
  run_at_local := to_char(v_at AT TIME ZONE 'Asia/Dhaka', 'DD-Mon-YYYY HH24:MI');
  RETURN NEXT;
END
$$;

-- At start-up: runs left queued or running for more than 30 minutes failed ('interrupted').
-- Owner function: it works on every user's runs and changes nothing else.
CREATE FUNCTION hr.fail_interrupted_report_runs() RETURNS integer
LANGUAGE sql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  WITH x AS (
    UPDATE hr.report_runs SET status = 'failed', error_text = 'interrupted', finished_at = now()
     WHERE status IN ('queued', 'running') AND run_at < now() - interval '30 minutes'
    RETURNING 1)
  SELECT count(*)::integer FROM x
$$;

-- =====================================================================================
-- Letters and certificates
-- =====================================================================================

CREATE TABLE hr.letter_templates (
  id            uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  template_code TEXT        NOT NULL UNIQUE CHECK (template_code ~ '^[a-z][a-z0-9_]*$'),
  name_en       TEXT        NOT NULL,
  source_kind   TEXT        NOT NULL CHECK (source_kind IN ('view', 'function')),
  source_object TEXT        NOT NULL,          -- a view in hr with a record_id column
  resource_code TEXT        NOT NULL REFERENCES hr.resources (resource_code) ON DELETE RESTRICT,
  is_active     BOOLEAN     NOT NULL DEFAULT true,
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX letter_templates_resource_code_idx ON hr.letter_templates (resource_code);
SELECT hr.attach_standard_triggers('hr.letter_templates');

ALTER TABLE hr.report_runs ADD CONSTRAINT report_runs_template_code_fk
  FOREIGN KEY (template_code) REFERENCES hr.letter_templates (template_code) ON DELETE RESTRICT;
CREATE INDEX report_runs_template_code_idx ON hr.report_runs (template_code);

ALTER TABLE hr.letter_templates ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.letter_templates FORCE ROW LEVEL SECURITY;
CREATE POLICY owner_all ON hr.letter_templates FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY letter_templates_select ON hr.letter_templates FOR SELECT TO rakub_app, rakub_report
  USING (true);
REVOKE INSERT, UPDATE ON hr.letter_templates FROM rakub_app;

-- Letter sources: one row per record (record_id), with the employee's current name.

CREATE VIEW hr.v_letter_appointment WITH (security_invoker = true) AS
SELECT a.id AS record_id, a.order_no, a.order_date, a.candidate_name_en, a.candidate_name_bn, a.father_name_en,
       a.address_text, a.join_by_date, a.status, o.name_en AS office_name_en, d.name_en AS designation_name_en,
       p.name_en AS post_name_en
  FROM hr.appointments a
  JOIN hr.offices o           ON o.id = a.office_id
  LEFT JOIN hr.designations d ON d.id = a.designation_id
  LEFT JOIN hr.posts p        ON p.id = a.post_id;

CREATE VIEW hr.v_letter_transfer WITH (security_invoker = true) AS
SELECT t.id AS record_id, t.order_no, t.order_date, t.release_date, t.reason, t.status, e.employee_no,
       (SELECT n.name_en FROM hr.employee_names n WHERE n.employee_id = e.id AND n.effective_to IS NULL
         ORDER BY n.effective_from DESC LIMIT 1) AS employee_name_en,
       fo.name_en AS from_office_name_en, fd.name_en AS from_designation_name_en,
       tof.name_en AS to_office_name_en, td.name_en AS to_designation_name_en, tp.name_en AS to_post_name_en
  FROM hr.transfer_orders t
  JOIN hr.employees e          ON e.id = t.employee_id
  LEFT JOIN hr.offices fo      ON fo.id = t.from_office_id
  LEFT JOIN hr.designations fd ON fd.id = t.from_designation_id
  LEFT JOIN hr.offices tof     ON tof.id = t.to_office_id
  LEFT JOIN hr.designations td ON td.id = t.to_designation_id
  LEFT JOIN hr.posts tp        ON tp.id = t.to_post_id;

CREATE VIEW hr.v_letter_promotion WITH (security_invoker = true) AS
SELECT t.id AS record_id, t.order_no, t.order_date, t.promotion_effective_date, t.release_date, t.status,
       e.employee_no,
       (SELECT n.name_en FROM hr.employee_names n WHERE n.employee_id = e.id AND n.effective_to IS NULL
         ORDER BY n.effective_from DESC LIMIT 1) AS employee_name_en,
       fd.name_en AS from_designation_name_en, td.name_en AS to_designation_name_en,
       tof.name_en AS to_office_name_en, tp.name_en AS to_post_name_en
  FROM hr.promotion_orders t
  JOIN hr.employees e          ON e.id = t.employee_id
  LEFT JOIN hr.designations fd ON fd.id = t.from_designation_id
  LEFT JOIN hr.designations td ON td.id = t.to_designation_id
  LEFT JOIN hr.offices tof     ON tof.id = t.to_office_id
  LEFT JOIN hr.posts tp        ON tp.id = t.to_post_id;

CREATE VIEW hr.v_letter_prl WITH (security_invoker = true) AS
SELECT s.id AS record_id, s.despatch_no, s.despatch_date, s.prl_from, s.prl_to, s.status, e.employee_no,
       (SELECT n.name_en FROM hr.employee_names n WHERE n.employee_id = e.id AND n.effective_to IS NULL
         ORDER BY n.effective_from DESC LIMIT 1) AS employee_name_en,
       e.date_of_birth, e.joining_date, d.name_en AS designation_name_en, o.name_en AS office_name_en
  FROM hr.prl_sanctions s
  JOIN hr.employees e         ON e.id = s.employee_id
  LEFT JOIN hr.designations d ON d.id = s.last_designation_id
  LEFT JOIN hr.offices o      ON o.id = s.last_office_id;

CREATE VIEW hr.v_letter_pf_final WITH (security_invoker = true) AS
SELECT f.id AS record_id, f.settlement_date, f.reason, f.balance_poisha, f.interest_to_date_poisha,
       f.outstanding_advance_poisha, f.liability_poisha, f.net_payable_poisha, f.payee_kind, f.status,
       a.index_no, e.employee_no,
       (SELECT n.name_en FROM hr.employee_names n WHERE n.employee_id = e.id AND n.effective_to IS NULL
         ORDER BY n.effective_from DESC LIMIT 1) AS employee_name_en
  FROM hr.pf_final_settlements f
  JOIN hr.pf_accounts a ON a.id = f.account_id
  JOIN hr.employees e   ON e.id = a.employee_id;

CREATE VIEW hr.v_letter_loan_sanction WITH (security_invoker = true) AS
SELECT v.loan_id AS record_id, v.* FROM hr.v_loan_sanction_letter v;

CREATE VIEW hr.v_letter_experience WITH (security_invoker = true) AS
SELECT v.employee_id AS record_id, v.* FROM hr.v_experience_certificate v;

CREATE VIEW hr.v_letter_pay WITH (security_invoker = true) AS
SELECT v.fixation_id AS record_id, v.* FROM hr.v_pay_letter_data v;

CREATE VIEW hr.v_letter_training_order WITH (security_invoker = true) AS
SELECT b.id AS record_id, b.batch_code, b.venue, b.start_date, b.end_date, b.order_no, b.order_date, b.status,
       c.title_en AS course_title_en, i.name_en AS institute_name_en, i.address AS institute_address,
       coalesce((SELECT jsonb_agg(jsonb_build_object(
                          'employee_no', e.employee_no,
                          'name_en', (SELECT n.name_en FROM hr.employee_names n WHERE n.employee_id = e.id
                                         AND n.effective_to IS NULL ORDER BY n.effective_from DESC LIMIT 1),
                          'designation', d.name_en, 'office', o.name_en) ORDER BY e.employee_no)
                   FROM hr.training_nominations tn
                   JOIN hr.employees e    ON e.id = tn.employee_id
                   JOIN hr.designations d ON d.id = tn.designation_id
                   JOIN hr.offices o      ON o.id = tn.office_id
                  WHERE tn.batch_id = b.id AND tn.status IN ('confirmed', 'released', 'attended', 'completed')),
                '[]'::jsonb) AS nominees
  FROM hr.training_batches b
  JOIN hr.training_courses c    ON c.id = b.course_id
  JOIN hr.training_institutes i ON i.id = b.institute_id;

CREATE VIEW hr.v_letter_training_nomination WITH (security_invoker = true) AS
SELECT tn.id AS record_id, tn.status, tn.release_date, tn.completed_on, tn.certificate_no, tn.result_text,
       e.employee_no,
       (SELECT n.name_en FROM hr.employee_names n WHERE n.employee_id = e.id AND n.effective_to IS NULL
         ORDER BY n.effective_from DESC LIMIT 1) AS employee_name_en,
       d.name_en AS designation_name_en, o.name_en AS office_name_en, b.batch_code, b.venue, b.start_date,
       b.end_date, b.order_no, b.order_date, c.title_en AS course_title_en, i.name_en AS institute_name_en
  FROM hr.training_nominations tn
  JOIN hr.employees e           ON e.id = tn.employee_id
  JOIN hr.designations d        ON d.id = tn.designation_id
  JOIN hr.offices o             ON o.id = tn.office_id
  JOIN hr.training_batches b    ON b.id = tn.batch_id
  JOIN hr.training_courses c    ON c.id = b.course_id
  JOIN hr.training_institutes i ON i.id = b.institute_id;

CREATE VIEW hr.v_letter_show_cause WITH (security_invoker = true) AS
SELECT s.id AS record_id, s.show_cause_no, s.subject, s.details, s.issue_date, s.reply_due_date, s.status,
       e.employee_no,
       (SELECT n.name_en FROM hr.employee_names n WHERE n.employee_id = e.id AND n.effective_to IS NULL
         ORDER BY n.effective_from DESC LIMIT 1) AS employee_name_en,
       o.name_en AS office_name_en
  FROM hr.show_causes s
  JOIN hr.employees e    ON e.id = s.to_employee_id
  LEFT JOIN hr.offices o ON o.id = s.to_office_id;

CREATE VIEW hr.v_letter_payslip WITH (security_invoker = true) AS
SELECT re.id AS record_id, re.run_id, re.employee_id, r.run_no, r.status AS run_status, c.period_key,
       c.period_start, c.period_end, c.pay_date, e.employee_no,
       (SELECT n.name_en FROM hr.employee_names n WHERE n.employee_id = e.id AND n.effective_to IS NULL
         ORDER BY n.effective_from DESC LIMIT 1) AS employee_name_en,
       d.name_en AS designation_name_en, o.name_en AS office_name_en, re.bank_last4, re.held, re.hold_reason,
       re.gross_poisha, re.deductions_poisha, re.net_poisha,
       coalesce((SELECT jsonb_agg(jsonb_build_object('name_en', pc.name_en, 'kind', pc.component_kind,
                                                     'amount_poisha', l.amount_poisha)
                                  ORDER BY pc.payslip_order, pc.component_code)
                   FROM hr.pay_run_lines l JOIN hr.pay_components pc ON pc.id = l.component_id
                  WHERE l.run_employee_id = re.id AND pc.component_kind IN ('earning', 'deduction')),
                '[]'::jsonb) AS lines
  FROM hr.pay_run_employees re
  JOIN hr.pay_runs r          ON r.id = re.run_id
  JOIN hr.pay_calendars c     ON c.id = r.calendar_id
  JOIN hr.employees e         ON e.id = re.employee_id
  LEFT JOIN hr.designations d ON d.id = re.designation_id
  LEFT JOIN hr.offices o      ON o.id = re.office_id;

CREATE VIEW hr.v_letter_tax_certificate WITH (security_invoker = true) AS
SELECT v.employee_id AS record_id, v.* FROM hr.v_yearly_tax_certificate v;

REVOKE INSERT, UPDATE ON
  hr.v_letter_appointment, hr.v_letter_transfer, hr.v_letter_promotion, hr.v_letter_prl, hr.v_letter_pf_final,
  hr.v_letter_loan_sanction, hr.v_letter_experience, hr.v_letter_pay, hr.v_letter_training_order,
  hr.v_letter_training_nomination, hr.v_letter_show_cause, hr.v_letter_payslip, hr.v_letter_tax_certificate
  FROM rakub_app;
GRANT SELECT ON
  hr.v_letter_appointment, hr.v_letter_transfer, hr.v_letter_promotion, hr.v_letter_prl, hr.v_letter_pf_final,
  hr.v_letter_loan_sanction, hr.v_letter_experience, hr.v_letter_pay, hr.v_letter_training_order,
  hr.v_letter_training_nomination, hr.v_letter_show_cause, hr.v_letter_payslip, hr.v_letter_tax_certificate
  TO rakub_app, rakub_report;

REVOKE ALL ON FUNCTION hr.queue_report_run(text, uuid, text, uuid, jsonb, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION hr.queue_report_run(text, uuid, text, uuid, jsonb, text) TO rakub_app;
REVOKE ALL ON FUNCTION hr.fail_interrupted_report_runs() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION hr.fail_interrupted_report_runs() TO rakub_app;

SELECT hr.assert_rls_conventions();

COMMIT;
