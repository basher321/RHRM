-- 019_superannuation_welfare.sql
-- Parameters, the provisional pension slab, welfare schemes and the despatch_no number
-- sequence for specs/19 (migration 019_superannuation_welfare).
-- Run as rakub_owner (db/tools/migrate.ps1 -Seed). Safe to run more than once.
-- All values are provisional: CONFIRM WITH RAKUB.

BEGIN;

INSERT INTO hr.system_parameters
  (param_key, category, value_type, param_value, effective_from, description_en)
VALUES
  ('pension_commutation_bps', 'financial', 'bps', '5000', '2000-01-01',
   'Share of the gross pension that is commuted (CONFIRM WITH RAKUB)'),
  ('gratuity_per_taka', 'financial', 'integer', '230', '2000-01-01',
   'Gratuity paid per taka of commuted pension (CONFIRM WITH RAKUB)'),
  ('pension_medical_allowance_poisha', 'financial', 'poisha', '250000', '2000-01-01',
   'Monthly medical allowance of a pensioner (CONFIRM WITH RAKUB)'),
  ('prl_sanction_window_months', 'financial', 'integer', '6', '2000-01-01',
   'How many months before the PRL start a PRL sanction may be despatched (CONFIRM WITH RAKUB)')
ON CONFLICT DO NOTHING;

INSERT INTO hr.number_sequences (seq_key, prefix, pad_width, description_en)
VALUES ('despatch_no', 'DSP-', 6, 'Despatch number of benefit letters and welfare applications')
ON CONFLICT (seq_key) DO NOTHING;

-- The single provisional slab: 25 years and more, 90% gross pension, from 2000-01-01.
INSERT INTO hr.pension_service_slabs (min_years, max_years, gross_pension_bps, is_provisional, effective_from)
SELECT 25, NULL, 9000, true, DATE '2000-01-01'
 WHERE NOT EXISTS (SELECT 1 FROM hr.pension_service_slabs s
                    WHERE s.min_years = 25 AND s.max_years IS NULL AND s.effective_from = DATE '2000-01-01');

-- Welfare schemes (amounts provisional). PSC and 'other' scholarships have no exam level
-- (hr.exam_levels has no PSC level).
INSERT INTO hr.welfare_schemes (scheme_code, name_en, scheme_kind, exam_level_id, amount_poisha, max_months,
                                is_provisional, sort_order)
SELECT v.code, v.name_en, v.kind, l.id, v.amount_poisha, v.max_months, true, v.sort_order
  FROM (VALUES
    ('scholarship_psc',          'Scholarship - PSC',                       'scholarship',       NULL,  300000::bigint, NULL::smallint, 10),
    ('scholarship_jsc',          'Scholarship - JSC',                       'scholarship',       'jsc', 400000,         NULL,           20),
    ('scholarship_ssc',          'Scholarship - SSC',                       'scholarship',       'ssc', 500000,         NULL,           30),
    ('scholarship_hsc',          'Scholarship - HSC',                       'scholarship',       'hsc', 600000,         NULL,           40),
    ('scholarship_other',        'Scholarship - other',                     'scholarship',       NULL,  300000,         NULL,           50),
    ('donation_sudden_death',    'Donation on sudden death',                'one_time_donation', NULL,  10000000,       NULL,           60),
    ('donation_post_retirement', 'Donation after retirement',               'one_time_donation', NULL,  10000000,       NULL,           70),
    ('monthly_death_in_service', 'Monthly donation - death in service',     'monthly_donation',  NULL,  300000,         60,             80),
    ('monthly_post_retirement',  'Monthly donation - after retirement',     'monthly_donation',  NULL,  300000,         60,             90)
  ) AS v (code, name_en, kind, level_code, amount_poisha, max_months, sort_order)
  LEFT JOIN hr.exam_levels l ON l.level_code = v.level_code
ON CONFLICT (scheme_code) DO NOTHING;

COMMIT;
