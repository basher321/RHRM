-- 037_company_profile.sql  (specs/911_gap_11.md, Contract A)
-- Run as rakub_owner (via db/tools/migrate.ps1).
--
-- The organisation's profile (one row), the signatures of authorities by position and the
-- company seals, used by the sign-in page, the sidebar, report files and letters. Images
-- are files in the file store (content-addressed keys, like documents); the tables hold
-- the keys. Nothing is deleted: signatures and seals are deactivated. The profile row is
-- created by db/seed/037_company_profile.sql.

BEGIN;

CREATE TABLE hr.company_profile (
  id                SMALLINT    PRIMARY KEY DEFAULT 1 CHECK (id = 1),
  name_en           TEXT        NOT NULL CHECK (btrim(name_en) <> ''),
  name_bn           TEXT        NULL,
  short_name        TEXT        NOT NULL CHECK (btrim(short_name) <> ''),
  description_line  TEXT        NULL,
  dept_line         TEXT        NULL,
  address           TEXT        NULL,
  phone             TEXT        NULL,
  email             TEXT        NULL,
  website           TEXT        NULL,
  signin_headline   TEXT        NULL,
  signin_intro      TEXT        NULL,
  signin_slogan     TEXT        NULL,
  logo_storage_key  TEXT        NULL,
  logo_mime         TEXT        NULL CHECK (logo_mime IN ('image/png', 'image/jpeg')),
  watermark         BOOLEAN     NOT NULL DEFAULT true,
  created_at        timestamptz NOT NULL DEFAULT now(),
  updated_at        timestamptz NOT NULL DEFAULT now(),
  CHECK ((logo_storage_key IS NULL) = (logo_mime IS NULL))
);
SELECT hr.attach_standard_triggers('hr.company_profile');

CREATE TABLE hr.company_signatures (
  id           uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  position_en  TEXT        NOT NULL CHECK (btrim(position_en) <> ''),
  person_name  TEXT        NULL,
  storage_key  TEXT        NOT NULL,
  mime         TEXT        NOT NULL CHECK (mime IN ('image/png', 'image/jpeg')),
  slots        TEXT[]      NOT NULL CHECK (
                 cardinality(slots) > 0
                 AND slots <@ ARRAY['Prepared by', 'Checked by', 'Verified by HRD', 'Dealing officer', 'Head of HRD',
                                    'Approved by', 'Authorized signatory', 'Issued by', 'Countersigned by']),
  sort_order   INTEGER     NOT NULL DEFAULT 0,
  is_active    BOOLEAN     NOT NULL DEFAULT true,
  created_at   timestamptz NOT NULL DEFAULT now(),
  updated_at   timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX company_signatures_order_idx ON hr.company_signatures (sort_order, created_at) WHERE is_active;
SELECT hr.attach_standard_triggers('hr.company_signatures');

CREATE TABLE hr.company_seals (
  id           uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  name_en      TEXT        NOT NULL CHECK (btrim(name_en) <> ''),
  storage_key  TEXT        NOT NULL,
  mime         TEXT        NOT NULL CHECK (mime IN ('image/png', 'image/jpeg')),
  categories   TEXT[]      NOT NULL CHECK (
                 cardinality(categories) > 0
                 AND categories <@ ARRAY['Order', 'Letter', 'Certificate', 'Form', 'Statement', 'Notice', 'Report',
                                         'Payslip']),
  sort_order   INTEGER     NOT NULL DEFAULT 0,
  is_active    BOOLEAN     NOT NULL DEFAULT true,
  created_at   timestamptz NOT NULL DEFAULT now(),
  updated_at   timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX company_seals_order_idx ON hr.company_seals (sort_order, created_at) WHERE is_active;
SELECT hr.attach_standard_triggers('hr.company_seals');

-- RLS: every signed-in user reads (reports and letters of any user show them); changes
-- need system_parameters edit. The profile row is created by the seed only.
ALTER TABLE hr.company_profile ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.company_profile FORCE ROW LEVEL SECURITY;
CREATE POLICY owner_all ON hr.company_profile FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY company_profile_select ON hr.company_profile FOR SELECT TO rakub_app, rakub_report USING (true);
CREATE POLICY company_profile_update ON hr.company_profile FOR UPDATE TO rakub_app
  USING (hr.has_permission('system_parameters', 'edit'))
  WITH CHECK (hr.has_permission('system_parameters', 'edit'));
REVOKE INSERT ON hr.company_profile FROM rakub_app;

ALTER TABLE hr.company_signatures ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.company_signatures FORCE ROW LEVEL SECURITY;
CREATE POLICY owner_all ON hr.company_signatures FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY company_signatures_select ON hr.company_signatures FOR SELECT TO rakub_app, rakub_report
  USING (true);
CREATE POLICY company_signatures_insert ON hr.company_signatures FOR INSERT TO rakub_app
  WITH CHECK (hr.has_permission('system_parameters', 'edit'));
CREATE POLICY company_signatures_update ON hr.company_signatures FOR UPDATE TO rakub_app
  USING (hr.has_permission('system_parameters', 'edit'))
  WITH CHECK (hr.has_permission('system_parameters', 'edit'));

ALTER TABLE hr.company_seals ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.company_seals FORCE ROW LEVEL SECURITY;
CREATE POLICY owner_all ON hr.company_seals FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY company_seals_select ON hr.company_seals FOR SELECT TO rakub_app, rakub_report USING (true);
CREATE POLICY company_seals_insert ON hr.company_seals FOR INSERT TO rakub_app
  WITH CHECK (hr.has_permission('system_parameters', 'edit'));
CREATE POLICY company_seals_update ON hr.company_seals FOR UPDATE TO rakub_app
  USING (hr.has_permission('system_parameters', 'edit'))
  WITH CHECK (hr.has_permission('system_parameters', 'edit'));

-- For the sign-in page (no user yet): the public fields only, never storage keys.
CREATE FUNCTION hr.public_company_profile()
RETURNS TABLE (name_en text, name_bn text, short_name text, description_line text, dept_line text, address text,
               phone text, email text, website text, signin_headline text, signin_intro text,
               signin_slogan text, watermark boolean, has_logo boolean, updated_at timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  SELECT p.name_en, p.name_bn, p.short_name, p.description_line, p.dept_line, p.address, p.phone, p.email,
         p.website, p.signin_headline, p.signin_intro, p.signin_slogan, p.watermark,
         p.logo_storage_key IS NOT NULL, p.updated_at
    FROM hr.company_profile p
   WHERE p.id = 1
$$;

CREATE FUNCTION hr.public_company_logo() RETURNS TABLE (storage_key text, mime text)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  SELECT p.logo_storage_key, p.logo_mime FROM hr.company_profile p
   WHERE p.id = 1 AND p.logo_storage_key IS NOT NULL
$$;

REVOKE ALL ON FUNCTION hr.public_company_profile() FROM PUBLIC;
REVOKE ALL ON FUNCTION hr.public_company_logo() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION hr.public_company_profile() TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.public_company_logo() TO rakub_app, rakub_report;

SELECT hr.assert_rls_conventions();

COMMIT;
