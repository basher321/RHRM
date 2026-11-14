# 03 - Master lists

Purpose
Create the editable reference lists that employee, pay and leave records pick from:
designations, posts, pay scales with grades and steps, employee classes, employment
statuses, quota types, religions and leave types. RAKUB maintains these lists from
the application, without code changes.

Scope
Exactly these files:
1. db/migrations/003_masters.sql - everything in Contract.
2. db/seed/003_masters.sql - the starter rows listed in Seed. Safe to run twice.
3. db/tests/t17..t24 - one file per acceptance criterion.
No employee table and no leave ledger (later steps).

Contract
All tables: uuid id PK, created_at, updated_at, standard triggers attached, default
privileges from step 01 (rakub_app SELECT, INSERT, UPDATE; no DELETE). Every list
table has is_active BOOLEAN NOT NULL DEFAULT true and sort_order SMALLINT NOT NULL
DEFAULT 100. Codes are lower_snake_case TEXT, UNIQUE, and never reused.

hr.pay_scales
  scale_code TEXT UNIQUE NOT NULL, name_en TEXT NOT NULL,
  effective_from DATE NOT NULL, effective_to DATE NULL,
  annual_increment_bps INTEGER NOT NULL CHECK (annual_increment_bps BETWEEN 0 AND 5000),
  step_rounding_poisha BIGINT NOT NULL CHECK (step_rounding_poisha > 0),
  is_current BOOLEAN NOT NULL DEFAULT false.
  At most one row with is_current = true (partial unique index).

hr.pay_grades
  pay_scale_id uuid NOT NULL -> hr.pay_scales,
  grade_no SMALLINT NOT NULL CHECK (grade_no BETWEEN 1 AND 20),
  start_basic_poisha BIGINT NOT NULL CHECK (start_basic_poisha > 0),
  max_basic_poisha BIGINT NOT NULL, CHECK (max_basic_poisha >= start_basic_poisha),
  steps_verified BOOLEAN NOT NULL DEFAULT false,
  UNIQUE (pay_scale_id, grade_no).

hr.pay_grade_steps
  pay_grade_id uuid NOT NULL -> hr.pay_grades,
  step_no SMALLINT NOT NULL CHECK (step_no >= 1),
  basic_poisha BIGINT NOT NULL CHECK (basic_poisha > 0),
  UNIQUE (pay_grade_id, step_no), UNIQUE (pay_grade_id, basic_poisha).
  (No is_active / sort_order on this table.)

Function hr.generate_grade_steps(p_pay_grade_id uuid) RETURNS INTEGER
  Fails with a clear error if the grade already has steps. Otherwise inserts steps:
  step 1 = start_basic; each next step = previous x (1 + annual_increment_bps/10000),
  rounded UP to a multiple of step_rounding_poisha; stops when a step reaches or
  passes max_basic; the last step is capped at max_basic. Returns the number of steps.
  Integer arithmetic only (no float). EXECUTE to rakub_app.

hr.designations
  desig_code TEXT UNIQUE NOT NULL, short_name TEXT NOT NULL (e.g. 'SPO'),
  name_en TEXT NOT NULL, name_bn TEXT NULL,
  staff_category TEXT NOT NULL CHECK (staff_category IN ('executive','officer','staff')),
  cadre TEXT NOT NULL DEFAULT 'general' CHECK (cadre IN ('general','ict','engineering','other')),
  default_grade_no SMALLINT NULL CHECK (default_grade_no BETWEEN 1 AND 20),
  rank_order SMALLINT NOT NULL UNIQUE    -- 1 = most senior; used for seniority lists
  grade_confirmed BOOLEAN NOT NULL DEFAULT false.

hr.posts
  post_code TEXT UNIQUE NOT NULL, name_en TEXT NOT NULL, name_bn TEXT NULL,
  allowed_office_levels TEXT[] NOT NULL CHECK (cardinality(allowed_office_levels) > 0
    AND allowed_office_levels <@ ARRAY['head_office','division','zone','branch',
    'div_audit','zone_audit','training_institute','other']),
  is_head_of_office BOOLEAN NOT NULL DEFAULT false.

hr.employee_classes
  class_code TEXT UNIQUE NOT NULL, name_en TEXT NOT NULL, name_bn TEXT NULL,
  is_regular BOOLEAN NOT NULL DEFAULT false   -- true only for permanent staff

