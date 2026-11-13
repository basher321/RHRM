-- t15_close_rules: closing a zone with 2 active branches fails naming 2; closing a
-- branch without closed_on fails; closing the branches first, then the zone, succeeds;
-- a closed office still returns its full path.
-- Expected errors: check_violation (23514) from hr.check_office_parent (zone), and
-- check_violation on constraint offices_inactive_has_closed_on_ck (branch).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.user_id    = '00000000-0000-4000-8000-000000000015';
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't15_close_rules';

DO $$
DECLARE
  v_dist     uuid;
  v_ho       uuid;
  v_div      uuid;
  v_zone     uuid;
  v_br1      uuid;
  v_br2      uuid;
  v_expected text;
  v_state    text;
  v_msg      text;
  v_con      text;
BEGIN
  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  IF v_dist IS NULL THEN
    RAISE EXCEPTION 't15_close_rules failed: no districts found (run migrate.ps1 -Seed)';
  END IF;

  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T15-HO', 'T15 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;

  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T15-DV', 'T15 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T15-ZN', 'T15 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T15-BR1', 'T15 Branch 1', 'branch', v_zone, v_dist) RETURNING id INTO v_br1;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T15-BR2', 'T15 Branch 2', 'branch', v_zone, v_dist) RETURNING id INTO v_br2;

  -- A zone with 2 active branches cannot close.
  v_state := NULL;
  BEGIN
    UPDATE hr.offices SET is_active = false, closed_on = current_date WHERE id = v_zone;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't15_close_rules failed: a zone with 2 active branches was closed';
  ELSIF v_state <> '23514' OR position('has 2 active' IN v_msg) = 0 THEN
    RAISE EXCEPTION 't15_close_rules failed: closing the zone expected check_violation naming 2 active children, got %: %', v_state, v_msg;
  END IF;

  -- A branch cannot close without closed_on.
  v_state := NULL;
  BEGIN
    UPDATE hr.offices SET is_active = false WHERE id = v_br1;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_con = CONSTRAINT_NAME;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't15_close_rules failed: a branch was closed without closed_on';
  ELSIF v_state <> '23514' OR v_con IS DISTINCT FROM 'offices_inactive_has_closed_on_ck' THEN
    RAISE EXCEPTION 't15_close_rules failed: closing without closed_on expected check_violation on offices_inactive_has_closed_on_ck, got % (constraint %): %', v_state, v_con, v_msg;
  END IF;

  -- Branches first, then the zone: allowed.
  UPDATE hr.offices SET is_active = false, closed_on = current_date WHERE id IN (v_br1, v_br2);
  UPDATE hr.offices SET is_active = false, closed_on = current_date WHERE id = v_zone;

  IF (SELECT is_active FROM hr.offices WHERE id = v_zone) THEN
    RAISE EXCEPTION 't15_close_rules failed: zone is still active after its branches were closed';
  END IF;

  -- A closed office keeps its full path.
  SELECT name_en || ' > T15 Division > T15 Zone > T15 Branch 1' INTO v_expected
    FROM hr.offices WHERE id = v_ho;
  IF hr.office_path(v_br1) IS DISTINCT FROM v_expected THEN
    RAISE EXCEPTION 't15_close_rules failed: office_path of a closed branch = "%", expected "%"',
      hr.office_path(v_br1), v_expected;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't15_close_rules failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't15_close_rules failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t15_close_rules
