-- 001_parameters_and_sequences.sql
-- Starter system parameters and document number sequences. Run as rakub_owner
-- (db/tools/migrate.ps1 -Seed). Safe to run more than once.
--
-- Values marked CONFIRM WITH RAKUB are placeholders. Change them by inserting a new
-- row with a later effective_from, not by editing this file after it has been run.

BEGIN;

INSERT INTO hr.system_parameters
  (param_key, category, value_type, param_value, effective_from, description_en)
VALUES
  ('session_timeout_minutes', 'security',   'integer', '15',   '2000-01-01',
   'Minutes of inactivity before a user session ends'),
  ('password_min_length',     'security',   'integer', '10',   '2000-01-01',
   'Minimum number of characters in a user password'),
  ('password_expiry_days',    'security',   'integer', '90',   '2000-01-01',
   'Days after which a user password must be changed'),
  ('max_failed_logins',       'security',   'integer', '5',    '2000-01-01',
   'Failed login attempts allowed before the account is locked'),
  ('retirement_age_years',    'functional', 'integer', '59',   '2000-01-01',
   'Age in years at which an employee retires (placeholder: CONFIRM WITH RAKUB)'),
  ('prl_months',              'functional', 'integer', '12',   '2000-01-01',
   'Length of post-retirement leave (PRL) in months (placeholder: CONFIRM WITH RAKUB)'),
  ('fiscal_year_start_month', 'functional', 'integer', '7',    '2000-01-01',
   'Calendar month in which the fiscal year starts (7 = July)'),
  ('pf_contribution_min_bps', 'financial',  'bps',     '500',  '2000-01-01',
   'Minimum employee provident fund contribution, in basis points of basic pay (500 = 5%)'),
  ('pf_contribution_max_bps', 'financial',  'bps',     '2500', '2000-01-01',
   'Maximum employee provident fund contribution, in basis points of basic pay (2500 = 25%)'),
  ('pf_interest_rate_bps',    'financial',  'bps',     '1300', '2000-01-01',
   'Annual interest rate credited to provident fund balances, in basis points (placeholder: CONFIRM WITH RAKUB)'),
  ('base_currency',           'financial',  'text',    'BDT',  '2000-01-01',
   'Currency code for all money amounts')
ON CONFLICT (param_key, effective_from) DO NOTHING;

INSERT INTO hr.number_sequences (seq_key, prefix, pad_width, description_en)
VALUES
  ('personal_file_no',        '',     4, 'Employee personal file number'),
  ('pf_index_no',             '',     5, 'Provident fund index number'),
  ('authorised_signature_no', '',     5, 'Authorised signature number'),
  ('office_order_no',         'HRD-', 6, 'HR division office order number')
ON CONFLICT (seq_key) DO NOTHING;

COMMIT;
