-- 006_employee_core.sql  (specs/05_db_employee_core.md; numbered 006 because 005 is
-- 005_security)
-- Run as rakub_owner (via db/tools/migrate.ps1).
-- Employee master record (M01): effective-dated names, addresses, postings, status and
-- class; quotas; documents; encrypted identity numbers with a reveal log; automatic PRL
-- and retirement dates; the Personal File No.; office-based row-level security.
--
-- History periods follow CLAUDE.md: daterange(effective_from, effective_to, '[)'), so
-- effective_to is exclusive (a closed row ends on the day the next row starts) and a
-- row is valid on d when effective_from <= d AND (effective_to IS NULL OR d < effective_to).
--
-- Row-level security and recursion
--   RLS is ENABLED and FORCED on the 9 tables below. rakub_owner is NOBYPASSRLS, so each
--   has an owner_all policy for rakub_owner (migrations, sample seed, SECURITY DEFINER
--   functions). Every other policy is for rakub_app.
--   employees policy -> hr.current_employee_id() reads app_users (its policies only call
--   the SECURITY DEFINER helpers from step 04) -> nothing reads employees again.
--   Child-table policies -> hr.can_see_employee() reads employees -> the employees
--   policy never reads a child table. No policy reads its own table.

BEGIN;

-- Employees ---------------------------------------------------------------------------

CREATE TABLE hr.employees (
  id                     uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_no            TEXT        NOT NULL UNIQUE,     -- RAKUB staff ID, entered by HR
  personal_file_no       TEXT        NOT NULL UNIQUE,     -- built by trigger when not given
  file_post_code         CHAR(4)     NOT NULL CHECK (file_post_code ~ '^[0-9]{4}$'),
  date_of_birth          DATE        NOT NULL,
  dob_source             TEXT        NOT NULL CHECK (dob_source IN ('ssc', 'class_viii', 'nid')),
  dob_as_per_nid         DATE        NULL,
  gender                 TEXT        NOT NULL CHECK (gender IN ('male', 'female', 'third_gender')),
  religion_id            uuid        NULL REFERENCES hr.religions (id) ON DELETE RESTRICT,
  blood_group            TEXT        NULL
                           CHECK (blood_group IN ('A+', 'A-', 'B+', 'B-', 'AB+', 'AB-', 'O+', 'O-')),
  marital_status         TEXT        NOT NULL DEFAULT 'single'
                           CHECK (marital_status IN ('single', 'married', 'widowed', 'divorced', 'separated')),
  marriage_date          DATE        NULL,
  home_district_id       uuid        NULL REFERENCES hr.geo_districts (id) ON DELETE RESTRICT,
  nationality            TEXT        NOT NULL DEFAULT 'Bangladeshi',
  nid_enc                BYTEA       NULL,
  nid_last4              CHAR(4)     NULL,
  etin_enc               BYTEA       NULL,
  etin_last4             CHAR(4)     NULL,
  email                  TEXT        NULL,
  mobile                 TEXT        NULL,
  emergency_mobile       TEXT        NULL,
  languages              TEXT[]      NOT NULL DEFAULT '{}',
  joining_date           DATE        NOT NULL,            -- first joining at RAKUB
  appointed_office_id    uuid        NOT NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  confirmation_date      DATE        NULL,
  prl_start_date         DATE        NOT NULL,            -- set by trigger
  retirement_date        DATE        NOT NULL,            -- set by trigger
  current_office_id      uuid        NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  current_department_id  uuid        NULL REFERENCES hr.departments (id) ON DELETE RESTRICT,
  current_designation_id uuid        NULL REFERENCES hr.designations (id) ON DELETE RESTRICT,
  current_post_id        uuid        NULL REFERENCES hr.posts (id) ON DELETE RESTRICT,
  current_status_id      uuid        NULL REFERENCES hr.employment_statuses (id) ON DELETE RESTRICT,
  current_class_id       uuid        NULL REFERENCES hr.employee_classes (id) ON DELETE RESTRICT,
  photo_document_id      uuid        NULL,                -- FK added after hr.documents
  signature_document_id  uuid        NULL,                -- FK added after hr.documents
  is_sample              BOOLEAN     NOT NULL DEFAULT false,
  created_at             timestamptz NOT NULL DEFAULT now(),
  updated_at             timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT employees_dob_before_joining_ck CHECK (date_of_birth < joining_date),
  CONSTRAINT employees_min_age_at_joining_ck CHECK (joining_date >= date_of_birth + interval '18 years'),
  CONSTRAINT employees_marriage_date_ck      CHECK (marriage_date IS NULL OR marital_status <> 'single'),
  CONSTRAINT employees_joining_not_future_ck CHECK (joining_date <= current_date + 90)
);

