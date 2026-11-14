-- 003_masters.sql
-- Starter rows for the master lists created by migration 003_masters.
-- Run as rakub_owner (db/tools/migrate.ps1 -Seed). Safe to run more than once:
-- every insert is ON CONFLICT DO NOTHING and steps are generated only for grades
-- that have none.
-- UTF-8 without a byte-order mark.
--
-- Provisional data (CONFIRM WITH RAKUB):
--   * designations.grade_confirmed = false for every row; ICT and engineering ranks
--     are placed provisionally;
--   * pay_grades.steps_verified = false for grades 2-5 (checked against the gazette later);
--   * leave_types.rules_confirmed = false for every row.

BEGIN;

-- Pay scale: National Pay Scale 2015 -------------------------------------------------

INSERT INTO hr.pay_scales
  (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha, is_current)
VALUES
  ('nps_2015', 'National Pay Scale 2015', '2015-07-01', 500, 1000, true)
ON CONFLICT (scale_code) DO NOTHING;

-- Grades: start and max basic in taka, stored x100 as poisha.
INSERT INTO hr.pay_grades
  (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha, steps_verified)
SELECT s.id, v.grade_no, v.start_taka * 100, v.max_taka * 100, v.verified
  FROM hr.pay_scales s
 CROSS JOIN (VALUES
    ( 1::smallint, 78000::bigint, 78000::bigint, true),
    ( 2, 66000, 76490, false),
    ( 3, 56500, 74400, false),
    ( 4, 50000, 71200, false),
    ( 5, 43000, 69850, false),
    ( 6, 35500, 67010, true),
    ( 7, 29000, 63410, true),
    ( 8, 23000, 55470, true),
    ( 9, 22000, 53060, true),
    (10, 16000, 38640, true),
    (11, 12500, 30230, true),
    (12, 11300, 27300, true),
    (13, 11000, 26590, true),
    (14, 10200, 24680, true),
    (15,  9700, 23490, true),
    (16,  9300, 22490, true),
    (17,  9000, 21800, true),
    (18,  8800, 21310, true),
    (19,  8500, 20570, true),
    (20,  8250, 20010, true)
  ) AS v (grade_no, start_taka, max_taka, verified)
 WHERE s.scale_code = 'nps_2015'
ON CONFLICT (pay_scale_id, grade_no) DO NOTHING;

-- Steps, only for grades that have none yet.
DO $$
DECLARE
  r record;
BEGIN
  FOR r IN
    SELECT g.id
      FROM hr.pay_grades g
      JOIN hr.pay_scales s ON s.id = g.pay_scale_id
     WHERE s.scale_code = 'nps_2015'
       AND NOT EXISTS (SELECT 1 FROM hr.pay_grade_steps st WHERE st.pay_grade_id = g.id)
     ORDER BY g.grade_no
  LOOP
    PERFORM hr.generate_grade_steps(r.id);
  END LOOP;
END
$$;

-- Designations ------------------------------------------------------------------------
-- rank_order: 1 = most senior. ICT and engineering ranks sit after the general officer
-- of the matching grade (provisional). Every default grade is provisional.

INSERT INTO hr.designations
  (desig_code, short_name, name_en, name_bn, staff_category, cadre, default_grade_no, rank_order)
