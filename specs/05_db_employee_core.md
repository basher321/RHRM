# 05 - Employee core record

Purpose
Create the employee master record (module M01) with bilingual, effective-dated
history, encrypted identity numbers, documents, automatic PRL and retirement dates,
the Personal File No., and office-based access so each user sees only the employees
in their scope and each employee sees their own record.

Scope
Exactly these files:
1. db/migrations/005_employee_core.sql - everything in Contract.
2. db/seed/sample/105_sample_employees.sql - 40 SAMPLE employees spread over the
   sample offices from step 02, with names, addresses, postings and statuses.
   is_sample = true on every employee. Safe to run twice.
3. db/tests/t35..t45 - one file per acceptance criterion.
No education, experience, siblings (step 06), no joining/transfer events (step 07),
no pay (step 12).

Contract
All tables: uuid id PK, created_at, updated_at, standard triggers attached, default
privileges from step 01 (no DELETE for rakub_app). Effective-dated tables use
effective_from DATE NOT NULL, effective_to DATE NULL and an EXCLUDE constraint
(btree_gist) so periods for the same key never overlap.

hr.employees
  employee_no TEXT NOT NULL UNIQUE               -- RAKUB staff ID, entered by HR
  personal_file_no TEXT NOT NULL UNIQUE          -- built by trigger when not given
  file_post_code CHAR(4) NOT NULL CHECK (file_post_code ~ '^[0-9]{4}$'),
  date_of_birth DATE NOT NULL,
  dob_source TEXT NOT NULL CHECK (dob_source IN ('ssc','class_viii','nid')),
  dob_as_per_nid DATE NULL,
  gender TEXT NOT NULL CHECK (gender IN ('male','female','third_gender')),
  religion_id uuid NULL -> hr.religions,
  blood_group TEXT NULL CHECK (blood_group IN ('A+','A-','B+','B-','AB+','AB-','O+','O-')),
  marital_status TEXT NOT NULL DEFAULT 'single' CHECK (marital_status IN ('single','married','widowed','divorced','separated')),
  marriage_date DATE NULL,
  home_district_id uuid NULL -> hr.geo_districts,
  nationality TEXT NOT NULL DEFAULT 'Bangladeshi',
  nid_enc BYTEA NULL, nid_last4 CHAR(4) NULL,
  etin_enc BYTEA NULL, etin_last4 CHAR(4) NULL,
  email TEXT NULL, mobile TEXT NULL, emergency_mobile TEXT NULL,
  languages TEXT[] NOT NULL DEFAULT '{}',
  joining_date DATE NOT NULL                     -- first joining at RAKUB
  appointed_office_id uuid NOT NULL -> hr.offices,
  confirmation_date DATE NULL,
  prl_start_date DATE NOT NULL, retirement_date DATE NOT NULL   -- set by trigger
  current_office_id uuid NULL -> hr.offices,
  current_department_id uuid NULL -> hr.departments,
  current_designation_id uuid NULL -> hr.designations,
  current_post_id uuid NULL -> hr.posts,
  current_status_id uuid NULL -> hr.employment_statuses,
  current_class_id uuid NULL -> hr.employee_classes,
  photo_document_id uuid NULL, signature_document_id uuid NULL   -- FK after hr.documents
  is_sample BOOLEAN NOT NULL DEFAULT false.
  CHECKs: date_of_birth < joining_date; age at joining >= 18 years;
  marriage_date only when not single; joining_date <= current_date + 90 days.
  Indexes: current_office_id, current_designation_id, current_status_id, date_of_birth,
  prl_start_date, trigram on employee_no and personal_file_no.

Trigger hr.employees_set_dates (BEFORE INSERT OR UPDATE OF date_of_birth):
  prl_start_date = date_of_birth + hr.param('retirement_age_years') years;
  retirement_date = prl_start_date + hr.param('prl_months') months - 1 day.
  Parameters are read as of the date of birth row's insert/update (current_date).

Trigger hr.employees_file_no (BEFORE INSERT when personal_file_no IS NULL):
  personal_file_no = YYYY(date_of_birth) || '-' || YYYY(joining_date) || '-' ||
  file_post_code || '-' || last 4 digits of hr.next_number('personal_file_no').

hr.employee_names            (effective-dated, key: employee_id)
  employee_id -> hr.employees, name_en TEXT NOT NULL, name_bn TEXT NULL,
  first_name_en, middle_name_en, last_name_en TEXT NULL,
  father_name_en TEXT NOT NULL, father_name_bn TEXT NULL,
  mother_name_en TEXT NOT NULL, mother_name_bn TEXT NULL,
  spouse_name_en TEXT NULL, spouse_name_bn TEXT NULL,
  change_reason TEXT NULL, effective_from, effective_to.
  Trigram index on name_en and name_bn.