-- Indexes listed in the spec.
CREATE INDEX employees_current_office_id_idx      ON hr.employees (current_office_id);
CREATE INDEX employees_current_designation_id_idx ON hr.employees (current_designation_id);
CREATE INDEX employees_current_status_id_idx      ON hr.employees (current_status_id);
CREATE INDEX employees_date_of_birth_idx          ON hr.employees (date_of_birth);
CREATE INDEX employees_prl_start_date_idx         ON hr.employees (prl_start_date);
CREATE INDEX employees_employee_no_trgm_idx       ON hr.employees USING gin (employee_no hr.gin_trgm_ops);
CREATE INDEX employees_personal_file_no_trgm_idx  ON hr.employees USING gin (personal_file_no hr.gin_trgm_ops);
-- Remaining foreign keys (CLAUDE.md: index every foreign key).
CREATE INDEX employees_religion_id_idx            ON hr.employees (religion_id);
CREATE INDEX employees_home_district_id_idx       ON hr.employees (home_district_id);
CREATE INDEX employees_appointed_office_id_idx    ON hr.employees (appointed_office_id);
CREATE INDEX employees_current_department_id_idx  ON hr.employees (current_department_id);
CREATE INDEX employees_current_post_id_idx        ON hr.employees (current_post_id);
CREATE INDEX employees_current_class_id_idx       ON hr.employees (current_class_id);
CREATE INDEX employees_photo_document_id_idx      ON hr.employees (photo_document_id);
CREATE INDEX employees_signature_document_id_idx  ON hr.employees (signature_document_id);

SELECT hr.attach_standard_triggers('hr.employees');

-- Names (effective-dated, key: employee_id) ------------------------------------------

CREATE TABLE hr.employee_names (
  id             uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id    uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  name_en        TEXT        NOT NULL,
  name_bn        TEXT        NULL,
  first_name_en  TEXT        NULL,
  middle_name_en TEXT        NULL,
  last_name_en   TEXT        NULL,
  father_name_en TEXT        NOT NULL,
  father_name_bn TEXT        NULL,
  mother_name_en TEXT        NOT NULL,
  mother_name_bn TEXT        NULL,
  spouse_name_en TEXT        NULL,
  spouse_name_bn TEXT        NULL,
  change_reason  TEXT        NULL,
  effective_from DATE        NOT NULL,
  effective_to   DATE        NULL,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  -- Its gist index also serves the employee_id foreign key.
  CONSTRAINT employee_names_no_overlap EXCLUDE USING gist
    (employee_id WITH =, daterange(effective_from, effective_to, '[)') WITH &&)
);
CREATE INDEX employee_names_name_en_trgm_idx ON hr.employee_names USING gin (name_en hr.gin_trgm_ops);
CREATE INDEX employee_names_name_bn_trgm_idx ON hr.employee_names USING gin (name_bn hr.gin_trgm_ops);
SELECT hr.attach_standard_triggers('hr.employee_names');

-- Addresses (effective-dated, key: employee_id + address_kind) -----------------------

CREATE TABLE hr.employee_addresses (
  id              uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id     uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  address_kind    TEXT        NOT NULL CHECK (address_kind IN ('permanent', 'mailing', 'other')),
  line_en         TEXT        NOT NULL,             -- village / house / road
  line_bn         TEXT        NULL,
  post_office     TEXT        NULL,
  post_code       CHAR(4)     NULL CHECK (post_code ~ '^[0-9]{4}$'),
  geo_thana_id    uuid        NULL REFERENCES hr.geo_thanas (id) ON DELETE RESTRICT,
  thana_text      TEXT        NULL,
  geo_district_id uuid        NOT NULL REFERENCES hr.geo_districts (id) ON DELETE RESTRICT,
  effective_from  DATE        NOT NULL,
  effective_to    DATE        NULL,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now(),
  -- Its gist index also serves the employee_id foreign key.
  CONSTRAINT employee_addresses_no_overlap EXCLUDE USING gist
    (employee_id WITH =, address_kind WITH =, daterange(effective_from, effective_to, '[)') WITH &&)
);
CREATE INDEX employee_addresses_geo_thana_id_idx    ON hr.employee_addresses (geo_thana_id);
CREATE INDEX employee_addresses_geo_district_id_idx ON hr.employee_addresses (geo_district_id);
SELECT hr.attach_standard_triggers('hr.employee_addresses');

