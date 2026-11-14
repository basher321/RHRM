# 06 - Employee background

Purpose
Complete the employee information module (M01) with educational qualifications,
banking diploma, other professional degrees, computer literacy, prior experience and
siblings, under the same office-based access as the employee record.

Scope
Exactly these files:
1. db/migrations/006_employee_background.sql - everything in Contract.
2. db/seed/006_education_masters.sql - exam levels and education boards. Safe to run twice.
3. db/seed/sample/106_sample_background.sql - background rows for the sample employees
   from step 05 (is_sample employees only). Safe to run twice.
4. db/tests/t46..t52 - one file per acceptance criterion.
Nothing else.

Contract
All tables: uuid id PK, created_at, updated_at, standard triggers attached, default
privileges from step 01 (no DELETE for rakub_app). Child tables carry
employee_id uuid NOT NULL -> hr.employees and use the same RLS pattern as step 05
child tables (SELECT when hr.can_see_employee; INSERT/UPDATE also need
employee_records create/edit). ENABLE and FORCE RLS on each.

Shared duration columns (where listed): duration_value SMALLINT NULL CHECK (> 0),
duration_unit TEXT NULL CHECK (duration_unit IN ('days','weeks','months','years')),
CHECK ((duration_value IS NULL) = (duration_unit IS NULL)).

hr.exam_levels (master: is_active, sort_order)
  level_code TEXT UNIQUE NOT NULL, name_en TEXT NOT NULL, name_bn TEXT NULL,
  level_rank SMALLINT NOT NULL UNIQUE      -- higher = higher qualification
  needs_board BOOLEAN NOT NULL DEFAULT false.

hr.education_boards (master: is_active, sort_order)
  board_code TEXT UNIQUE NOT NULL, name_en TEXT NOT NULL, name_bn TEXT NULL.

hr.employee_education
  employee_id, exam_level_id NOT NULL -> hr.exam_levels,
  exam_name TEXT NOT NULL (e.g. 'B.Sc. (Hons)'), group_subject TEXT NULL,
  institution TEXT NOT NULL, board_id uuid NULL -> hr.education_boards,
  university_name TEXT NULL,
  passing_year SMALLINT NOT NULL,
  result_type TEXT NOT NULL CHECK (result_type IN ('division','class','gpa','cgpa','grade','pass')),
  result_text TEXT NULL (e.g. '1st Division'),
  gpa_x100 INTEGER NULL, gpa_scale_x100 INTEGER NULL CHECK (gpa_scale_x100 IN (400, 500)),
  certificate_document_id uuid NULL -> hr.documents.
  CHECKs: result_type in (gpa, cgpa) requires gpa_x100 and gpa_scale_x100 with
  0 < gpa_x100 <= gpa_scale_x100; other types require result_text.
  Trigger: board_id required when the level needs_board; passing_year between
  year(date_of_birth) + 10 and the current year.
  UNIQUE (employee_id, exam_level_id, exam_name).

hr.employee_banking_diplomas
  employee_id, exam TEXT NOT NULL CHECK (exam IN ('jaibb','daibb','other')),
  exam_other_name TEXT NULL, part TEXT NOT NULL CHECK (part IN ('part_1','part_2','full')),
  passed_month DATE NOT NULL CHECK (extract(day from passed_month) = 1),
  remarks TEXT NULL,
  CHECK ((exam = 'other') = (exam_other_name IS NOT NULL)),
  UNIQUE (employee_id, exam, exam_other_name, part).

hr.employee_professional_degrees
  employee_id, degree TEXT NOT NULL, institution TEXT NOT NULL,
  duration_value, duration_unit, passing_year SMALLINT NOT NULL, remarks TEXT NULL.

hr.employee_computer_courses
  employee_id, course_title TEXT NOT NULL, institution TEXT NOT NULL,
  duration_value, duration_unit, passing_date DATE NOT NULL.

