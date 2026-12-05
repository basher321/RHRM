-- 045_pds_fields.sql
-- Step 46: every field of the old system's Personal Data Sheet (PDS) has a place.
--   * hr.employee_pds_details: one row per employee, the PDS values that have no other place
--   * hr.employee_spouses, hr.employee_children (NID encrypted with app.enc_key)
--   * hr.legacy_career_records: the old system's transfer / promotion / reward / punishment /
--     lien rows as recorded (read-only history for the PDS)
--   * address parts, education session/roll/duration, training title/evaluation
--   * hr.reveal_pds_secret(kind, id): decrypts one value, checked and logged like the NID
-- UTF-8 without a byte-order mark.

BEGIN;

-- PDS details --------------------------------------------------------------------------

CREATE TABLE hr.employee_pds_details (
  id                          uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id                 uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  birth_place                 TEXT        NULL,
  passport_no                 TEXT        NULL,
  birth_certificate_no        TEXT        NULL,
  hobby                       TEXT        NULL,
  extra_curricular            TEXT        NULL,
  father_mobile               TEXT        NULL,
  mother_mobile               TEXT        NULL,
  office_mobile               TEXT        NULL,
  office_telephone            TEXT        NULL,
  office_email                TEXT        NULL,
  police_verification         TEXT        NULL CHECK (police_verification IN ('yes', 'no')),
  benevolent_no               TEXT        NULL,
  employment_category         TEXT        NULL,
  joining_designation_text    TEXT        NULL,
  joining_scale_text          TEXT        NULL,
  last_promotion_date         DATE        NULL,
  officer_promotion_date      DATE        NULL,
  pf_type                     TEXT        NULL,
  pf_rate_text                TEXT        NULL,
  present_scale_text          TEXT        NULL,
  present_basic_poisha        BIGINT      NULL CHECK (present_basic_poisha >= 0),
  last_increment_date         DATE        NULL,
  field_experience_years      SMALLINT    NULL CHECK (field_experience_years >= 0),
  surety_name                 TEXT        NULL,
  surety_address              TEXT        NULL,
  surety_amount_poisha        BIGINT      NULL CHECK (surety_amount_poisha >= 0),
  cash_security_account_enc   BYTEA       NULL,
  cash_security_account_last4 CHAR(4)     NULL,
  currency_code               CHAR(3)     NOT NULL DEFAULT 'BDT',
  study_permission_authority  TEXT        NULL,
  study_permission_ref_no     TEXT        NULL,
  study_permission_date       DATE        NULL,
  study_permission_course     TEXT        NULL,
  jaibb_text                  TEXT        NULL,
  jaibb_enrollment_no         TEXT        NULL,
  jaibb_roll_no               TEXT        NULL,
  jaibb_year_text             TEXT        NULL,
  jaibb_month_text            TEXT        NULL,
  daibb_text                  TEXT        NULL,
  daibb_enrollment_no         TEXT        NULL,
  daibb_roll_no               TEXT        NULL,
  daibb_year_text             TEXT        NULL,
  daibb_month_text            TEXT        NULL,
  created_at                  timestamptz NOT NULL DEFAULT now(),
  updated_at                  timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT employee_pds_details_employee_uq UNIQUE (employee_id)
);
SELECT hr.attach_standard_triggers('hr.employee_pds_details');

-- Spouses and children -------------------------------------------------------------------

