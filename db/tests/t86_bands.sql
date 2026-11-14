-- t86_bands: acr_band_for(9200) = very_good; acr_band_for(4000) = below_average with
-- is_adverse true; a band overlapping an existing one fails (23P01).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't86_bands';

DO $$
DECLARE
  v_sa    uuid;
  v_band  hr.acr_score_bands%ROWTYPE;
  v_state text;
  v_msg   text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't86_bands failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT * INTO v_band FROM hr.acr_band_for(9200);
  IF v_band.band_code IS DISTINCT FROM 'very_good' THEN
    RAISE EXCEPTION 't86_bands failed: acr_band_for(9200) is %, expected very_good', v_band.band_code;
  END IF;

  SELECT * INTO v_band FROM hr.acr_band_for(4000);
  IF v_band.band_code IS DISTINCT FROM 'below_average' OR v_band.is_adverse IS DISTINCT FROM true THEN
    RAISE EXCEPTION 't86_bands failed: acr_band_for(4000) is % (adverse %), expected below_average and adverse',
      v_band.band_code, v_band.is_adverse;
  END IF;

  v_state := NULL;
  BEGIN
    INSERT INTO hr.acr_score_bands (band_code, name_en, min_x100, max_x100)
    VALUES ('t86_overlap', 'T86 overlapping band', 9000, 9100);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't86_bands failed: an overlapping band was accepted';
  ELSIF v_state <> '23P01' THEN
    RAISE EXCEPTION 't86_bands failed: overlapping band expected exclusion_violation (23P01), got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't86_bands failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't86_bands failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t86_bands
