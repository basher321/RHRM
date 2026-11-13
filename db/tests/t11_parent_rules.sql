-- t11_parent_rules: a valid HO > division > zone > branch chain inserts; a zone under a
-- branch fails (insert and move) with an error naming both levels; a division with no
-- district fails. Expected errors: check_violation (23514) from hr.check_office_parent.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.user_id    = '00000000-0000-4000-8000-000000000011';
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't11_parent_rules';

DO $$
DECLARE
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone   uuid;
  v_zone2  uuid;
  v_branch uuid;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  IF v_dist IS NULL THEN
    RAISE EXCEPTION 't11_parent_rules failed: no districts found (run migrate.ps1 -Seed)';
  END IF;

  -- Only one active head office may exist: use it if present, else create a test one.
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T11-HO', 'T11 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;

  -- Valid chain.
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T11-DV', 'T11 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T11-ZN', 'T11 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T11-BR', 'T11 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T11-ZN2', 'T11 Zone 2', 'zone', v_div, v_dist) RETURNING id INTO v_zone2;

  -- A new zone under a branch.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
    VALUES ('T11-ZN-BAD', 'T11 Bad Zone', 'zone', v_branch, v_dist);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't11_parent_rules failed: a zone was inserted under a branch';
  ELSIF v_state <> '23514' OR position('level zone' IN v_msg) = 0 OR position('level branch' IN v_msg) = 0 THEN
    RAISE EXCEPTION 't11_parent_rules failed: zone under branch expected check_violation naming zone and branch, got %: %', v_state, v_msg;
  END IF;

  -- An existing zone moved under a branch.
  v_state := NULL;
  BEGIN
    UPDATE hr.offices SET parent_id = v_branch WHERE id = v_zone2;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't11_parent_rules failed: a zone was moved under a branch';
  ELSIF v_state <> '23514' OR position('level zone' IN v_msg) = 0 OR position('level branch' IN v_msg) = 0 THEN
    RAISE EXCEPTION 't11_parent_rules failed: moving zone under branch expected check_violation naming zone and branch, got %: %', v_state, v_msg;
  END IF;

  -- A division without a district.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
    VALUES ('T11-DV-BAD', 'T11 Bad Division', 'division', v_ho, NULL);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't11_parent_rules failed: a division with no district was inserted';
  ELSIF v_state <> '23514' OR position('geo_district_id' IN v_msg) = 0 THEN
    RAISE EXCEPTION 't11_parent_rules failed: division with no district expected check_violation naming geo_district_id, got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't11_parent_rules failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't11_parent_rules failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t11_parent_rules
