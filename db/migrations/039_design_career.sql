-- 039_design_career.sql  (design conformance: Service Book, Nominees, Transfer and Posting,
-- Promotion and ACR screens of HRMS_TECHNICAL.html; field lists of the spec, Annex-II 3-7)
-- Run as rakub_owner (via db/tools/migrate.ps1).

BEGIN;

-- =====================================================================================
-- Service Book Entry: the design's fields (spec 3 a-l)
-- =====================================================================================

ALTER TABLE hr.service_book_legacy
  ALTER COLUMN particulars DROP NOT NULL,
  ADD COLUMN appointment_date     DATE    NULL,
  ADD COLUMN grade_text           TEXT    NULL,
  ADD COLUMN pay_scale_text       TEXT    NULL,
  ADD COLUMN basic_poisha         BIGINT  NULL CHECK (basic_poisha >= 0),
  ADD COLUMN currency_code        CHAR(3) NOT NULL DEFAULT 'BDT',
  ADD COLUMN suspension_days      INTEGER NULL CHECK (suspension_days >= 0),
  ADD COLUMN charge_sheet_text    TEXT    NULL,
  ADD COLUMN charge_decision_text TEXT    NULL,
  ADD COLUMN termination_date     DATE    NULL,
  ADD COLUMN termination_reason   TEXT    NULL;

-- =====================================================================================
-- Nominees: one row per nominee as in the design (spec 7 a). The design asks for the
-- nominee's age, not the date of birth.
-- =====================================================================================

ALTER TABLE hr.nominees
  ALTER COLUMN date_of_birth DROP NOT NULL,
  ADD COLUMN age_years SMALLINT NULL CHECK (age_years BETWEEN 0 AND 150),
  ADD CONSTRAINT nominees_age_or_dob_ck CHECK (date_of_birth IS NOT NULL OR age_years IS NOT NULL);

-- Adds a nominee to the employee's draft declaration for the scheme (a new draft when there
-- is none). The relation is free text in the design: a known word is kept as the relation,
-- anything else is 'other'. The ID number (NID, SSC or birth certificate no.) is stored
-- encrypted through hr.set_nominee_id (needs app.enc_key). Row-level security applies.
CREATE FUNCTION hr.add_design_nominee(p_employee_id uuid, p_scheme_id uuid, p_name text, p_relation text,
                                      p_age smallint, p_share_bps integer, p_id_number text, p_comments text)
RETURNS uuid
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_decl     uuid;
  v_id       uuid;
  v_rel      text := lower(btrim(coalesce(p_relation, '')));
  v_known    text[] := ARRAY['wife', 'husband', 'son', 'daughter', 'father', 'mother', 'brother', 'sister',
                             'grandson', 'granddaughter'];
  v_digits   text := regexp_replace(coalesce(p_id_number, ''), '\D', '', 'g');
  v_kind     text;
BEGIN
  IF v_rel = '' THEN
    RAISE EXCEPTION 'Relation to Nominee is required' USING ERRCODE = 'not_null_violation';
  END IF;
  SELECT d.id INTO v_decl FROM hr.nominee_declarations d
   WHERE d.employee_id = p_employee_id AND d.scheme_id = p_scheme_id AND d.status = 'draft'
   ORDER BY d.created_at DESC LIMIT 1;
  IF v_decl IS NULL THEN
    INSERT INTO hr.nominee_declarations (employee_id, scheme_id, declaration_date, effective_from)
    VALUES (p_employee_id, p_scheme_id, current_date, current_date)
    RETURNING id INTO v_decl;
  END IF;
  v_kind := CASE WHEN btrim(coalesce(p_id_number, '')) = '' THEN 'none'
                 WHEN length(v_digits) IN (10, 13) THEN 'nid'
                 WHEN length(v_digits) = 17 THEN 'birth_certificate'
                 ELSE 'ssc' END;
  INSERT INTO hr.nominees (declaration_id, name_en, relation, relation_other, age_years, share_bps, id_kind,
                           comments, sort_order)
  VALUES (v_decl, p_name,
          CASE WHEN v_rel = ANY (v_known) THEN v_rel ELSE 'other' END,
          CASE WHEN v_rel = ANY (v_known) THEN NULL ELSE btrim(p_relation) END,
          p_age, p_share_bps, v_kind, p_comments,
          (SELECT coalesce(max(n.sort_order), 0) + 1 FROM hr.nominees n WHERE n.declaration_id = v_decl))
  RETURNING id INTO v_id;
  IF v_kind <> 'none' THEN
    PERFORM hr.set_nominee_id(v_id, btrim(p_id_number));
  END IF;
  RETURN v_id;
