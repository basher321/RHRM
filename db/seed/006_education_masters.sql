-- 006_education_masters.sql
-- Exam levels and education boards for specs/06 (migration 007_employee_background).
-- Run as rakub_owner (db/tools/migrate.ps1 -Seed). Safe to run more than once
-- (ON CONFLICT DO NOTHING). UTF-8 without a byte-order mark.
-- Exam level Bengali names are left NULL (not asked for by the spec); RAKUB can fill
-- them from the application.

BEGIN;

-- Exam levels: level_rank higher = higher qualification.
INSERT INTO hr.exam_levels (level_code, name_en, level_rank, needs_board)
VALUES
  ('other',         'Other',                                 5, false),
  ('jsc',           'Junior School Certificate (JSC)',      10, true),
  ('ssc',           'Secondary School Certificate (SSC)',   20, true),
  ('dakhil',        'Dakhil',                               21, true),
  ('o_level',       'O Level',                              22, false),
  ('hsc',           'Higher Secondary Certificate (HSC)',   30, true),
  ('alim',          'Alim',                                 31, true),
  ('a_level',       'A Level',                              32, false),
  ('diploma',       'Diploma',                              35, false),
  ('bachelor_pass', 'Bachelor (Pass)',                      40, false),
  ('bachelor_hons', 'Bachelor (Honours)',                   45, false),
  ('masters',       'Masters',                              50, false),
  ('mphil',         'MPhil',                                60, false),
  ('phd',           'PhD',                                  70, false)
ON CONFLICT (level_code) DO NOTHING;

-- Education boards: official English and Bengali names.
INSERT INTO hr.education_boards (board_code, name_en, name_bn)
VALUES
  ('dhaka',      'Board of Intermediate and Secondary Education, Dhaka',      'মাধ্যমিক ও উচ্চ মাধ্যমিক শিক্ষা বোর্ড, ঢাকা'),
  ('rajshahi',   'Board of Intermediate and Secondary Education, Rajshahi',   'মাধ্যমিক ও উচ্চ মাধ্যমিক শিক্ষা বোর্ড, রাজশাহী'),
  ('cumilla',    'Board of Intermediate and Secondary Education, Cumilla',    'মাধ্যমিক ও উচ্চ মাধ্যমিক শিক্ষা বোর্ড, কুমিল্লা'),
  ('jashore',    'Board of Intermediate and Secondary Education, Jashore',    'মাধ্যমিক ও উচ্চ মাধ্যমিক শিক্ষা বোর্ড, যশোর'),
  ('chattogram', 'Board of Intermediate and Secondary Education, Chattogram', 'মাধ্যমিক ও উচ্চ মাধ্যমিক শিক্ষা বোর্ড, চট্টগ্রাম'),
  ('barishal',   'Board of Intermediate and Secondary Education, Barishal',   'মাধ্যমিক ও উচ্চ মাধ্যমিক শিক্ষা বোর্ড, বরিশাল'),
  ('sylhet',     'Board of Intermediate and Secondary Education, Sylhet',     'মাধ্যমিক ও উচ্চ মাধ্যমিক শিক্ষা বোর্ড, সিলেট'),
  ('dinajpur',   'Board of Intermediate and Secondary Education, Dinajpur',   'মাধ্যমিক ও উচ্চ মাধ্যমিক শিক্ষা বোর্ড, দিনাজপুর'),
  ('mymensingh', 'Board of Intermediate and Secondary Education, Mymensingh', 'মাধ্যমিক ও উচ্চ মাধ্যমিক শিক্ষা বোর্ড, ময়মনসিংহ'),
  ('madrasah',   'Bangladesh Madrasah Education Board',                       'বাংলাদেশ মাদ্রাসা শিক্ষা বোর্ড'),
  ('technical',  'Bangladesh Technical Education Board',                      'বাংলাদেশ কারিগরি শিক্ষা বোর্ড')
ON CONFLICT (board_code) DO NOTHING;

COMMIT;
