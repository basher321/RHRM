-- t09_geo_seed: 8 divisions and 64 districts exist; Rajshahi division has 8 districts
-- and Rangpur has 8; every district has a Bengali name.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.user_id    = '00000000-0000-4000-8000-000000000009';
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't09_geo_seed';

DO $$
DECLARE
  v_count int;
  v_state text;
  v_msg   text;
BEGIN
  SELECT count(*) INTO v_count FROM hr.geo_divisions;
  IF v_count <> 8 THEN
    RAISE EXCEPTION 't09_geo_seed failed: % divisions, expected 8 (run migrate.ps1 -Seed)', v_count;
  END IF;

  SELECT count(*) INTO v_count FROM hr.geo_districts;
  IF v_count <> 64 THEN
    RAISE EXCEPTION 't09_geo_seed failed: % districts, expected 64', v_count;
  END IF;

  SELECT count(*) INTO v_count
    FROM hr.geo_districts d JOIN hr.geo_divisions dv ON dv.id = d.geo_division_id
   WHERE dv.name_en = 'Rajshahi';
  IF v_count <> 8 THEN
    RAISE EXCEPTION 't09_geo_seed failed: Rajshahi division has % districts, expected 8', v_count;
  END IF;

  SELECT count(*) INTO v_count
    FROM hr.geo_districts d JOIN hr.geo_divisions dv ON dv.id = d.geo_division_id
   WHERE dv.name_en = 'Rangpur';
  IF v_count <> 8 THEN
    RAISE EXCEPTION 't09_geo_seed failed: Rangpur division has % districts, expected 8', v_count;
  END IF;

  SELECT count(*) INTO v_count FROM hr.geo_districts WHERE coalesce(btrim(name_bn), '') = '';
  IF v_count > 0 THEN
    RAISE EXCEPTION 't09_geo_seed failed: % district(s) have no Bengali name', v_count;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't09_geo_seed failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't09_geo_seed failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t09_geo_seed