CREATE TABLE hr.employee_spouses (
  id                   uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id          uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  name_en              TEXT        NOT NULL,
  gender               TEXT        NULL CHECK (gender IN ('male', 'female', 'third_gender')),
  father_name          TEXT        NULL,
  mother_name          TEXT        NULL,
  date_of_birth        DATE        NULL,
  relation             TEXT        NULL CHECK (relation IN ('wife', 'husband')),
  nid_enc              BYTEA       NULL,
  nid_last4            CHAR(4)     NULL,
  mobile               TEXT        NULL,
  address              TEXT        NULL,
  organisation         TEXT        NULL,
  organisation_address TEXT        NULL,
  designation_text     TEXT        NULL,
  created_at           timestamptz NOT NULL DEFAULT now(),
  updated_at           timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX employee_spouses_employee_id_idx ON hr.employee_spouses (employee_id);
SELECT hr.attach_standard_triggers('hr.employee_spouses');

CREATE TABLE hr.employee_children (
  id                   uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id          uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  name_en              TEXT        NOT NULL,
  gender               TEXT        NULL CHECK (gender IN ('male', 'female', 'third_gender')),
  nationality          TEXT        NULL,
  country_of_residence TEXT        NULL,
  nid_enc              BYTEA       NULL,
  nid_last4            CHAR(4)     NULL,
  birth_certificate_no TEXT        NULL,
  date_of_birth        DATE        NULL,
  is_disabled          BOOLEAN     NULL,
  last_qualification   TEXT        NULL,
  created_at           timestamptz NOT NULL DEFAULT now(),
  updated_at           timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX employee_children_employee_id_idx ON hr.employee_children (employee_id);
SELECT hr.attach_standard_triggers('hr.employee_children');

-- Old system's career rows as recorded ---------------------------------------------------

CREATE TABLE hr.legacy_career_records (
  id              uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id     uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  record_kind     TEXT        NOT NULL CHECK (record_kind IN ('transfer', 'promotion', 'reward', 'punishment', 'lien')),
  from_text       TEXT        NULL,
  to_text         TEXT        NULL,
  as_text         TEXT        NULL,
  event_date      DATE        NULL,
  release_date    DATE        NULL,
  release_ref_no  TEXT        NULL,
  joining_date    DATE        NULL,
  ref_no          TEXT        NULL,
  ref_date        DATE        NULL,
  authority_text  TEXT        NULL,
  cause_text      TEXT        NULL,
  description     TEXT        NULL,
  legacy_table    TEXT        NOT NULL,
  legacy_id       TEXT        NOT NULL,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT legacy_career_records_source_uq UNIQUE (legacy_table, legacy_id)
);
CREATE INDEX legacy_career_records_employee_id_idx ON hr.legacy_career_records (employee_id, record_kind, event_date);
SELECT hr.attach_standard_triggers('hr.legacy_career_records');

-- New columns ----------------------------------------------------------------------------

ALTER TABLE hr.employee_addresses
  ADD COLUMN village    TEXT NULL,
  ADD COLUMN house_no   TEXT NULL,
  ADD COLUMN road_block TEXT NULL,
  ADD COLUMN union_ward TEXT NULL;

ALTER TABLE hr.employee_education
  ADD COLUMN duration_years SMALLINT NULL CHECK (duration_years > 0),
  ADD COLUMN session_text   TEXT     NULL,
  ADD COLUMN exam_roll      TEXT     NULL;

ALTER TABLE hr.employee_external_trainings
  ADD COLUMN title_text      TEXT NULL,
  ADD COLUMN evaluation_text TEXT NULL;

-- Reveal one encrypted PDS value -----------------------------------------------------------

CREATE FUNCTION hr.reveal_pds_secret(p_kind text, p_id uuid)
RETURNS text
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_key      text;
  v_enc      bytea;
  v_employee uuid;
  v_clear    text;
BEGIN
  IF p_kind IS NULL OR p_kind NOT IN ('spouse_nid', 'child_nid', 'cash_security', 'salary_account') THEN
    RAISE EXCEPTION 'reveal_pds_secret: kind must be spouse_nid, child_nid, cash_security or salary_account'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF p_kind = 'spouse_nid' THEN
    SELECT s.nid_enc, s.employee_id INTO v_enc, v_employee FROM hr.employee_spouses s WHERE s.id = p_id;
  ELSIF p_kind = 'child_nid' THEN
    SELECT c.nid_enc, c.employee_id INTO v_enc, v_employee FROM hr.employee_children c WHERE c.id = p_id;
  ELSIF p_kind = 'cash_security' THEN
    SELECT d.cash_security_account_enc, d.employee_id INTO v_enc, v_employee
      FROM hr.employee_pds_details d WHERE d.id = p_id;
  ELSE
    SELECT b.account_no_enc, b.employee_id INTO v_enc, v_employee
      FROM hr.employee_bank_accounts b WHERE b.id = p_id;
  END IF;
  -- Same rule as the employee's own NID: the NID field must not be hidden for this user.
  IF v_employee IS NULL
     OR hr.field_access('employee_records', 'nid_enc') = 'hidden'
     OR NOT hr.can_see_employee(v_employee) THEN
    RAISE EXCEPTION 'reveal_pds_secret: not permitted'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  v_key := current_setting('app.enc_key', true);
  IF v_key IS NULL OR v_key = '' THEN
    RAISE EXCEPTION 'reveal_pds_secret: app.enc_key is not set'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF v_enc IS NULL THEN
    RETURN NULL;    -- nothing stored, nothing revealed
  END IF;

  v_clear := hr.pgp_sym_decrypt(v_enc, v_key);
  PERFORM hr.log_sensitive_reveal(v_employee, p_kind);
  RETURN v_clear;
END
$$;

-- Row-level security ---------------------------------------------------------------------

ALTER TABLE hr.employee_pds_details   ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_pds_details   FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_spouses       ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_spouses       FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_children      ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_children      FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.legacy_career_records  ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.legacy_career_records  FORCE ROW LEVEL SECURITY;

CREATE POLICY owner_all ON hr.employee_pds_details  TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.employee_spouses      TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.employee_children     TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.legacy_career_records TO rakub_owner USING (true) WITH CHECK (true);

-- Employee child pattern (033): the IN-subquery form lets the employee policy filter once.
CREATE POLICY employee_pds_details_select ON hr.employee_pds_details FOR SELECT TO rakub_app, rakub_report
  USING (employee_id IN (SELECT cse.id FROM hr.employees cse));
CREATE POLICY employee_pds_details_insert ON hr.employee_pds_details FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('employee_records', 'create')));
CREATE POLICY employee_pds_details_update ON hr.employee_pds_details FOR UPDATE TO rakub_app, rakub_report
  USING      (employee_id IN (SELECT cse.id FROM hr.employees cse) AND (SELECT hr.has_permission('employee_records', 'edit')))
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('employee_records', 'edit')));