hr.employee_prior_experience
  employee_id, organisation TEXT NOT NULL, designation_text TEXT NULL,
  from_date DATE NOT NULL, to_date DATE NOT NULL, is_government BOOLEAN NOT NULL DEFAULT false,
  remarks TEXT NULL, CHECK (to_date >= from_date).
  Trigger: to_date must be before the employee's joining_date.

hr.employee_siblings
  employee_id, name_en TEXT NOT NULL, name_bn TEXT NULL,
  relation TEXT NOT NULL CHECK (relation IN ('brother','sister')),
  date_of_birth DATE NULL, occupation TEXT NULL, address TEXT NULL, mobile TEXT NULL,
  rakub_employee_id uuid NULL -> hr.employees    -- when the sibling also works at RAKUB
  CHECK (rakub_employee_id IS NULL OR rakub_employee_id <> employee_id).

Functions (SET search_path = hr, pg_temp; STABLE; EXECUTE to rakub_app, rakub_report):
- hr.duration_between(p_from DATE, p_to DATE) RETURNS TEXT - e.g. '1 yr 8 mo',
  '3 mo', '2 yrs'; days are dropped.
- hr.highest_education(p_employee_id uuid) RETURNS hr.employee_education - the row
  with the highest level_rank (latest passing_year breaks ties).

Views (WITH (security_invoker = true); SELECT to rakub_app, rakub_report):
- hr.v_employee_highest_education: employee_id, exam_name, level name, institution,
  passing_year, result shown as text ('GPA 5.00 of 5', '1st Class').
- hr.v_employee_experience: prior experience with the duration_between text.

Seed (db/seed/006_education_masters.sql)
Exam levels (level_code rank): jsc 10, ssc 20, dakhil 21, o_level 22, hsc 30, alim 31,
a_level 32, diploma 35, bachelor_pass 40, bachelor_hons 45, masters 50, mphil 60,
phd 70, other 5. needs_board = true for jsc, ssc, dakhil, hsc, alim.
Boards: dhaka, rajshahi, cumilla, jashore, chattogram, barishal, sylhet, dinajpur,
mymensingh, madrasah, technical (official English names, Bengali names).

Functional rules
- Rows are never deleted; corrections are updates (audited).
- GPA is an integer x100; no float or numeric column is added.
- Background data is visible exactly to those who can see the employee.

Edge cases
- GPA 5.50 on a 5.00 scale -> rejected.
- SSC with no board -> rejected; a Masters with no board -> allowed.
- Passing year earlier than birth year + 10, or in the future -> rejected.
- Prior experience ending on or after the RAKUB joining date -> rejected.
- banking diploma passed_month '2003-06-15' -> rejected (must be the 1st).
- A sibling linked to the same employee -> rejected.
- Two education rows with the same level but different exam names -> allowed.

Non-functional rules
- Index every employee_id column. Background lookups for one employee use an index.
- UTF-8 without BOM.

Acceptance criteria (run as rakub_app; app.user_id = superadmin to build data;
everything inside BEGIN ... ROLLBACK; tests build their own offices and employees)
t46_education      A valid SSC (GPA 500/500) and Masters insert; GPA 550/500 fails;
                   SSC without board fails; passing year in the future fails.
t47_highest        highest_education returns the Masters row; the view shows
                   'GPA 5.00 of 5' style text for a GPA row.
t48_diploma        Duplicate JAIBB part_1 fails; passed_month not on the 1st fails;
                   exam 'other' without a name fails.
t49_experience     to_date before from_date fails; to_date on the joining date fails;
                   duration_between('1996-04-01','1997-12-15') = '1 yr 8 mo'.
t50_siblings       relation 'cousin' fails; linking a sibling to another RAKUB
                   employee works; linking to self fails.
t51_rls_background A zone-scoped user sees education rows of employees in its zone
                   only; an employee_self_service user sees only their own rows and
                   cannot insert rows for another employee.
t52_masters_seed   11 boards and 14 exam levels exist; level ranks are unique.
Each test prints 'OK tNN_name' when it passes and raises an error naming the test
when it fails.

Assumptions
- Steps 01-05 are applied and tests t01-t45 pass.
