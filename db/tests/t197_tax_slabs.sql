-- t197_tax_slabs: test slabs for fiscal year 2090, category 'general':
--   Tk 3,50,000 @ 0%, Tk 1,00,000 @ 5%, Tk 4,00,000 @ 10%, the rest @ 15%.
--   hr.tax_on_income(2090, 'general', 100000000)  (Tk 10,00,000):
--     0 + 10000000 x 500 + 40000000 x 1000 + 15000000 x 1500 = 67500000000 / 10000
--     = 6750000 (Tk 67,500)
--   hr.tax_on_income(2090, 'general', 30000000)   (Tk 3,00,000, below the first slab) = 0
--   hr.tax_on_income(2091, 'general', 100000000)  (no slabs) fails with P0002
--     mentioning 'no tax slabs'.
-- Fiscal years 2090 and 2091 must not exist before the test. Needs no seed tax figures.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't197_tax_slabs';

DO $$
DECLARE
  v_sa     uuid;
  v_tax    bigint;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't197_tax_slabs failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  IF EXISTS (SELECT 1 FROM hr.tax_years WHERE fiscal_year IN (2090, 2091)) THEN
    RAISE EXCEPTION 't197_tax_slabs failed: fiscal year 2090 or 2091 already exists; the test needs them unused';
  END IF;

  INSERT INTO hr.tax_years (fiscal_year) VALUES (2090);
  INSERT INTO hr.tax_slabs (fiscal_year, taxpayer_category, slab_order, slab_width_poisha, rate_bps) VALUES
    (2090, 'general', 1, 35000000, 0),
    (2090, 'general', 2, 10000000, 500),
    (2090, 'general', 3, 40000000, 1000),
    (2090, 'general', 4, NULL,     1500);

  v_tax := hr.tax_on_income(2090::smallint, 'general', 100000000);
  IF v_tax IS DISTINCT FROM 6750000 THEN
    RAISE EXCEPTION 't197_tax_slabs failed: tax on Tk 10,00,000 = %, expected 6750000', v_tax;
  END IF;
  v_tax := hr.tax_on_income(2090::smallint, 'general', 30000000);
  IF v_tax IS DISTINCT FROM 0 THEN
    RAISE EXCEPTION 't197_tax_slabs failed: tax on Tk 3,00,000 (below the first slab) = %, expected 0', v_tax;
  END IF;

  v_state := NULL;
  BEGIN
    v_tax := hr.tax_on_income(2091::smallint, 'general', 100000000);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't197_tax_slabs failed: a year without slabs returned %', v_tax;
  ELSIF v_state <> 'P0002' OR v_msg NOT LIKE '%no tax slabs%' THEN
    RAISE EXCEPTION 't197_tax_slabs failed: a year without slabs expected P0002 "no tax slabs", got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't197_tax_slabs failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't197_tax_slabs failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t197_tax_slabs