CREATE POLICY employee_spouses_select ON hr.employee_spouses FOR SELECT TO rakub_app, rakub_report
  USING (employee_id IN (SELECT cse.id FROM hr.employees cse));
CREATE POLICY employee_spouses_insert ON hr.employee_spouses FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('employee_records', 'create')));
CREATE POLICY employee_spouses_update ON hr.employee_spouses FOR UPDATE TO rakub_app, rakub_report
  USING      (employee_id IN (SELECT cse.id FROM hr.employees cse) AND (SELECT hr.has_permission('employee_records', 'edit')))
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('employee_records', 'edit')));

CREATE POLICY employee_children_select ON hr.employee_children FOR SELECT TO rakub_app, rakub_report
  USING (employee_id IN (SELECT cse.id FROM hr.employees cse));
CREATE POLICY employee_children_insert ON hr.employee_children FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('employee_records', 'create')));
CREATE POLICY employee_children_update ON hr.employee_children FOR UPDATE TO rakub_app, rakub_report
  USING      (employee_id IN (SELECT cse.id FROM hr.employees cse) AND (SELECT hr.has_permission('employee_records', 'edit')))
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('employee_records', 'edit')));

CREATE POLICY legacy_career_records_select ON hr.legacy_career_records FOR SELECT TO rakub_app, rakub_report
  USING (employee_id IN (SELECT cse.id FROM hr.employees cse));
CREATE POLICY legacy_career_records_insert ON hr.legacy_career_records FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('employee_records', 'create')));

-- Grants -----------------------------------------------------------------------------------

-- The old system's career rows are history: the backend may add them (import) but not change them.
REVOKE UPDATE ON hr.legacy_career_records FROM rakub_app;
GRANT SELECT ON hr.employee_pds_details, hr.employee_spouses, hr.employee_children,
                hr.legacy_career_records TO rakub_report;
GRANT EXECUTE ON FUNCTION hr.reveal_pds_secret(text, uuid) TO rakub_app;

COMMIT;