END
$$;

-- Submit / verify / reject from a nominee row act on its declaration.
CREATE FUNCTION hr.nominee_declaration_step(p_nominee_id uuid, p_status text, p_reason text DEFAULT NULL)
RETURNS void
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
BEGIN
  UPDATE hr.nominee_declarations d
     SET status = p_status,
         reject_reason = CASE WHEN p_status = 'rejected' THEN p_reason ELSE d.reject_reason END
   WHERE d.id = (SELECT n.declaration_id FROM hr.nominees n WHERE n.id = p_nominee_id);
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Nominee % not found or not permitted', p_nominee_id USING ERRCODE = 'insufficient_privilege';
  END IF;
END
$$;

-- =====================================================================================
-- Stay / Cancel Transfer Order: the action date (spec 4 c)
-- =====================================================================================

ALTER TABLE hr.transfer_orders ADD COLUMN action_date DATE NULL;

-- =====================================================================================
-- December / June Promotion: one row per employee (the design). The cycle of the month,
-- year and designations is found or opened automatically.
-- =====================================================================================

CREATE FUNCTION hr.add_design_promotion_candidate(p_employee_id uuid, p_month smallint, p_year smallint,
                                                  p_to_designation_id uuid, p_result text, p_remarks text)
RETURNS uuid
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_from   uuid;
  v_since  date;
  v_cycle  uuid;
  v_elig   date;
  v_id     uuid;
BEGIN
  IF p_month NOT IN (6, 12) THEN
    RAISE EXCEPTION 'Promotion Cycle must be June or December' USING ERRCODE = 'check_violation';
  END IF;
  SELECT p.designation_id INTO v_from FROM hr.employee_postings p
   WHERE p.employee_id = p_employee_id AND p.effective_from <= current_date
     AND (p.effective_to IS NULL OR current_date < p.effective_to);
  IF v_from IS NULL THEN
    RAISE EXCEPTION 'The employee has no current designation' USING ERRCODE = 'check_violation';
  END IF;
  IF p_to_designation_id IS NULL THEN
    RAISE EXCEPTION 'Proposed Designation is required' USING ERRCODE = 'not_null_violation';
  END IF;
  SELECT min(p.effective_from) INTO v_since FROM hr.employee_postings p
   WHERE p.employee_id = p_employee_id AND p.designation_id = v_from;
  v_elig := (make_date(p_year, p_month, 1) + interval '1 month' - interval '1 day')::date;

  SELECT c.id INTO v_cycle FROM hr.promotion_cycles c
   WHERE c.cycle_year = p_year AND c.cycle_month = p_month
     AND c.from_designation_id = v_from AND c.to_designation_id = p_to_designation_id
     AND c.status IN ('draft', 'open');
  IF v_cycle IS NULL THEN
    INSERT INTO hr.promotion_cycles (cycle_code, cycle_year, cycle_month, from_designation_id, to_designation_id,
                                     eligibility_date, min_years_in_designation, vacancies_count, status)
    SELECT p_year || '-' || CASE p_month WHEN 6 THEN 'JUN' ELSE 'DEC' END || '-' || upper(d.short_name),
           p_year, p_month, v_from, p_to_designation_id, v_elig, 0, 0, 'open'
      FROM hr.designations d WHERE d.id = p_to_designation_id
    RETURNING id INTO v_cycle;
  END IF;

  INSERT INTO hr.promotion_candidates (cycle_id, employee_id, designation_since, years_in_designation_x100,
                                       seniority_rank, result, remarks)
  VALUES (v_cycle, p_employee_id, coalesce(v_since, current_date),
          greatest(0, ((v_elig - coalesce(v_since, current_date)) * 100 / 365))::integer,
          (SELECT coalesce(max(x.seniority_rank), 0) + 1 FROM hr.promotion_candidates x WHERE x.cycle_id = v_cycle),
          coalesce(p_result, 'pending'), p_remarks)
  RETURNING id INTO v_id;
  RETURN v_id;
END
$$;

-- =====================================================================================
-- Vacant Post (spec 5 b) and Information Sheet (spec 5 c): registers kept by HR
-- =====================================================================================

