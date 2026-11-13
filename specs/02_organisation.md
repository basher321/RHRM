# 02 - Organisation: offices, departments, geography

Purpose
Create the organisation structure every later step depends on: the RAKUB office
hierarchy (Head Office, divisions, zones, branches, audit offices), departments,
and Bangladesh geography used in addresses. Later steps use the office tree to
decide which records a user may see.

Scope
Exactly these files:
1. db/migrations/002_organisation.sql - everything in Contract.
2. db/seed/002_geography.sql - the 8 administrative divisions and 64 districts of
   Bangladesh, English and Bengali names. No thanas.
3. db/seed/sample/101_sample_offices.sql - SAMPLE offices and departments for
   development only (see Contract). Every sample row has is_sample = true.
4. db/tools/migrate.ps1 - add one switch, -Sample, that runs db/seed/sample/*.sql in
   filename order after the normal seed. Change nothing else in the script.
5. db/tests/t09..t16 - one file per acceptance criterion.
No sanctioned posts, organogram, designations or employees (later steps).

Contract
Table hr.geo_divisions
  id uuid PK, code TEXT NOT NULL UNIQUE, name_en TEXT NOT NULL UNIQUE,
  name_bn TEXT NOT NULL, created_at.
Table hr.geo_districts
  id uuid PK, geo_division_id uuid NOT NULL -> hr.geo_divisions, code TEXT NOT NULL UNIQUE,
  name_en TEXT NOT NULL, name_bn TEXT NOT NULL, created_at.
  UNIQUE (geo_division_id, name_en).
Table hr.geo_thanas
  id uuid PK, geo_district_id uuid NOT NULL -> hr.geo_districts, code TEXT NULL UNIQUE,
  name_en TEXT NOT NULL, name_bn TEXT NULL, created_at.
  UNIQUE (geo_district_id, name_en). Left empty in this step.
  Geography tables: rakub_app and rakub_report get SELECT only.

Table hr.offices
  id uuid PK DEFAULT gen_random_uuid(),
  office_code TEXT NOT NULL UNIQUE           -- RAKUB's own code, kept even after closing
  name_en TEXT NOT NULL, name_bn TEXT NULL,
  office_level TEXT NOT NULL CHECK (office_level IN ('head_office','division','zone',
     'branch','div_audit','zone_audit','training_institute','other')),
  parent_id uuid NULL -> hr.offices(id),
  geo_district_id uuid NULL -> hr.geo_districts,
  address_line TEXT NULL, phone TEXT NULL, email TEXT NULL,
  opened_on DATE NULL, closed_on DATE NULL,
  is_active BOOLEAN NOT NULL DEFAULT true,
  is_sample BOOLEAN NOT NULL DEFAULT false,
  created_at, updated_at.
  CHECK (closed_on IS NULL OR opened_on IS NULL OR closed_on >= opened_on).
  CHECK (is_active OR closed_on IS NOT NULL)  -- inactive offices have a closing date.
  Index parent_id, geo_district_id, office_level. Trigram index on name_en for search.
  Standard triggers attached.

Allowed parent levels (enforced by a BEFORE INSERT OR UPDATE trigger
hr.check_office_parent, with a clear error naming both levels):
  head_office         -> no parent; at most one active head_office row in total
  division            -> head_office
  zone                -> division
  branch              -> zone (or division, for branches directly under a division)
  div_audit           -> head_office
  zone_audit          -> div_audit
  training_institute  -> head_office
  other               -> any active office
  The parent must be active. An office can never be its own ancestor (no cycles).
  A branch, zone or division must have geo_district_id.

Closing an office: setting is_active = false is rejected while the office still
has active child offices (error names the count). Business rows are never deleted.

Table hr.departments
  id uuid PK, dept_code TEXT NOT NULL UNIQUE, name_en TEXT NOT NULL, name_bn TEXT NULL,
  office_id uuid NOT NULL -> hr.offices        -- usually Head Office
  parent_department_id uuid NULL -> hr.departments,
  is_active BOOLEAN NOT NULL DEFAULT true, is_sample BOOLEAN NOT NULL DEFAULT false,
  created_at, updated_at.
  UNIQUE (office_id, name_en). A department cannot be its own ancestor.
  Standard triggers attached.

Functions (owned by rakub_owner, SET search_path = hr, pg_temp, STABLE,
EXECUTE to rakub_app and rakub_report):
- hr.office_descendants(p_office_id uuid) RETURNS SETOF uuid - the office itself and
  every office below it, active or not.
- hr.office_ancestors(p_office_id uuid) RETURNS SETOF uuid - the office itself and
  every office above it.
- hr.office_path(p_office_id uuid) RETURNS TEXT - names from the top down, joined
  with ' > ' (e.g. 'Head Office > Rajshahi Division > Bogura Zone > Sherpur Branch').
- hr.office_of_level(p_office_id uuid, p_level TEXT) RETURNS uuid - the nearest
  ancestor (or self) at that level, NULL if none. Used later to find a branch's zone
  or division.

View hr.v_offices - every office with parent name, level, district name, division
name, path (hr.office_path) and active child count. rakub_app and rakub_report: SELECT.

Grants: hr.offices and hr.departments follow the default privileges from step 01
(SELECT, INSERT, UPDATE for rakub_app; no DELETE).

Seed db/seed/002_geography.sql: the 8 divisions (Barishal, Chattogram, Dhaka, Khulna,
Mymensingh, Rajshahi, Rangpur, Sylhet) and all 64 districts with their official
English spelling and Bengali names, linked to the right division. Codes: divisions
'DV-<2-digit BBS code>', districts 'DS-<2-digit BBS code>'. Safe to run twice
(ON CONFLICT DO NOTHING).

Sample db/seed/sample/101_sample_offices.sql (is_sample = true on every row):
  1 head_office  'HO-0001'  Head Office, Rajshahi
  2 divisions    Rajshahi Division, Rangpur Division
  4 zones        2 under each division
  8 branches     2 under each zone
  1 div_audit and 2 zone_audit offices
  6 departments at Head Office: HRD, ICC, MVC, LAD-1, ICT, Accounts
  Codes and names may be invented but must be clearly sample.
  Safe to run twice.

Functional rules
- The hierarchy rules above hold for every insert and update, including re-parenting.
- Codes never change meaning: an office_code or dept_code is unique forever, even
  after the office closes.
- Geography is reference data: rakub_app can read it but never change it.
- No row in this step is ever deleted by rakub_app.

Edge cases
- Inserting a second active head_office -> error.
- Moving a zone under a branch -> error naming 'zone' and 'branch'.
- Moving an office under one of its own descendants -> error 'cycle'.
- Closing a zone that still has 2 active branches -> error naming 2.
- Closing a branch with no active children -> allowed; closed_on is required.
- hr.office_path on a closed office still returns its full path.
- hr.office_of_level(branch, 'division') where the branch sits directly under a
  division -> returns that division.

Non-functional rules
- hr.office_descendants for Head Office must finish in under 50 ms with 600 offices
  (RAKUB has roughly 400-500 offices).
- Bengali text is UTF-8 without a byte-order mark.
- No real RAKUB office data is invented in non-sample files.

Acceptance criteria (one test file each, run as rakub_app; tests that need offices
create their own rows inside BEGIN ... ROLLBACK and do not depend on sample data)
t09_geo_seed       8 divisions and 64 districts exist; Rajshahi division has 8
                   districts and Rangpur has 8; every district has a Bengali name.
t10_geo_readonly   INSERT and UPDATE on hr.geo_districts by rakub_app fail with
                   permission denied.
t11_parent_rules   A valid HO > division > zone > branch chain inserts; a zone under
                   a branch fails; a division with no district fails.
t12_one_ho         A second active head_office fails.
t13_no_cycles      Re-parenting a division under its own branch fails with 'cycle'.
t14_tree_funcs     office_descendants(HO) returns the whole test tree; office_ancestors
                   (branch) returns 4 rows; office_path(branch) returns the expected
                   string; office_of_level(branch,'division') returns the division.
t15_close_rules    Closing a zone with active branches fails; closing its branches
                   first, then the zone, succeeds; closed_on is required.
t16_dept_audit     A department inserts under Head Office; a department cycle fails;
                   an UPDATE on hr.offices writes an audit.log row; DELETE on
                   hr.offices by rakub_app fails with permission denied.
Each test prints 'OK tNN_name' when it passes and raises an error naming the test
when it fails.

Assumptions
- Step 01 is applied and all its tests pass.
- RAKUB will supply the real office list (codes, names, parents, districts) and the
  thana list as CSV files; loading them is a later step.
- Office re-parenting history beyond the audit trail is out of scope for now.