-- Postings (effective-dated, key: employee_id) ---------------------------------------

CREATE TABLE hr.employee_postings (
  id             uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id    uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  office_id      uuid        NOT NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  department_id  uuid        NULL REFERENCES hr.departments (id) ON DELETE RESTRICT,
  designation_id uuid        NOT NULL REFERENCES hr.designations (id) ON DELETE RESTRICT,
  post_id        uuid        NOT NULL REFERENCES hr.posts (id) ON DELETE RESTRICT,
  source         TEXT        NOT NULL
                   CHECK (source IN ('appointment', 'transfer', 'promotion', 'correction', 'other')),
  order_no       TEXT        NULL,
  order_date     DATE        NULL,
  effective_from DATE        NOT NULL,
  effective_to   DATE        NULL,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  -- Its gist index also serves the employee_id foreign key.
  CONSTRAINT employee_postings_no_overlap EXCLUDE USING gist
    (employee_id WITH =, daterange(effective_from, effective_to, '[)') WITH &&)
);
CREATE INDEX employee_postings_office_id_idx      ON hr.employee_postings (office_id);
CREATE INDEX employee_postings_department_id_idx  ON hr.employee_postings (department_id);
CREATE INDEX employee_postings_designation_id_idx ON hr.employee_postings (designation_id);
CREATE INDEX employee_postings_post_id_idx        ON hr.employee_postings (post_id);
SELECT hr.attach_standard_triggers('hr.employee_postings');

-- Status and class history (effective-dated, key: employee_id) -----------------------

CREATE TABLE hr.employee_status_history (
  id             uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id    uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  status_id      uuid        NOT NULL REFERENCES hr.employment_statuses (id) ON DELETE RESTRICT,
  reason         TEXT        NULL,
  order_no       TEXT        NULL,
  effective_from DATE        NOT NULL,
  effective_to   DATE        NULL,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  -- Its gist index also serves the employee_id foreign key.
  CONSTRAINT employee_status_history_no_overlap EXCLUDE USING gist
    (employee_id WITH =, daterange(effective_from, effective_to, '[)') WITH &&)
);
CREATE INDEX employee_status_history_status_id_idx ON hr.employee_status_history (status_id);
SELECT hr.attach_standard_triggers('hr.employee_status_history');

CREATE TABLE hr.employee_class_history (
  id             uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id    uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  class_id       uuid        NOT NULL REFERENCES hr.employee_classes (id) ON DELETE RESTRICT,
  order_no       TEXT        NULL,
  effective_from DATE        NOT NULL,
  effective_to   DATE        NULL,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  -- Its gist index also serves the employee_id foreign key.
  CONSTRAINT employee_class_history_no_overlap EXCLUDE USING gist
    (employee_id WITH =, daterange(effective_from, effective_to, '[)') WITH &&)
);
CREATE INDEX employee_class_history_class_id_idx ON hr.employee_class_history (class_id);
SELECT hr.attach_standard_triggers('hr.employee_class_history');

-- Quotas ------------------------------------------------------------------------------

CREATE TABLE hr.employee_quotas (
  id             uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id    uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  quota_type_id  uuid        NOT NULL REFERENCES hr.quota_types (id) ON DELETE RESTRICT,
  certificate_no TEXT        NULL,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  -- Also serves as the index for the employee_id foreign key.
  CONSTRAINT employee_quotas_employee_quota_uq UNIQUE (employee_id, quota_type_id)
);
CREATE INDEX employee_quotas_quota_type_id_idx ON hr.employee_quotas (quota_type_id);
SELECT hr.attach_standard_triggers('hr.employee_quotas');

-- Documents (metadata only; file bytes live in the file store) -----------------------

