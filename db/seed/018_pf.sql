-- 018_pf.sql
-- Parameters for specs/18 (migration 018_provident_fund).
-- Run as rakub_owner (db/tools/migrate.ps1 -Seed). Safe to run more than once.
-- pf_contribution_min_bps / pf_contribution_max_bps already exist (seed 001).
-- All values are provisional: CONFIRM WITH RAKUB.

BEGIN;

INSERT INTO hr.system_parameters
  (param_key, category, value_type, param_value, effective_from, description_en)
VALUES
  ('pf_interest_balance_bps', 'financial', 'bps', '1300', '2000-01-01',
   'PF interest rate on the opening balance of the fiscal year (CONFIRM WITH RAKUB)'),
  ('pf_interest_jul_dec_bps', 'financial', 'bps', '920', '2000-01-01',
   'PF interest rate on July-December subscriptions (CONFIRM WITH RAKUB)'),
  ('pf_interest_jan_jun_bps', 'financial', 'bps', '277', '2000-01-01',
   'PF interest rate on January-June subscriptions (CONFIRM WITH RAKUB)'),
  ('pf_refundable_max_installments', 'financial', 'integer', '48', '2000-01-01',
   'Maximum number of installments for a refundable PF advance (CONFIRM WITH RAKUB)'),
  ('pf_max_open_refundable', 'financial', 'integer', '1', '2000-01-01',
   'Maximum refundable PF advances approved or disbursed at the same time per account (CONFIRM WITH RAKUB)')
ON CONFLICT DO NOTHING;

COMMIT;