hr.employment_statuses
  status_code TEXT UNIQUE NOT NULL, name_en TEXT NOT NULL, name_bn TEXT NULL,
  status_kind TEXT NOT NULL CHECK (status_kind IN ('active','prl','suspended','separated','other')),
  draws_salary BOOLEAN NOT NULL.

hr.quota_types
  quota_code TEXT UNIQUE NOT NULL, name_en TEXT NOT NULL, name_bn TEXT NULL.

hr.religions
  religion_code TEXT UNIQUE NOT NULL, name_en TEXT NOT NULL, name_bn TEXT NULL.

hr.leave_types
  leave_code TEXT UNIQUE NOT NULL, name_en TEXT NOT NULL, name_bn TEXT NULL,
  pay_rule TEXT NOT NULL CHECK (pay_rule IN ('full','half','none')),
  accrual_rule TEXT NOT NULL CHECK (accrual_rule IN ('per_duty_days','per_calendar_year','none')),
  accrual_divisor SMALLINT NULL CHECK (accrual_divisor > 0),       -- e.g. 1 day per 11 duty days
  annual_quota_days SMALLINT NULL CHECK (annual_quota_days > 0),
  max_balance_days SMALLINT NULL, max_days_per_spell SMALLINT NULL,
  max_times_in_service SMALLINT NULL,
  gender_rule TEXT NOT NULL DEFAULT 'any' CHECK (gender_rule IN ('any','female','male')),
  is_encashable BOOLEAN NOT NULL DEFAULT false,
  needs_certificate BOOLEAN NOT NULL DEFAULT false,
  is_prl BOOLEAN NOT NULL DEFAULT false,
  rules_confirmed BOOLEAN NOT NULL DEFAULT false.
  CHECK (accrual_rule <> 'per_duty_days' OR accrual_divisor IS NOT NULL)
  CHECK (accrual_rule <> 'per_calendar_year' OR annual_quota_days IS NOT NULL)
  At most one active row with is_prl = true.

View hr.v_pay_grade_steps: scale_code, grade_no, step_no, basic_poisha, basic in taka
as TEXT formatted with thousands separators, steps_verified. SELECT to rakub_app and
rakub_report.

Seed (db/seed/003_masters.sql)
Pay scale: scale_code 'nps_2015', 'National Pay Scale 2015', effective_from 2015-07-01,
  annual_increment_bps 500, step_rounding_poisha 1000 (10 taka), is_current true.
Grades, start and max basic in taka (store x100 as poisha):
  1: 78000-78000   2: 66000-76490   3: 56500-74400   4: 50000-71200
  5: 43000-69850   6: 35500-67010   7: 29000-63410   8: 23000-55470
  9: 22000-53060  10: 16000-38640  11: 12500-30230  12: 11300-27300
 13: 11000-26590  14: 10200-24680  15: 9700-23490   16: 9300-22490
 17: 9000-21800   18: 8800-21310   19: 8500-20570   20: 8250-20010
  Call hr.generate_grade_steps for every grade. Set steps_verified = true for
  grades 1 and 6-20 only.
Designations (rank_order in this order, staff_category, default grade - ALL
  grade_confirmed = false):
  md 'MD' Managing Director (executive, NULL); dmd 'DMD' Deputy Managing Director
  (executive, 2); gm 'GM' General Manager (executive, 3); dgm 'DGM' Deputy General
  Manager (officer, 4); agm 'AGM' Assistant General Manager (officer, 5);
  spo 'SPO' Senior Principal Officer (officer, 6); po 'PO' Principal Officer
  (officer, 7); so 'SO' Senior Officer (officer, 8); officer 'Officer' Officer
  (officer, 9); officer_cash 'CO' Officer (Cash) (officer, NULL); cashier 'Cashier'
  Cashier (staff, NULL); supervisor 'Supervisor' Supervisor (staff, NULL);
  deo 'DEO' Data Entry Operator (staff, NULL); office_assistant 'OA' Office
  Assistant (staff, NULL); security_guard 'SG' Security Guard (staff, NULL).
  ICT cadre (officer, grade NULL): senior_system_analyst, system_analyst,
  senior_programmer, programmer, assistant_programmer, maintenance_engineer,
  assistant_maintenance_engineer.
  Engineering cadre (officer, grade NULL): executive_engineer, assistant_engineer,
  sub_assistant_engineer (staff).
  Put ICT and engineering ranks after general officers of the matching grade;
  exact order is provisional.