CREATE TABLE hr.documents (
  id          uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id uuid        NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  doc_kind    TEXT        NOT NULL
                CHECK (doc_kind IN ('photo', 'signature', 'nid', 'etin', 'certificate',
                                    'appointment_letter', 'office_order', 'other')),
  title       TEXT        NOT NULL,
  file_name   TEXT        NOT NULL,
  mime_type   TEXT        NOT NULL CHECK (mime_type IN ('application/pdf', 'image/jpeg', 'image/png')),
  size_bytes  BIGINT      NOT NULL CHECK (size_bytes > 0 AND size_bytes <= 10485760),
  sha256      TEXT        NOT NULL CHECK (sha256 ~ '^[0-9a-f]{64}$'),
  storage_key TEXT        NOT NULL UNIQUE,
  uploaded_by uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  is_active   BOOLEAN     NOT NULL DEFAULT true,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX documents_employee_id_idx ON hr.documents (employee_id);
CREATE INDEX documents_uploaded_by_idx ON hr.documents (uploaded_by);
SELECT hr.attach_standard_triggers('hr.documents');

ALTER TABLE hr.employees
  ADD CONSTRAINT employees_photo_document_id_fkey
    FOREIGN KEY (photo_document_id) REFERENCES hr.documents (id) ON DELETE RESTRICT,
  ADD CONSTRAINT employees_signature_document_id_fkey
    FOREIGN KEY (signature_document_id) REFERENCES hr.documents (id) ON DELETE RESTRICT;

-- Reveal log --------------------------------------------------------------------------

CREATE TABLE hr.sensitive_reveals (
  id          BIGINT      GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id     uuid        NULL,
  employee_id uuid        NOT NULL,
  field_name  TEXT        NOT NULL,
  revealed_at timestamptz NOT NULL DEFAULT now(),
  created_at  timestamptz NOT NULL DEFAULT now()
);
SELECT hr.attach_standard_triggers('hr.sensitive_reveals');

-- Link from step 04: one user per employee -------------------------------------------

ALTER TABLE hr.app_users
  ADD CONSTRAINT app_users_employee_id_fkey
    FOREIGN KEY (employee_id) REFERENCES hr.employees (id) ON DELETE RESTRICT;
-- Also serves as the index for the employee_id foreign key.
CREATE UNIQUE INDEX app_users_employee_id_uq ON hr.app_users (employee_id)
  WHERE employee_id IS NOT NULL;

-- Functions ---------------------------------------------------------------------------

CREATE FUNCTION hr.current_employee_id() RETURNS uuid
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
  SELECT u.employee_id FROM hr.app_users u WHERE u.id = hr.current_user_id()
$$;

-- Follows the RLS on hr.employees: true only if the caller can SELECT the row.
CREATE FUNCTION hr.can_see_employee(p_employee_id uuid) RETURNS boolean
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
  SELECT EXISTS (SELECT 1 FROM hr.employees e WHERE e.id = p_employee_id)
$$;

CREATE FUNCTION hr.employee_name_on(p_employee_id uuid, p_date date DEFAULT current_date)
RETURNS hr.employee_names
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
  SELECT n.*
    FROM hr.employee_names n
   WHERE n.employee_id = p_employee_id
     AND n.effective_from <= p_date
     AND (n.effective_to IS NULL OR p_date < n.effective_to)
   LIMIT 1
$$;

-- Encrypts an identity number with app.enc_key. Error messages never contain the value.
CREATE FUNCTION hr.set_employee_secret(p_employee_id uuid, p_field text, p_value text) RETURNS void
LANGUAGE plpgsql SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_key  text := current_setting('app.enc_key', true);
  v_rows int;
BEGIN
  IF p_field IS NULL OR p_field NOT IN ('nid', 'etin') THEN
    RAISE EXCEPTION 'set_employee_secret: field must be nid or etin'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF v_key IS NULL OR v_key = '' THEN
    RAISE EXCEPTION 'set_employee_secret: app.enc_key is not set; nothing was stored'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF p_field = 'nid' AND (p_value IS NULL OR p_value !~ '^([0-9]{10}|[0-9]{13}|[0-9]{17})$') THEN
    RAISE EXCEPTION 'set_employee_secret: an NID must be 10, 13 or 17 digits'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF p_field = 'etin' AND (p_value IS NULL OR p_value !~ '^[0-9]{12}$') THEN
    RAISE EXCEPTION 'set_employee_secret: an E-TIN must be 12 digits'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF NOT hr.has_permission('employee_records', 'edit') THEN
    RAISE EXCEPTION 'set_employee_secret: not permitted (needs edit on employee_records)'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  IF p_field = 'nid' THEN
    UPDATE hr.employees
       SET nid_enc = hr.pgp_sym_encrypt(p_value, v_key), nid_last4 = right(p_value, 4)
     WHERE id = p_employee_id;
  ELSE
    UPDATE hr.employees
       SET etin_enc = hr.pgp_sym_encrypt(p_value, v_key), etin_last4 = right(p_value, 4)
     WHERE id = p_employee_id;
  END IF;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows = 0 THEN
    RAISE EXCEPTION 'set_employee_secret: employee % not found or not permitted', p_employee_id
      USING ERRCODE = 'insufficient_privilege';
  END IF;
END
$$;

-- The only way to write hr.sensitive_reveals (rakub_app has SELECT only).
CREATE FUNCTION hr.log_sensitive_reveal(p_employee_id uuid, p_field_name text) RETURNS void
LANGUAGE sql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  INSERT INTO hr.sensitive_reveals (user_id, employee_id, field_name)
  VALUES (hr.current_user_id(), p_employee_id, p_field_name)
$$;

-- Runs as the caller, so the decrypt follows RLS; only the log insert is privileged.
CREATE FUNCTION hr.reveal_employee_secret(p_employee_id uuid, p_field text) RETURNS text
LANGUAGE plpgsql SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_key   text;
  v_enc   bytea;
  v_clear text;
BEGIN
  IF p_field IS NULL OR p_field NOT IN ('nid', 'etin') THEN
    RAISE EXCEPTION 'reveal_employee_secret: field must be nid or etin'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF hr.field_access('employee_records', p_field || '_enc') = 'hidden'
     OR NOT hr.can_see_employee(p_employee_id) THEN
    RAISE EXCEPTION 'reveal_employee_secret: not permitted'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  v_key := current_setting('app.enc_key', true);
  IF v_key IS NULL OR v_key = '' THEN
    RAISE EXCEPTION 'reveal_employee_secret: app.enc_key is not set'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;

  SELECT CASE p_field WHEN 'nid' THEN e.nid_enc ELSE e.etin_enc END
    INTO v_enc
    FROM hr.employees e
   WHERE e.id = p_employee_id;
  IF v_enc IS NULL THEN
    RETURN NULL;    -- nothing stored, nothing revealed
  END IF;

  v_clear := hr.pgp_sym_decrypt(v_enc, v_key);
  PERFORM hr.log_sensitive_reveal(p_employee_id, p_field || '_enc');
  RETURN v_clear;
END
$$;

-- Sets current_* from the history rows valid on p_as_of (NULL where none is valid).
-- SECURITY DEFINER: current_* is a derived cache, refreshed for every employee by the
-- daily job and by the history triggers whatever the caller's own edit permission.
CREATE FUNCTION hr.refresh_employee_current(p_as_of date DEFAULT current_date,
                                            p_employee_id uuid DEFAULT NULL) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_rows int;
BEGIN
  WITH src AS (
    SELECT e.id,
           p.office_id, p.department_id, p.designation_id, p.post_id,
           s.status_id, c.class_id
      FROM hr.employees e
      LEFT JOIN hr.employee_postings p
             ON p.employee_id = e.id
            AND p.effective_from <= p_as_of
            AND (p.effective_to IS NULL OR p_as_of < p.effective_to)
      LEFT JOIN hr.employee_status_history s
             ON s.employee_id = e.id
            AND s.effective_from <= p_as_of
            AND (s.effective_to IS NULL OR p_as_of < s.effective_to)
      LEFT JOIN hr.employee_class_history c
             ON c.employee_id = e.id
            AND c.effective_from <= p_as_of
            AND (c.effective_to IS NULL OR p_as_of < c.effective_to)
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

-- Triggers ----------------------------------------------------------------------------

-- PRL start = DOB + retirement_age_years; retirement = PRL start + prl_months - 1 day.
-- Parameters as of today. Also fires when either date column is written directly, so
-- the dates always follow date_of_birth.
CREATE FUNCTION hr.employees_set_dates() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
BEGIN
  NEW.prl_start_date := (NEW.date_of_birth
                         + make_interval(years => hr.param('retirement_age_years')::int))::date;
  NEW.retirement_date := (NEW.prl_start_date
                          + make_interval(months => hr.param('prl_months')::int)
                          - interval '1 day')::date;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_employees_set_dates
  BEFORE INSERT OR UPDATE OF date_of_birth, prl_start_date, retirement_date ON hr.employees
  FOR EACH ROW EXECUTE FUNCTION hr.employees_set_dates();

-- personal_file_no = YYYY(DOB)-YYYY(joining)-file_post_code-last 4 digits of the sequence.
CREATE FUNCTION hr.employees_file_no() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
BEGIN
  NEW.personal_file_no := to_char(NEW.date_of_birth, 'YYYY') || '-'
                       || to_char(NEW.joining_date, 'YYYY') || '-'
                       || NEW.file_post_code || '-'
                       || right(hr.next_number('personal_file_no'), 4);
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_employees_file_no
  BEFORE INSERT ON hr.employees
  FOR EACH ROW WHEN (NEW.personal_file_no IS NULL)
  EXECUTE FUNCTION hr.employees_file_no();

-- The post must allow the office's level.
CREATE FUNCTION hr.check_posting_office_level() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_level   text;
  v_allowed text[];
  v_post    text;
BEGIN
  SELECT o.office_level INTO v_level FROM hr.offices o WHERE o.id = NEW.office_id;
  SELECT p.allowed_office_levels, p.post_code INTO v_allowed, v_post
    FROM hr.posts p WHERE p.id = NEW.post_id;
  IF v_level IS NOT NULL AND v_allowed IS NOT NULL AND NOT (v_level = ANY (v_allowed)) THEN
    RAISE EXCEPTION 'Post % is not allowed at office level % (allowed: %)',
      v_post, v_level, array_to_string(v_allowed, ', ')
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_check_posting_office_level
  BEFORE INSERT OR UPDATE ON hr.employee_postings
  FOR EACH ROW EXECUTE FUNCTION hr.check_posting_office_level();

-- After a posting, status or class row changes, refresh that employee's current_*.
CREATE FUNCTION hr.employee_history_refresh() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
BEGIN
  PERFORM hr.refresh_employee_current(current_date, NEW.employee_id);
  IF TG_OP = 'UPDATE' AND OLD.employee_id IS DISTINCT FROM NEW.employee_id THEN
    PERFORM hr.refresh_employee_current(current_date, OLD.employee_id);
  END IF;
  RETURN NULL;
END
$$;

CREATE TRIGGER trg_refresh_current
  AFTER INSERT OR UPDATE ON hr.employee_postings
  FOR EACH ROW EXECUTE FUNCTION hr.employee_history_refresh();
CREATE TRIGGER trg_refresh_current
  AFTER INSERT OR UPDATE ON hr.employee_status_history
  FOR EACH ROW EXECUTE FUNCTION hr.employee_history_refresh();
CREATE TRIGGER trg_refresh_current
  AFTER INSERT OR UPDATE ON hr.employee_class_history
  FOR EACH ROW EXECUTE FUNCTION hr.employee_history_refresh();

-- Employee list view (RLS applies through security_invoker) --------------------------

CREATE VIEW hr.v_employee_list WITH (security_invoker = true) AS
SELECT e.id                     AS employee_id,
       e.employee_no,
       e.personal_file_no,
       n.name_en,
       n.name_bn,
       e.current_designation_id,
       d.short_name             AS designation_short_name,
       e.current_post_id,
       p.name_en                AS post_name_en,
       e.current_office_id,
       o.name_en                AS office_name_en,
       dv.name_en               AS division_name_en,
       e.current_status_id,
       st.name_en               AS status_name_en,
       e.current_class_id,
       cl.name_en               AS class_name_en,
       e.joining_date,
       e.prl_start_date,
       e.is_sample
  FROM hr.employees e
  LEFT JOIN hr.employee_names n
         ON n.employee_id = e.id
        AND n.effective_from <= current_date
        AND (n.effective_to IS NULL OR current_date < n.effective_to)
  LEFT JOIN hr.designations        d  ON d.id  = e.current_designation_id
  LEFT JOIN hr.posts               p  ON p.id  = e.current_post_id
  LEFT JOIN hr.offices             o  ON o.id  = e.current_office_id
  LEFT JOIN hr.offices             dv ON dv.id = hr.office_of_level(e.current_office_id, 'division')
  LEFT JOIN hr.employment_statuses st ON st.id = e.current_status_id
  LEFT JOIN hr.employee_classes    cl ON cl.id = e.current_class_id;

-- Row-level security ------------------------------------------------------------------

ALTER TABLE hr.employees               ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.employees               FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_names          ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_names          FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_addresses      ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_addresses      FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_postings       ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_postings       FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_status_history ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_status_history FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_class_history  ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_class_history  FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_quotas         ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_quotas         FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.documents               ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.documents               FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.sensitive_reveals       ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.sensitive_reveals       FORCE ROW LEVEL SECURITY;

CREATE POLICY owner_all ON hr.employees               TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.employee_names          TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.employee_addresses      TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.employee_postings       TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.employee_status_history TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.employee_class_history  TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.employee_quotas         TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.documents               TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.sensitive_reveals       TO rakub_owner USING (true) WITH CHECK (true);

-- employees. Calls with only constant arguments are wrapped in (SELECT ...) so they run
-- once per query instead of once per row; the meaning is unchanged.
CREATE POLICY employees_select ON hr.employees FOR SELECT TO rakub_app
  USING (id = (SELECT hr.current_employee_id())
         OR ((SELECT hr.has_permission('employee_records', 'view'))
             AND hr.can_see_office(COALESCE(current_office_id, appointed_office_id))));
CREATE POLICY employees_insert ON hr.employees FOR INSERT TO rakub_app
  WITH CHECK ((SELECT hr.has_permission('employee_records', 'create'))
              AND hr.can_see_office(appointed_office_id));
CREATE POLICY employees_update ON hr.employees FOR UPDATE TO rakub_app
  USING      ((SELECT hr.has_permission('employee_records', 'edit'))
              AND hr.can_see_office(COALESCE(current_office_id, appointed_office_id)))
  WITH CHECK ((SELECT hr.has_permission('employee_records', 'edit'))
              AND hr.can_see_office(COALESCE(current_office_id, appointed_office_id)));

-- Child tables: names, addresses, status, class, quotas.
CREATE POLICY employee_names_select ON hr.employee_names FOR SELECT TO rakub_app
  USING (hr.can_see_employee(employee_id));
CREATE POLICY employee_names_insert ON hr.employee_names FOR INSERT TO rakub_app
  WITH CHECK (hr.can_see_employee(employee_id)
              AND (SELECT hr.has_permission('employee_records', 'create')));
CREATE POLICY employee_names_update ON hr.employee_names FOR UPDATE TO rakub_app
  USING      (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('employee_records', 'edit')))
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('employee_records', 'edit')));