hr.employee_addresses        (effective-dated, key: employee_id + address_kind)
  employee_id, address_kind TEXT NOT NULL CHECK (address_kind IN ('permanent','mailing','other')),
  line_en TEXT NOT NULL (village / house / road), line_bn TEXT NULL,
  post_office TEXT NULL, post_code CHAR(4) NULL CHECK (post_code ~ '^[0-9]{4}$'),
  geo_thana_id uuid NULL -> hr.geo_thanas, thana_text TEXT NULL,
  geo_district_id uuid NOT NULL -> hr.geo_districts, effective_from, effective_to.

hr.employee_postings         (effective-dated, key: employee_id)
  employee_id, office_id NOT NULL -> hr.offices, department_id NULL -> hr.departments,
  designation_id NOT NULL -> hr.designations, post_id NOT NULL -> hr.posts,
  source TEXT NOT NULL CHECK (source IN ('appointment','transfer','promotion','correction','other')),
  order_no TEXT NULL, order_date DATE NULL, effective_from, effective_to.
  Trigger: the post must allow the office's level (hr.posts.allowed_office_levels).

hr.employee_status_history   (effective-dated, key: employee_id)
  employee_id, status_id NOT NULL -> hr.employment_statuses, reason TEXT NULL,
  order_no TEXT NULL, effective_from, effective_to.

hr.employee_class_history    (effective-dated, key: employee_id)
  employee_id, class_id NOT NULL -> hr.employee_classes, order_no TEXT NULL,
  effective_from, effective_to.

hr.employee_quotas
  employee_id, quota_type_id -> hr.quota_types, certificate_no TEXT NULL,
  UNIQUE (employee_id, quota_type_id).

hr.documents
  employee_id uuid NULL -> hr.employees,
  doc_kind TEXT NOT NULL CHECK (doc_kind IN ('photo','signature','nid','etin',
     'certificate','appointment_letter','office_order','other')),
  title TEXT NOT NULL, file_name TEXT NOT NULL,
  mime_type TEXT NOT NULL CHECK (mime_type IN ('application/pdf','image/jpeg','image/png')),
  size_bytes BIGINT NOT NULL CHECK (size_bytes > 0 AND size_bytes <= 10485760),
  sha256 TEXT NOT NULL CHECK (sha256 ~ '^[0-9a-f]{64}$'),
  storage_key TEXT NOT NULL UNIQUE               -- path in the file store; bytes are not in the DB
  uploaded_by uuid NULL -> hr.app_users, is_active BOOLEAN NOT NULL DEFAULT true.
  Then add FKs hr.employees.photo_document_id and signature_document_id -> hr.documents.

hr.sensitive_reveals         (no updated_at; rakub_app SELECT only)
  id BIGINT GENERATED ALWAYS AS IDENTITY PK, user_id uuid NULL, employee_id uuid NOT NULL,
  field_name TEXT NOT NULL, revealed_at timestamptz NOT NULL DEFAULT now().

Link from step 04: ALTER hr.app_users ADD FK employee_id -> hr.employees and a
UNIQUE index on employee_id where not null (one user per employee).

Functions (SET search_path = hr, pg_temp):
- hr.current_employee_id() RETURNS uuid STABLE - the employee linked to the current user.
- hr.can_see_employee(p_employee_id uuid) RETURNS BOOLEAN STABLE, SECURITY INVOKER -
  true if the caller can SELECT that hr.employees row (so it follows the RLS below).
- hr.set_employee_secret(p_employee_id uuid, p_field TEXT, p_value TEXT) RETURNS void -
  p_field is 'nid' or 'etin'; encrypts with pgp_sym_encrypt using
  current_setting('app.enc_key'); stores the last 4 characters in *_last4. Needs edit
  permission on employee_records. Raises a clear error if app.enc_key is not set.
  NID must be 10, 13 or 17 digits; E-TIN 12 digits.
- hr.reveal_employee_secret(p_employee_id uuid, p_field TEXT) RETURNS TEXT -
  allowed only when hr.field_access('employee_records', p_field || '_enc') is not
  'hidden' and the caller can see the employee; writes hr.sensitive_reveals; raises
  'not permitted' otherwise. SECURITY DEFINER only for the insert into
  hr.sensitive_reveals.
- hr.employee_name_on(p_employee_id uuid, p_date DATE DEFAULT current_date) RETURNS
  hr.employee_names (the row valid on that date).
- hr.refresh_employee_current(p_as_of DATE DEFAULT current_date, p_employee_id uuid
  DEFAULT NULL) RETURNS INTEGER - sets the current_* columns from the history rows
  valid on p_as_of, for one employee or all; returns rows changed. The backend
  scheduler calls it daily (later step). AFTER INSERT/UPDATE triggers on postings,
  status history and class history call it for that employee.
EXECUTE to rakub_app; the STABLE ones also to rakub_report.

