-- t10_geo_readonly: INSERT and UPDATE on hr.geo_districts by rakub_app fail with
-- permission denied (SQLSTATE 42501).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.user_id    = '00000000-0000-4000-8000-000000000010';
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't10_geo_readonly';

DO $$
DECLARE
  v_state text;
  v_msg   text;
BEGIN
  -- INSERT must be refused.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.geo_districts (geo_division_id, code, name_en, name_bn)
    SELECT id, 'DS-T10', 'T10 District', 'T10' FROM hr.geo_divisions LIMIT 1;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't10_geo_readonly failed: INSERT into hr.geo_districts succeeded';
  ELSIF v_state <> '42501' THEN
    RAISE EXCEPTION 't10_geo_readonly failed: INSERT expected permission denied (42501), got %: %', v_state, v_msg;
  END IF;

  -- UPDATE must be refused.
  v_state := NULL;
  BEGIN
    UPDATE hr.geo_districts SET name_en = name_en WHERE code = 'DS-81';
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't10_geo_readonly failed: UPDATE of hr.geo_districts succeeded';
  ELSIF v_state <> '42501' THEN
    RAISE EXCEPTION 't10_geo_readonly failed: UPDATE expected permission denied (42501), got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't10_geo_readonly failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't10_geo_readonly failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t10_geo_readonly
