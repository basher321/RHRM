-- 014_leave.sql
-- Parameters and leave-type flags for spec 14 (migration 015_leave).
-- Run as rakub_owner (db/tools/migrate.ps1 -Seed). Safe to run more than once.
-- Accrual rules, the casual quota, day counting and encashment limits are provisional
-- (CONFIRM WITH RAKUB); all are parameters or leave-type data.

BEGIN;

INSERT INTO hr.system_parameters
  (param_key, category, value_type, param_value, effective_from, description_en)
VALUES
  ('leave_encashment_max_days', 'functional', 'integer', '540', '2000-01-01',
   'Largest number of earned leave days that can be encashed'),
  ('leave_encashment_divisor_days', 'functional', 'integer', '30', '2000-01-01',
   'Days in a month for leave encashment: amount = basic x days / divisor')
ON CONFLICT DO NOTHING;

-- casual: working days, with a balance; earned_full and half_average: with a balance.
-- Only rows that still differ are updated, so a second run changes nothing.
UPDATE hr.leave_types
   SET day_count_rule = 'working', has_balance = true
 WHERE leave_code = 'casual'
   AND (day_count_rule, has_balance) IS DISTINCT FROM ('working', true);

UPDATE hr.leave_types
   SET has_balance = true
 WHERE leave_code IN ('earned_full', 'half_average')
   AND has_balance IS DISTINCT FROM true;

COMMIT;