Posts (allowed levels): divisional_gm (division), dao (div_audit), zm (zone),
  zao (zone_audit), manager (branch; head of office), second_officer (branch),
  head_of_department (head_office), field_officer (branch, zone), cashier (branch),
  desk_officer (head_office, division, zone, div_audit, zone_audit), other (all levels).
Employee classes: permanent (is_regular), temporary, outsourcing, daily_basis,
  contractual, deputation, attachment, ad_hoc, other.
Employment statuses (kind, draws_salary): employed (active, yes), prl (prl, yes),
  suspended (suspended, yes - subsistence), provisional_terminated (suspended, no),
  resigned (separated, no), retired (separated, no), self_retired (separated, no),
  terminated (separated, no), force_terminated (separated, no), dismissed
  (separated, no), deceased (separated, no), cmm (other, yes).
Quota types: freedom_fighter, women, ansar_vdp, physically_challenged, tribal, other.
Religions: islam, hinduism, buddhism, christianity, other.
Leave types (ALL rules_confirmed = false):
  earned_full (full, per_duty_days, divisor 11, encashable)
  half_average (half, per_duty_days, divisor 12)
  casual (full, per_calendar_year, 20 days)
  medical (full, none, needs_certificate)
  maternity (full, none, female, max_days_per_spell 180, max_times_in_service 2)
  study (half, none)
  prl (full, none, is_prl, max_days_per_spell 365)
  without_pay (none, none)
Bengali names: fill name_bn for designations, classes, statuses, quotas, religions and
leave types with the standard Bangladesh government terms; leave NULL where unsure
and list those rows in your reply.

Functional rules
- Money is integer poisha; the increment rate is basis points; step generation uses
  integer arithmetic only.
- Master rows are never deleted; they are deactivated with is_active = false.
- Codes are permanent: a code is never renamed or reused.
- Only one pay scale is current at a time.
- Provisional data is flagged (grade_confirmed, steps_verified, rules_confirmed) so
  screens and reports can show "awaiting confirmation".

Edge cases
- generate_grade_steps on a grade that already has steps -> error, no rows added.
- Grade 1 (start = max) -> exactly 1 step.
- A post with an unknown office level -> rejected by CHECK.
- A leave type with per_duty_days and no divisor -> rejected.
- A second active PRL leave type -> rejected.
- Deactivating a designation leaves its rows readable.

Non-functional rules
- Seed is idempotent (ON CONFLICT DO NOTHING; steps generated only when a grade has none).
- UTF-8 without BOM for Bengali text.

Acceptance criteria (one test file each, run as rakub_app; changes inside BEGIN ... ROLLBACK)
t17_pay_scale      nps_2015 exists, is current, and has 20 grades; inserting a second
                   current scale fails.
t18_grade_steps    For grades 6 to 20 the last step equals max_basic exactly; grade 9
                   step 2 = 2310000 poisha; grade 1 has 1 step; steps rise strictly
                   in every grade; calling generate_grade_steps again fails.
t19_money_types    Every hr column whose name ends in _poisha is BIGINT, and every
                   column ending in _bps is INTEGER (checked from the catalog, so it
                   also guards later steps).
t20_designations   All 15 general designation codes exist; rank_order is unique;
                   every default_grade_no is NULL or 1-20; all have grade_confirmed = false.
t21_posts          Seeded posts have valid levels; inserting a post with level
                   'region' fails.
t22_class_status   9 employee classes and 12 statuses exist; every status has a kind;
                   a status with kind 'gone' fails.
t23_leave_types    casual has annual_quota_days 20; a per_duty_days type without a
                   divisor fails; a second active PRL type fails.
t24_master_rules   rakub_app can insert and deactivate a designation; DELETE fails
                   with permission denied; the insert wrote an audit.log row.
Each test prints 'OK tNN_name' when it passes and raises an error naming the test
when it fails.

Assumptions
- Steps 01 and 02 are applied and tests t01-t16 pass.
- Grade figures above are from the National Pay Scale 2015 gazette; grades 2-5 steps
  are verified against the gazette in a later step.
- RAKUB confirms the designation grades and leave rules later; until then they are
  flagged provisional.