VALUES
  ('md',                             'MD',         'Managing Director',              'ব্যবস্থাপনা পরিচালক',            'executive', 'general',     NULL,  1),
  ('dmd',                            'DMD',        'Deputy Managing Director',       'উপ-ব্যবস্থাপনা পরিচালক',         'executive', 'general',     2,     2),
  ('gm',                             'GM',         'General Manager',                'মহাব্যবস্থাপক',                  'executive', 'general',     3,     3),
  ('dgm',                            'DGM',        'Deputy General Manager',         'উপমহাব্যবস্থাপক',                'officer',   'general',     4,     4),
  ('senior_system_analyst',          'SSA',        'Senior System Analyst',          'সিনিয়র সিস্টেম এনালিস্ট',        'officer',   'ict',         NULL,  5),
  ('agm',                            'AGM',        'Assistant General Manager',      'সহকারী মহাব্যবস্থাপক',           'officer',   'general',     5,     6),
  ('system_analyst',                 'SA',         'System Analyst',                 'সিস্টেম এনালিস্ট',               'officer',   'ict',         NULL,  7),
  ('executive_engineer',             'EE',         'Executive Engineer',             'নির্বাহী প্রকৌশলী',               'officer',   'engineering', NULL,  8),
  ('spo',                            'SPO',        'Senior Principal Officer',       'ঊর্ধ্বতন মুখ্য কর্মকর্তা',          'officer',   'general',     6,     9),
  ('senior_programmer',              'SP',         'Senior Programmer',              'সিনিয়র প্রোগ্রামার',              'officer',   'ict',         NULL, 10),
  ('po',                             'PO',         'Principal Officer',              'মুখ্য কর্মকর্তা',                 'officer',   'general',     7,    11),
  ('programmer',                     'Programmer', 'Programmer',                     'প্রোগ্রামার',                     'officer',   'ict',         NULL, 12),
  ('maintenance_engineer',           'ME',         'Maintenance Engineer',           'মেইনটেন্যান্স ইঞ্জিনিয়ার',         'officer',   'ict',         NULL, 13),
  ('so',                             'SO',         'Senior Officer',                 'ঊর্ধ্বতন কর্মকর্তা',               'officer',   'general',     8,    14),
  ('assistant_programmer',           'AP',         'Assistant Programmer',           'সহকারী প্রোগ্রামার',               'officer',   'ict',         NULL, 15),
  ('assistant_maintenance_engineer', 'AME',        'Assistant Maintenance Engineer', 'সহকারী মেইনটেন্যান্স ইঞ্জিনিয়ার',   'officer',   'ict',         NULL, 16),
  ('officer',                        'Officer',    'Officer',                        'কর্মকর্তা',                       'officer',   'general',     9,    17),
  ('assistant_engineer',             'AE',         'Assistant Engineer',             'সহকারী প্রকৌশলী',                 'officer',   'engineering', NULL, 18),
  ('officer_cash',                   'CO',         'Officer (Cash)',                 'কর্মকর্তা (ক্যাশ)',                'officer',   'general',     NULL, 19),
  ('sub_assistant_engineer',         'SAE',        'Sub-Assistant Engineer',         'উপ-সহকারী প্রকৌশলী',              'staff',     'engineering', NULL, 20),
  ('cashier',                        'Cashier',    'Cashier',                        'ক্যাশিয়ার',                       'staff',     'general',     NULL, 21),
  ('supervisor',                     'Supervisor', 'Supervisor',                     'সুপারভাইজার',                     'staff',     'general',     NULL, 22),
  ('deo',                            'DEO',        'Data Entry Operator',            'ডাটা এন্ট্রি অপারেটর',             'staff',     'general',     NULL, 23),
  ('office_assistant',               'OA',         'Office Assistant',               'অফিস সহায়ক',                     'staff',     'general',     NULL, 24),
  ('security_guard',                 'SG',         'Security Guard',                 'নিরাপত্তা প্রহরী',                 'staff',     'general',     NULL, 25)
ON CONFLICT (desig_code) DO NOTHING;

-- Posts (the spec does not ask for name_bn here; left NULL) ---------------------------

INSERT INTO hr.posts (post_code, name_en, allowed_office_levels, is_head_of_office)
VALUES
  ('divisional_gm',      'Divisional General Manager', ARRAY['division'],         false),
  ('dao',                'Divisional Audit Officer',   ARRAY['div_audit'],        false),
  ('zm',                 'Zonal Manager',              ARRAY['zone'],             false),
  ('zao',                'Zonal Audit Officer',        ARRAY['zone_audit'],       false),
  ('manager',            'Branch Manager',             ARRAY['branch'],           true),
  ('second_officer',     'Second Officer',             ARRAY['branch'],           false),
  ('head_of_department', 'Head of Department',         ARRAY['head_office'],      false),
  ('field_officer',      'Field Officer',              ARRAY['branch', 'zone'],   false),
  ('cashier',            'Cashier',                    ARRAY['branch'],           false),
  ('desk_officer',       'Desk Officer',
     ARRAY['head_office', 'division', 'zone', 'div_audit', 'zone_audit'],        false),
  ('other',              'Other',
     ARRAY['head_office', 'division', 'zone', 'branch', 'div_audit', 'zone_audit',
           'training_institute', 'other'],                                       false)
ON CONFLICT (post_code) DO NOTHING;

-- Employee classes --------------------------------------------------------------------

INSERT INTO hr.employee_classes (class_code, name_en, name_bn, is_regular)
VALUES
  ('permanent',   'Permanent',   'স্থায়ী',        true),
  ('temporary',   'Temporary',   'অস্থায়ী',       false),
  ('outsourcing', 'Outsourcing', 'আউটসোর্সিং',    false),
  ('daily_basis', 'Daily Basis', 'দৈনিক ভিত্তিক',  false),
  ('contractual', 'Contractual', 'চুক্তিভিত্তিক',   false),
  ('deputation',  'Deputation',  'প্রেষণ',         false),
  ('attachment',  'Attachment',  'সংযুক্তি',       false),
  ('ad_hoc',      'Ad Hoc',      'অ্যাডহক',        false),
  ('other',       'Other',       'অন্যান্য',       false)
ON CONFLICT (class_code) DO NOTHING;

