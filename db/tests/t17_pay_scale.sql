-- t17_pay_scale: nps_2015 exists, is current, and has 20 grades; inserting a second
-- current scale fails with unique_violation (23505).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.user_id    = '00000000-0000-4000-8000-000000000017';
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't17_pay_scale';

DO $$
DECLARE
  v_scale hr.pay_scales%ROWTYPE;
  v_count int;
  v_state text;
  v_msg   text;
BEGIN
  SELECT * INTO v_scale FROM hr.pay_scales WHERE scale_code = 'nps_2015';
  IF NOT FOUND THEN
    RAISE EXCEPTION 't17_pay_scale failed: pay scale nps_2015 not found (run migrate.ps1 -Seed)';
  END IF;
  IF NOT v_scale.is_current THEN
    RAISE EXCEPTION 't17_pay_scale failed: nps_2015 is not the current pay scale';
  END IF;

  SELECT count(*) INTO v_count FROM hr.pay_grades WHERE pay_scale_id = v_scale.id;
  IF v_count <> 20 THEN
    RAISE EXCEPTION 't17_pay_scale failed: nps_2015 has % grades, expected 20', v_count;
  END IF;

  v_state := NULL;
  BEGIN
    INSERT INTO hr.pay_scales
      (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha, is_current)
    VALUES ('t17_second', 'T17 Second Scale', '2030-07-01', 500, 1000, true);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't17_pay_scale failed: a second current pay scale was inserted';
  ELSIF v_state <> '23505' THEN
    RAISE EXCEPTION 't17_pay_scale failed: second current scale expected unique_violation (23505), got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't17_pay_scale failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't17_pay_scale failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t17_pay_scale