CREATE POLICY employee_addresses_select ON hr.employee_addresses FOR SELECT TO rakub_app
  USING (hr.can_see_employee(employee_id));
CREATE POLICY employee_addresses_insert ON hr.employee_addresses FOR INSERT TO rakub_app
  WITH CHECK (hr.can_see_employee(employee_id)
              AND (SELECT hr.has_permission('employee_records', 'create')));
CREATE POLICY employee_addresses_update ON hr.employee_addresses FOR UPDATE TO rakub_app
  USING      (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('employee_records', 'edit')))
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('employee_records', 'edit')));

CREATE POLICY employee_status_history_select ON hr.employee_status_history FOR SELECT TO rakub_app
  USING (hr.can_see_employee(employee_id));
CREATE POLICY employee_status_history_insert ON hr.employee_status_history FOR INSERT TO rakub_app
  WITH CHECK (hr.can_see_employee(employee_id)
              AND (SELECT hr.has_permission('employee_records', 'create')));
CREATE POLICY employee_status_history_update ON hr.employee_status_history FOR UPDATE TO rakub_app
  USING      (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('employee_records', 'edit')))
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('employee_records', 'edit')));

CREATE POLICY employee_class_history_select ON hr.employee_class_history FOR SELECT TO rakub_app
  USING (hr.can_see_employee(employee_id));
