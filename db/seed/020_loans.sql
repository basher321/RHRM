-- 020_loans.sql
-- Loan types and number sequences for specs/20 (migration 020_loans).
-- Run as rakub_owner (db/tools/migrate.ps1 -Seed). Safe to run more than once.
-- All figures are provisional: CONFIRM WITH RAKUB.

BEGIN;

INSERT INTO hr.number_sequences (seq_key, prefix, pad_width, description_en)
VALUES ('loan_application_no', 'LAP-', 6, 'Loan application number'),
       ('loan_no',             'LN-',  6, 'Loan number')
ON CONFLICT (seq_key) DO NOTHING;

INSERT INTO hr.loan_types (loan_type_code, name_en, default_interest_bps, ceiling_poisha, ceiling_basic_months,
                           max_installments, requires_confirmation, is_provisional, sort_order)
VALUES ('house_building', 'House building loan', 500, 200000000, NULL, 120, true, true, 10),
       ('motorcycle',     'Motorcycle loan',     500,  20000000, NULL,  60, true, true, 20),
       ('computer',       'Computer loan',       500,  10000000, NULL,  36, true, true, 30),
       ('other',          'Other loan',          500,  10000000, NULL,  36, true, true, 40)
ON CONFLICT (loan_type_code) DO NOTHING;

COMMIT;