View hr.v_employee_list - one row per employee: ids, employee_no, personal_file_no,
current name_en and name_bn, designation short name, post name, office name, division
name (hr.office_of_level), status, class, joining_date, prl_start_date, is_sample.
Defined WITH (security_invoker = true) so RLS applies. SELECT to rakub_app, rakub_report.

Row-level security (ENABLE and FORCE):
- hr.employees SELECT: id = hr.current_employee_id(), OR
  (has_permission('employee_records','view') AND
   can_see_office(COALESCE(current_office_id, appointed_office_id))).
  INSERT: has_permission create AND can_see_office(appointed_office_id).
  UPDATE: has_permission edit AND can_see_office(COALESCE(current_office_id, appointed_office_id)).
- Every child table (names, addresses, postings, status, class, quotas, documents with
  employee_id): SELECT when hr.can_see_employee(employee_id); INSERT/UPDATE when
  can_see_employee AND has_permission('employee_records','create'/'edit').
  Postings additionally need can_see_office(office_id) for INSERT/UPDATE.
- hr.documents with employee_id NULL: SELECT/INSERT need has_all_offices().
- hr.sensitive_reveals: SELECT needs has_permission('audit_trail','view').

Functional rules
- No employee row or history row is ever deleted. Corrections close a period
  (effective_to) and add a new row.
- Identity numbers are only ever stored encrypted; only the last 4 characters are
  stored in clear for search and display.
- Every reveal of a full identity number is logged.
- PRL and retirement dates always follow date_of_birth and the parameters.
- current_* columns always match the history rows valid today after
  hr.refresh_employee_current runs.

Edge cases
- Date of birth after joining date, or age at joining under 18 -> rejected.
- A posting whose post does not allow the office level (e.g. 'manager' at a zone) -> rejected.
- Two postings overlapping by one day -> rejected.
- A future-dated transfer posting does not change current_office_id until
  refresh_employee_current runs with p_as_of on or after its date.
- reveal_employee_secret by a branch_manager (nid_enc hidden) -> 'not permitted',
  nothing logged.
- set_employee_secret without app.enc_key -> clear error, nothing stored.
- A document of 10,485,761 bytes or of type image/gif -> rejected.
- An employee whose user account is linked sees their own record even without the
  employee_records view permission.

Non-functional rules
- With 5,000 employees and RLS on, SELECT * FROM hr.v_employee_list for a zonal user
  returns in under 300 ms and for an all-offices user in under 800 ms on a developer
  laptop.
- Bengali text UTF-8 without BOM. Sample names are clearly fictitious.

Acceptance criteria (run as rakub_app; app.user_id = superadmin to build data;
app.enc_key set to a test value inside the test only; everything inside
BEGIN ... ROLLBACK; tests build their own offices and do not depend on sample data)
t35_employee_rules  A valid employee inserts; DOB after joining fails; age 17 at
                    joining fails; blood group 'C+' fails.
t36_file_no         personal_file_no is built as 'YYYY-YYYY-PPPP-NNNN' and the
                    running number rises by 1 for the next employee.
t37_prl_dates       DOB 1972-02-14 gives prl_start_date 2031-02-14 and
                    retirement_date 2032-02-13; changing DOB recalculates both.
t38_history         Overlapping name rows fail; closing the old row and adding a new
                    one works; employee_name_on returns the right name for a past
                    and a current date. Same check for postings.
t39_current_cache   A posting from today sets current office, designation and post; a
                    future-dated posting does not, until refresh_employee_current is
                    called with p_as_of = that date; a 'manager' post at a zone fails.
t40_secrets         set_employee_secret stores ciphertext and last4 (ciphertext is
                    not the clear value); superadmin can reveal and a
                    sensitive_reveals row is written; a branch_manager gets
                    'not permitted'; without app.enc_key set_employee_secret fails.
t41_rls_offices     A zone-scoped user sees employees of the zone and its branches,
                    not of another zone; addresses follow the same rule; the user
                    cannot insert a posting into another zone.
t42_self_service    An employee_self_service user linked to employee A sees A's
                    record and addresses only, and none of employee B.
t43_documents       A gif or an 11 MB document fails; a document of an employee the
                    user cannot see is not visible.
t44_user_link       Linking two users to the same employee fails; the FK from
                    app_users.employee_id rejects an unknown id.
t45_scale           Inside the transaction, generate 5,000 employees with names and
                    postings across 50 test branches; v_employee_list for a zonal
                    user returns its rows in under 300 ms and for superadmin all
                    5,000 rows in under 800 ms. Print the timings.
Each test prints 'OK tNN_name' when it passes and raises an error naming the test
when it fails.

Assumptions
- Steps 01-04 are applied and tests t01-t34 pass.
- The meaning of "Post Code" in the Personal File No. is to be confirmed by RAKUB;
  file_post_code is entered by HR until then.
- The backend supplies app.enc_key from a secure setting on each request; the key is
  never stored in the database or in files.
- Uploading file bytes to the file store is backend work in a later step.