CREATE POLICY employee_class_history_insert ON hr.employee_class_history FOR INSERT TO rakub_app
  WITH CHECK (hr.can_see_employee(employee_id)
              AND (SELECT hr.has_permission('employee_records', 'create')));
CREATE POLICY employee_class_history_update ON hr.employee_class_history FOR UPDATE TO rakub_app
  USING      (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('employee_records', 'edit')))
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('employee_records', 'edit')));

CREATE POLICY employee_quotas_select ON hr.employee_quotas FOR SELECT TO rakub_app
  USING (hr.can_see_employee(employee_id));
CREATE POLICY employee_quotas_insert ON hr.employee_quotas FOR INSERT TO rakub_app
  WITH CHECK (hr.can_see_employee(employee_id)
              AND (SELECT hr.has_permission('employee_records', 'create')));
CREATE POLICY employee_quotas_update ON hr.employee_quotas FOR UPDATE TO rakub_app
  USING      (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('employee_records', 'edit')))
  WITH CHECK (hr.can_see_employee(employee_id) AND (SELECT hr.has_permission('employee_records', 'edit')));

-- Postings: also the posting's office must be in the user's scope to write.
CREATE POLICY employee_postings_select ON hr.employee_postings FOR SELECT TO rakub_app
  USING (hr.can_see_employee(employee_id));
