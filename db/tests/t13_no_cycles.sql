-- t13_no_cycles: re-parenting a division under its own branch fails with
-- check_violation (23514) whose message contains 'cycle'.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.user_id    = '00000000-0000-4000-8000-000000000013';
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't13_no_cycles';

DO $$
DECLARE
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone   uuid;
  v_branch uuid;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  IF v_dist IS NULL THEN
    RAISE EXCEPTION 't13_no_cycles failed: no districts found (run migrate.ps1 -Seed)';
  END IF;

  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T13-HO', 'T13 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;

  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T13-DV', 'T13 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T13-ZN', 'T13 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T13-BR', 'T13 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  v_state := NULL;
  BEGIN
    UPDATE hr.offices SET parent_id = v_branch WHERE id = v_div;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't13_no_cycles failed: a division was moved under its own branch';
  ELSIF v_state <> '23514' OR position('cycle' IN v_msg) = 0 THEN
    RAISE EXCEPTION 't13_no_cycles failed: expected check_violation containing cycle, got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't13_no_cycles failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't13_no_cycles failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t13_no_cycles
