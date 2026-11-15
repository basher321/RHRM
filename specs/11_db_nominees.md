# 11 - Nominees (M08)

Purpose
Record each employee's nominees per benefit scheme as dated, verified declarations
with shares totalling 100%, so later benefit steps can find the nominees valid on
any date.

Scope
Exactly these files:
1. db/migrations/011_nominees.sql - everything in Contract; ends with
   SELECT hr.assert_rls_conventions().
2. db/seed/011_nominee_schemes.sql - the 7 schemes. Safe to run twice.
3. db/seed/sample/111_sample_nominees.sql - SAMPLE verified declarations for most
   sample employees (leave a few without, for the missing report). Safe to run twice.
4. db/tests/t89..t95 - one file per acceptance criterion.
Nothing else.

Contract
All tables: uuid id PK, created_at, updated_at, standard triggers, default privileges
(no DELETE for rakub_app), RLS per CLAUDE.md. Resource: nominees.

A. hr.nominee_schemes (master: is_active, sort_order)
  scheme_code TEXT UNIQUE NOT NULL, name_en TEXT NOT NULL, name_bn TEXT NULL,
  required_for_active BOOLEAN NOT NULL DEFAULT false.
  Seed: pf (required), pension (required), gratuity (required), leave_encashment,
  death_donation, welfare_fund, other.
  Readable by every signed-in role; writes need nominees 'edit'.

B. hr.nominee_declarations
  employee_id NOT NULL -> hr.employees, scheme_id NOT NULL -> hr.nominee_schemes,
  declaration_date DATE NOT NULL, effective_from DATE NOT NULL, effective_to DATE NULL,
  signed_form_document_id uuid NULL -> hr.documents,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','submitted',
     'verified','rejected','superseded')),
  submitted_by uuid NULL, submitted_at timestamptz NULL,
  verified_by uuid NULL, verified_at timestamptz NULL, reject_reason TEXT NULL,
  remarks TEXT NULL.
  CHECK (effective_from >= declaration_date).
  EXCLUDE: periods of verified and superseded declarations for the same
  (employee_id, scheme_id) never overlap.
  Transitions: draft->submitted, submitted->verified, submitted->rejected,
  verified->superseded (only by the system when a newer one is verified).
  rejected and superseded never change.
  On submit: at least one nominee and shares total exactly 10000.
  On verify: verifier has nominees 'approve', is not submitted_by, can see the
  employee; any earlier verified declaration for the same employee and scheme whose
  period is open gets effective_to = new effective_from - 1 and status 'superseded'
  (in a SECURITY DEFINER function that checks the caller's permission first).
  A new declaration's effective_from must be after the current verified one's
  effective_from.

C. hr.nominees
  declaration_id NOT NULL -> hr.nominee_declarations,
  name_en TEXT NOT NULL, name_bn TEXT NULL,
  relation TEXT NOT NULL CHECK (relation IN ('wife','husband','son','daughter',
     'father','mother','brother','sister','grandson','granddaughter','other')),
  relation_other TEXT NULL, CHECK ((relation = 'other') = (relation_other IS NOT NULL)),
  date_of_birth DATE NOT NULL,
  share_bps INTEGER NOT NULL CHECK (share_bps > 0 AND share_bps <= 10000),
  id_kind TEXT NOT NULL CHECK (id_kind IN ('nid','birth_certificate','ssc','passport','none')),
  id_number_enc BYTEA NULL, id_last4 CHAR(4) NULL,
  guardian_name TEXT NULL, guardian_relation TEXT NULL,
  address TEXT NULL, mobile TEXT NULL,
  photo_document_id uuid NULL -> hr.documents, id_document_id uuid NULL -> hr.documents,
  comments TEXT NULL, sort_order SMALLINT NOT NULL DEFAULT 1.
  Rules (trigger): rows may be added or changed only while the declaration is
  'draft'; a nominee under 18 on the declaration_date needs guardian_name and
  guardian_relation; id_kind 'none' only for nominees under 18.
  hr.set_nominee_id(p_nominee_id uuid, p_value TEXT) - encrypts as
  hr.set_employee_secret does (app.enc_key required); only while draft.
  hr.reveal_nominee_id(p_nominee_id uuid) - needs nominees 'approve' or 'edit';
  logs to hr.sensitive_reveals with field_name 'nominee_id'.

D. Functions and views (SET search_path = hr, pg_temp; STABLE)
  hr.current_nominees(p_employee_id uuid, p_scheme_code TEXT, p_as_of DATE DEFAULT
  current_date) RETURNS SETOF hr.nominees - nominees of the verified (or superseded)
  declaration whose period covers p_as_of.
  hr.v_nominee_summary (security_invoker): employee, scheme, status of the latest
  declaration, effective_from, nominee count, share text ('60% Wife, 40% Son').
  hr.v_missing_nominees (security_invoker): employees with status kind 'active' or
  'prl' and, for each scheme with required_for_active, no verified declaration
  valid today; columns employee, office, scheme.

E. Access (RLS on declarations and nominees)
  SELECT when (nominees 'view' and can_see_employee(employee_id)) OR the declaration
  belongs to hr.current_employee_id().
  INSERT/UPDATE of a draft and draft->submitted: the employee themself, or a user with
  nominees 'create'/'edit' who can see the employee.
  submitted->verified/rejected: nominees 'approve' as in B.

Functional rules
- Shares are basis points and always total exactly 10000 for a submitted,
  verified or superseded declaration.
- Verified declarations and their nominees never change; changes are new
  declarations.
- History is complete: for any date, hr.current_nominees answers who the nominees were.
- Nominee ID numbers are stored encrypted only.
- Nothing is deleted.

Edge cases
- Submit with shares 6000 + 3000 -> rejected.
- A single nominee with 10000 -> allowed.
- Share 0 or 10001 -> rejected.
- Nominee aged 10 without guardian -> rejected.
- id_kind 'none' for an adult -> rejected.
- Submitter verifies their own declaration -> rejected.
- Editing a nominee of a submitted or verified declaration -> rejected.
- A new declaration with effective_from on or before the current one's -> rejected.
- Verifying a new PF declaration ends the old one the day before and marks it superseded.

Non-functional rules
- Index employee_id + scheme_id on declarations and declaration_id on nominees.

Acceptance criteria (run as rakub_app; tests build their own data inside
BEGIN ... ROLLBACK; app.enc_key is a dummy test value set only in the tests)
t89_schemes        7 schemes exist; pf, pension and gratuity are required_for_active.
t90_shares         Submitting 6000 + 3000 fails; 6000 + 4000 submits; share 0 and
                   10001 fail.
t91_minor          A 10-year-old nominee without guardian fails; with guardian works;
                   id_kind 'none' for an adult fails.
t92_versions       Verifying a second PF declaration supersedes the first with
                   effective_to = new effective_from - 1; current_nominees returns the
                   old set for a date before and the new set after; a new declaration
                   starting before the current one fails.
t93_checker_lock   The submitter cannot verify; a verifier with approve can; editing a
                   nominee of the verified declaration fails; rejecting needs a reason
                   (reject_reason NOT NULL when rejected - add this CHECK).
t94_self_service   An employee_self_service user drafts and submits their own
                   declaration, cannot see another employee's, and cannot verify.
t95_missing        v_missing_nominees lists an active employee with no verified PF
                   declaration and not one who has all three required schemes.
Each test prints 'OK tNN_name' when it passes and raises an error naming the test
when it fails.

Assumptions
- Steps 01-10 are applied and tests t01-t88 pass.
- Benefit payments that use nominees come in steps 18-20.