CREATE POLICY employee_postings_insert ON hr.employee_postings FOR INSERT TO rakub_app
  WITH CHECK (hr.can_see_employee(employee_id)
              AND (SELECT hr.has_permission('employee_records', 'create'))
              AND hr.can_see_office(office_id));
CREATE POLICY employee_postings_update ON hr.employee_postings FOR UPDATE TO rakub_app
  USING      (hr.can_see_employee(employee_id)
              AND (SELECT hr.has_permission('employee_records', 'edit'))
              AND hr.can_see_office(office_id))
  WITH CHECK (hr.can_see_employee(employee_id)
              AND (SELECT hr.has_permission('employee_records', 'edit'))
              AND hr.can_see_office(office_id));

-- Documents: an employee's documents follow the employee; documents without an
-- employee need all-offices scope (no UPDATE policy for those: not in the spec).
CREATE POLICY documents_select ON hr.documents FOR SELECT TO rakub_app
  USING (CASE WHEN employee_id IS NULL THEN (SELECT hr.has_all_offices())
              ELSE hr.can_see_employee(employee_id) END);
CREATE POLICY documents_insert ON hr.documents FOR INSERT TO rakub_app
  WITH CHECK (CASE WHEN employee_id IS NULL THEN (SELECT hr.has_all_offices())
                   ELSE hr.can_see_employee(employee_id)
                        AND (SELECT hr.has_permission('employee_records', 'create')) END);
