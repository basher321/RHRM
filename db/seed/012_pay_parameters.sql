-- 012_pay_parameters.sql
-- Parameters for specs/12 (migration 013_pay_fixation).
-- Run as rakub_owner (db/tools/migrate.ps1 -Seed). Safe to run more than once.
-- Increment eligibility and the promotion fixation rule are to be confirmed by RAKUB.

BEGIN;

INSERT INTO hr.system_parameters
  (param_key, category, value_type, param_value, effective_from, description_en)
VALUES
  ('increment_month', 'functional', 'integer', '7', '2000-01-01',
   'Month of the annual increment date'),
  ('increment_day', 'functional', 'integer', '1', '2000-01-01',
   'Day of the annual increment date'),
  ('increment_min_service_months', 'functional', 'integer', '6', '2000-01-01',
   'Months of service since joining needed for an annual increment'),
  ('promotion_fixation_rule', 'functional', 'text', 'next_above', '2000-01-01',
   'How pay is fixed on promotion: next_above = lowest step above the current basic')
ON CONFLICT DO NOTHING;

COMMIT;