CREATE TABLE hr.vacant_posts (
  id             uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  designation_id uuid        NOT NULL REFERENCES hr.designations (id) ON DELETE RESTRICT,
  office_id      uuid        NOT NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  vacant_since   DATE        NULL,
  comments       TEXT        NULL,
  is_active      BOOLEAN     NOT NULL DEFAULT true,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX vacant_posts_designation_id_idx ON hr.vacant_posts (designation_id);
CREATE INDEX vacant_posts_office_id_idx ON hr.vacant_posts (office_id);
SELECT hr.attach_standard_triggers('hr.vacant_posts');

ALTER TABLE hr.vacant_posts ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.vacant_posts FORCE ROW LEVEL SECURITY;
CREATE POLICY owner_all ON hr.vacant_posts FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY vacant_posts_select ON hr.vacant_posts FOR SELECT TO rakub_app, rakub_report
  USING (hr.can_see_office(office_id) AND (SELECT hr.has_permission('promotions', 'view')));
CREATE POLICY vacant_posts_insert ON hr.vacant_posts FOR INSERT TO rakub_app
  WITH CHECK (hr.can_see_office(office_id) AND (SELECT hr.has_permission('promotions', 'create')));
CREATE POLICY vacant_posts_update ON hr.vacant_posts FOR UPDATE TO rakub_app
  USING      (hr.can_see_office(office_id) AND (SELECT hr.has_permission('promotions', 'edit')))
  WITH CHECK (hr.can_see_office(office_id) AND (SELECT hr.has_permission('promotions', 'edit')));

CREATE TABLE hr.promotion_info_sheets (
  id          uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  comments    TEXT        NULL,
  is_active   BOOLEAN     NOT NULL DEFAULT true,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX promotion_info_sheets_employee_id_idx ON hr.promotion_info_sheets (employee_id);
SELECT hr.attach_standard_triggers('hr.promotion_info_sheets');

ALTER TABLE hr.promotion_info_sheets ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.promotion_info_sheets FORCE ROW LEVEL SECURITY;
CREATE POLICY owner_all ON hr.promotion_info_sheets FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY promotion_info_sheets_select ON hr.promotion_info_sheets FOR SELECT TO rakub_app, rakub_report
  USING (employee_id IN (SELECT id FROM hr.employees) AND (SELECT hr.has_permission('promotions', 'view')));
CREATE POLICY promotion_info_sheets_insert ON hr.promotion_info_sheets FOR INSERT TO rakub_app
  WITH CHECK (employee_id IN (SELECT id FROM hr.employees) AND (SELECT hr.has_permission('promotions', 'create')));
CREATE POLICY promotion_info_sheets_update ON hr.promotion_info_sheets FOR UPDATE TO rakub_app
  USING      (employee_id IN (SELECT id FROM hr.employees) AND (SELECT hr.has_permission('promotions', 'edit')))
  WITH CHECK (employee_id IN (SELECT id FROM hr.employees) AND (SELECT hr.has_permission('promotions', 'edit')));

-- =====================================================================================
-- ACR Record: Comments (design); Rater ID Replacement by employee (design)
-- =====================================================================================

ALTER TABLE hr.acrs ADD COLUMN comments TEXT NULL;

-- Replaces the rater of the employee's latest open ACR (the design's form names the
-- employee and the new rater, not the ACR).
CREATE FUNCTION hr.replace_rater_for_employee(p_employee_id uuid, p_new_employee_id uuid, p_reason text)
RETURNS uuid
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_acr uuid;
BEGIN
  SELECT a.id INTO v_acr FROM hr.acrs a
   WHERE a.employee_id = p_employee_id AND a.status NOT IN ('final', 'cancelled')
   ORDER BY a.acr_year DESC, a.created_at DESC LIMIT 1;
  IF v_acr IS NULL THEN
    RAISE EXCEPTION 'The employee has no open ACR' USING ERRCODE = 'check_violation';
  END IF;
  PERFORM hr.replace_acr_rater(v_acr, 'rater', p_new_employee_id,
                               coalesce(nullif(btrim(p_reason), ''), 'Rater replaced'));
  RETURN (SELECT c.id FROM hr.acr_rater_changes c WHERE c.acr_id = v_acr ORDER BY c.created_at DESC, c.id DESC LIMIT 1);
END
$$;

GRANT EXECUTE ON FUNCTION hr.add_design_nominee(uuid, uuid, text, text, smallint, integer, text, text) TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.nominee_declaration_step(uuid, text, text) TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.add_design_promotion_candidate(uuid, smallint, smallint, uuid, text, text) TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.replace_rater_for_employee(uuid, uuid, text) TO rakub_app;

SELECT hr.assert_rls_conventions();

COMMIT;