CREATE POLICY documents_update ON hr.documents FOR UPDATE TO rakub_app
  USING      (employee_id IS NOT NULL AND hr.can_see_employee(employee_id)
              AND (SELECT hr.has_permission('employee_records', 'edit')))
  WITH CHECK (employee_id IS NOT NULL AND hr.can_see_employee(employee_id)
              AND (SELECT hr.has_permission('employee_records', 'edit')));

-- Reveal log: readable with audit_trail view; written only by hr.log_sensitive_reveal.
CREATE POLICY sensitive_reveals_select ON hr.sensitive_reveals FOR SELECT TO rakub_app
  USING ((SELECT hr.has_permission('audit_trail', 'view')));

-- Grants ------------------------------------------------------------------------------

REVOKE INSERT, UPDATE ON hr.sensitive_reveals FROM rakub_app;

-- Default privileges gave rakub_app INSERT and UPDATE on the view too; it is read-only.
REVOKE INSERT, UPDATE ON hr.v_employee_list FROM rakub_app;
GRANT SELECT ON hr.v_employee_list TO rakub_app, rakub_report;

GRANT EXECUTE ON FUNCTION hr.current_employee_id()                TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.can_see_employee(uuid)               TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.employee_name_on(uuid, date)         TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.set_employee_secret(uuid, text, text) TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.reveal_employee_secret(uuid, text)   TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.log_sensitive_reveal(uuid, text)     TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.refresh_employee_current(date, uuid) TO rakub_app;

COMMIT;
