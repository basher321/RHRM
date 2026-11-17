-- t217_office_param: a zone override applies to its branches, not to another zone; the
-- global value applies elsewhere; hr.param still returns the global value.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't217_office_param';

DO $$
DECLARE
  v_sa     uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone_a uuid;
  v_zone_b uuid;
  v_br_a   uuid;
  v_br_b   uuid;
  v_value  text;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't217_office_param failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T217-HO', 'T217 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T217-DV', 'T217 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T217-ZA', 'T217 Zone A', 'zone', v_div, v_dist) RETURNING id INTO v_zone_a;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T217-ZB', 'T217 Zone B', 'zone', v_div, v_dist) RETURNING id INTO v_zone_b;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T217-A1', 'T217 Branch A1', 'branch', v_zone_a, v_dist) RETURNING id INTO v_br_a;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T217-B1', 'T217 Branch B1', 'branch', v_zone_b, v_dist) RETURNING id INTO v_br_b;

  -- Global 'G'; zone A override 'Z'; a branch B override that starts in the future.
  INSERT INTO hr.system_parameters
    (param_key, category, value_type, param_value, effective_from, description_en, office_id)
  VALUES
    ('t217_key', 'functional', 'text', 'G', '2000-01-01', 'T217 test parameter', NULL),
    ('t217_key', 'functional', 'text', 'Z', '2000-01-01', 'T217 test parameter', v_zone_a),
    ('t217_key', 'functional', 'text', 'F', current_date + 10, 'T217 test parameter', v_br_b);

  v_value := hr.param_for_office('t217_key', v_br_a);
  IF v_value <> 'Z' THEN
    RAISE EXCEPTION 't217_office_param failed: branch in zone A got %, expected Z', v_value;
  END IF;
  v_value := hr.param_for_office('t217_key', v_zone_a);
  IF v_value <> 'Z' THEN
    RAISE EXCEPTION 't217_office_param failed: zone A got %, expected Z', v_value;
  END IF;
  v_value := hr.param_for_office('t217_key', v_br_b);
  IF v_value <> 'G' THEN
    RAISE EXCEPTION 't217_office_param failed: branch in zone B got %, expected G', v_value;
  END IF;
  v_value := hr.param_for_office('t217_key', v_br_b, current_date + 10);
  IF v_value <> 'F' THEN
    RAISE EXCEPTION 't217_office_param failed: branch B on its override date got %, expected F', v_value;
  END IF;
  v_value := hr.param_for_office('t217_key', v_div);
  IF v_value <> 'G' THEN
    RAISE EXCEPTION 't217_office_param failed: division got %, expected G', v_value;
  END IF;
  v_value := hr.param('t217_key');
  IF v_value <> 'G' THEN
    RAISE EXCEPTION 't217_office_param failed: hr.param got %, expected the global G', v_value;
  END IF;

  -- A second global row for the same key and date is still refused (NULLS NOT DISTINCT).
  v_state := NULL;
  BEGIN
    INSERT INTO hr.system_parameters
      (param_key, category, value_type, param_value, effective_from, description_en)
    VALUES ('t217_key', 'functional', 'text', 'G2', '2000-01-01', 'T217 duplicate');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS DISTINCT FROM '23505' THEN
    RAISE EXCEPTION 't217_office_param failed: duplicate global row expected 23505, got %: %', v_state, v_msg;
  END IF;

  -- No value at all: the error names the key.
  v_state := NULL;
  BEGIN
    v_value := hr.param_for_office('t217_missing', v_br_a);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL OR v_msg NOT LIKE '%t217_missing%' THEN
    RAISE EXCEPTION 't217_office_param failed: missing key expected an error naming it, got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't217_office_param failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't217_office_param failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t217_office_param
