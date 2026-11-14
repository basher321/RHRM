-- 015_training.sql
-- Parameters, the certificate number sequence and institutes for spec 15 (migration
-- 016_training).
-- Run as rakub_owner (db/tools/migrate.ps1 -Seed). Safe to run more than once.

BEGIN;

INSERT INTO hr.system_parameters
  (param_key, category, value_type, param_value, effective_from, description_en)
VALUES
  ('training_repeat_months', 'functional', 'integer', '12', '2000-01-01',
   'Months within which completing the same course again triggers the repeat check'),
  ('training_repeat_policy', 'functional', 'text', 'warn', '2000-01-01',
   'Repeat training: warn (confirm with a reason) or block')
ON CONFLICT DO NOTHING;

INSERT INTO hr.number_sequences (seq_key, prefix, pad_width, description_en)
VALUES ('training_certificate_no', '', 5, 'Training completion certificate number')
ON CONFLICT (seq_key) DO NOTHING;

INSERT INTO hr.training_institutes (institute_code, name_en, institute_kind, sort_order)
VALUES
  ('rti',  'RAKUB Training Institute',           'in_house',       10),
  ('bibm', 'BIBM',                               'external_local', 20),
  ('bbta', 'Bangladesh Bank Training Academy',   'external_local', 30)
ON CONFLICT (institute_code) DO NOTHING;

COMMIT;
