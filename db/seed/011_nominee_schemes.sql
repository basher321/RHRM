-- 011_nominee_schemes.sql
-- Nominee schemes for specs/11 (migration 012_nominees): pf, pension and gratuity are
-- required for active staff; the other four are optional. Bengali names are left NULL.
-- Run as rakub_owner (db/tools/migrate.ps1 -Seed). Safe to run more than once.

BEGIN;

INSERT INTO hr.nominee_schemes (scheme_code, name_en, required_for_active, sort_order)
SELECT v.scheme_code, v.name_en, v.required_for_active, v.sort_order
  FROM (VALUES
    ('pf',               'Provident Fund',   true,  10),
    ('pension',          'Pension',          true,  20),
    ('gratuity',         'Gratuity',         true,  30),
    ('leave_encashment', 'Leave Encashment', false, 40),
    ('death_donation',   'Death Donation',   false, 50),
    ('welfare_fund',     'Welfare Fund',     false, 60),
    ('other',            'Other',            false, 70)
  ) AS v (scheme_code, name_en, required_for_active, sort_order)
 WHERE NOT EXISTS (SELECT 1 FROM hr.nominee_schemes s WHERE s.scheme_code = v.scheme_code);

COMMIT;