-- Employment statuses (name_bn NULL = term to be confirmed by RAKUB) ------------------

INSERT INTO hr.employment_statuses (status_code, name_en, name_bn, status_kind, draws_salary)
VALUES
  ('employed',               'Employed',                    'কর্মরত',                   'active',    true),
  ('prl',                    'Post-Retirement Leave (PRL)', 'অবসর-উত্তর ছুটি (পিআরএল)', 'prl',       true),
  ('suspended',              'Suspended',                   'সাময়িক বরখাস্ত',           'suspended', true),
  ('provisional_terminated', 'Provisionally Terminated',    NULL,                       'suspended', false),
  ('resigned',               'Resigned',                    'পদত্যাগকৃত',               'separated', false),
  ('retired',                'Retired',                     'অবসরপ্রাপ্ত',               'separated', false),
  ('self_retired',           'Voluntarily Retired',         'স্বেচ্ছা অবসরপ্রাপ্ত',       'separated', false),
  ('terminated',             'Terminated',                  NULL,                       'separated', false),
  ('force_terminated',       'Force Terminated',            NULL,                       'separated', false),
  ('dismissed',              'Dismissed',                   'বরখাস্ত',                  'separated', false),
  ('deceased',               'Deceased',                    'মৃত',                      'separated', false),
  ('cmm',                    'CMM',                         NULL,                       'other',     true)
ON CONFLICT (status_code) DO NOTHING;

-- Quota types -------------------------------------------------------------------------

INSERT INTO hr.quota_types (quota_code, name_en, name_bn)
VALUES
  ('freedom_fighter',       'Freedom Fighter',              'মুক্তিযোদ্ধা'),
  ('women',                 'Women',                        'নারী'),
  ('ansar_vdp',             'Ansar and VDP',                'আনসার ও গ্রাম প্রতিরক্ষা বাহিনী'),
  ('physically_challenged', 'Physically Challenged',        'শারীরিক প্রতিবন্ধী'),
  ('tribal',                'Tribal (Small Ethnic Groups)', 'ক্ষুদ্র নৃ-গোষ্ঠী'),
  ('other',                 'Other',                        'অন্যান্য')
ON CONFLICT (quota_code) DO NOTHING;

-- Religions ---------------------------------------------------------------------------

INSERT INTO hr.religions (religion_code, name_en, name_bn)
VALUES
  ('islam',        'Islam',        'ইসলাম'),
  ('hinduism',     'Hinduism',     'হিন্দু'),
  ('buddhism',     'Buddhism',     'বৌদ্ধ'),
  ('christianity', 'Christianity', 'খ্রিস্টান'),
  ('other',        'Other',        'অন্যান্য')
ON CONFLICT (religion_code) DO NOTHING;

-- Leave types (rules_confirmed = false for all: CONFIRM WITH RAKUB) -------------------

INSERT INTO hr.leave_types
  (leave_code, name_en, name_bn, pay_rule, accrual_rule, accrual_divisor, annual_quota_days,
   max_days_per_spell, max_times_in_service, gender_rule, is_encashable, needs_certificate,
   is_prl)
VALUES
  ('earned_full',  'Earned Leave (Full Average Pay)',   'অর্জিত ছুটি (পূর্ণ গড় বেতনে)',
     'full', 'per_duty_days',     11,   NULL, NULL, NULL, 'any',    true,  false, false),
  ('half_average', 'Earned Leave (Half Average Pay)',   'অর্জিত ছুটি (অর্ধ গড় বেতনে)',
     'half', 'per_duty_days',     12,   NULL, NULL, NULL, 'any',    false, false, false),
  ('casual',       'Casual Leave',                      'নৈমিত্তিক ছুটি',
     'full', 'per_calendar_year', NULL, 20,   NULL, NULL, 'any',    false, false, false),
  ('medical',      'Medical Leave',                     'চিকিৎসা ছুটি',
     'full', 'none',              NULL, NULL, NULL, NULL, 'any',    false, true,  false),
  ('maternity',    'Maternity Leave',                   'মাতৃত্বকালীন ছুটি',
     'full', 'none',              NULL, NULL, 180,  2,    'female', false, false, false),
  ('study',        'Study Leave',                       'শিক্ষা ছুটি',
     'half', 'none',              NULL, NULL, NULL, NULL, 'any',    false, false, false),
  ('prl',          'Post-Retirement Leave (PRL)',       'অবসর-উত্তর ছুটি',
     'full', 'none',              NULL, NULL, 365,  NULL, 'any',    false, false, true),
  ('without_pay',  'Extraordinary Leave (Without Pay)', 'অসাধারণ ছুটি (বিনা বেতনে)',
     'none', 'none',              NULL, NULL, NULL, NULL, 'any',    false, false, false)
ON CONFLICT (leave_code) DO NOTHING;

COMMIT;
