-- 016_medical.sql
-- Provisional medical claim types and eligibility rules, and the medical claim number
-- sequence, for spec 16 (migration 017_medical_rewards).
-- Run as rakub_owner (db/tools/migrate.ps1 -Seed). Safe to run more than once: types
-- and the sequence are skipped when they exist; a rule is added only for a type that
-- has no rule from 2000-01-01.
-- RAKUB supplies its real claim types and rules; they replace these as new rule rows.
--
-- Rules (all provisional, effective 2000-01-01, grades 1-20, covers both, 100%):
--   max per claim Tk 50,000 for hospitalisation and surgery, Tk 10,000 for the others;
--   max per year Tk 1,00,000; no limit on the number of claims.

BEGIN;

INSERT INTO hr.number_sequences (seq_key, prefix, pad_width, description_en)
VALUES ('medical_claim_no', 'MED-', 6, 'Medical claim number')
ON CONFLICT (seq_key) DO NOTHING;

INSERT INTO hr.medical_claim_types (claim_type_code, name_en, needs_hospital, is_provisional, sort_order)
VALUES
  ('outdoor_treatment',  'Outdoor treatment',         false, true, 10),
  ('hospitalisation',    'Hospitalisation',           true,  true, 20),
  ('surgery',            'Surgery',                   true,  true, 30),
  ('maternity_delivery', 'Maternity / delivery',      true,  true, 40),
  ('medicine',           'Medicine',                  false, true, 50),
  ('spectacles',         'Spectacles',                false, true, 60),
  ('dental',             'Dental treatment',          false, true, 70),
  ('other',              'Other medical expenses',    false, true, 80)
ON CONFLICT (claim_type_code) DO NOTHING;

INSERT INTO hr.medical_eligibility_rules
  (claim_type_id, grade_from, grade_to, covers, reimburse_bps,
   max_per_claim_poisha, max_per_year_poisha, max_claims_per_year, min_service_months,
   effective_from, remarks)
SELECT t.id, 1, 20, 'both', 10000,
       CASE WHEN t.claim_type_code IN ('hospitalisation', 'surgery') THEN 5000000 ELSE 1000000 END,
       10000000, NULL, 0,
       DATE '2000-01-01', 'Provisional rule; replace with RAKUB''s rule'
  FROM hr.medical_claim_types t
 WHERE t.claim_type_code IN ('outdoor_treatment', 'hospitalisation', 'surgery', 'maternity_delivery',
                             'medicine', 'spectacles', 'dental', 'other')
   AND NOT EXISTS (SELECT 1 FROM hr.medical_eligibility_rules r
                    WHERE r.claim_type_id = t.id AND r.effective_from = DATE '2000-01-01');

COMMIT;
