-- t07_fiscal: fiscal-year and PF-half helpers.
\set ON_ERROR_STOP 1
BEGIN;

DO $$
BEGIN
  IF hr.fiscal_year_of(DATE '2026-06-30') <> 2025 THEN
    RAISE EXCEPTION 't07_fiscal failed: fiscal_year_of(2026-06-30) = %, expected 2025', hr.fiscal_year_of(DATE '2026-06-30');
  END IF;
  IF hr.fiscal_year_of(DATE '2026-07-01') <> 2026 THEN
    RAISE EXCEPTION 't07_fiscal failed: fiscal_year_of(2026-07-01) = %, expected 2026', hr.fiscal_year_of(DATE '2026-07-01');
  END IF;
  IF hr.fiscal_year_label(2026::smallint) <> '2026-27' THEN
    RAISE EXCEPTION 't07_fiscal failed: fiscal_year_label(2026) = %, expected 2026-27', hr.fiscal_year_label(2026::smallint);
  END IF;
  IF hr.pf_half_of(DATE '2026-03-15') <> 'jan_jun' THEN
    RAISE EXCEPTION 't07_fiscal failed: pf_half_of(2026-03-15) = %, expected jan_jun', hr.pf_half_of(DATE '2026-03-15');
  END IF;
  IF hr.pf_half_of(DATE '2026-09-01') <> 'jul_dec' THEN
    RAISE EXCEPTION 't07_fiscal failed: pf_half_of(2026-09-01) = %, expected jul_dec', hr.pf_half_of(DATE '2026-09-01');
  END IF;
END
$$;

ROLLBACK;
\echo OK t07_fiscal
