-- 009_parameters.sql
-- Parameters for specs/09 (migration 010_transfer_promotion_manpower).
-- Run as rakub_owner (db/tools/migrate.ps1 -Seed). Safe to run more than once.

BEGIN;

INSERT INTO hr.system_parameters
  (param_key, category, value_type, param_value, effective_from, description_en)
VALUES
  ('long_stay_years', 'functional', 'integer', '3', '2000-01-01',
   'Years at one office after which an employee appears on the long-stay list')
ON CONFLICT DO NOTHING;

COMMIT;
