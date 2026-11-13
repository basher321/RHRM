-- t14_tree_funcs: office_descendants(HO) returns the whole test tree; office_ancestors
-- (branch) returns 4 rows; office_path(branch) returns the expected string;
-- office_of_level(branch, 'division') returns the division, also for a branch that
-- sits directly under the division.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.user_id    = '00000000-0000-4000-8000-000000000014';
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't14_tree_funcs';

DO $$
DECLARE
  v_dist     uuid;
  v_ho       uuid;
  v_div      uuid;
  v_zone     uuid;
  v_branch   uuid;
  v_branch2  uuid;
  v_count    int;
  v_expected text;
  v_actual   text;
  v_state    text;
  v_msg      text;
BEGIN
  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  IF v_dist IS NULL THEN
    RAISE EXCEPTION 't14_tree_funcs failed: no districts found (run migrate.ps1 -Seed)';
  END IF;

  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T14-HO', 'T14 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;

  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T14-DV', 'T14 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T14-ZN', 'T14 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T14-BR', 'T14 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T14-BR2', 'T14 Branch Under Division', 'branch', v_div, v_dist) RETURNING id INTO v_branch2;

  SELECT count(*) INTO v_count
    FROM hr.office_descendants(v_ho) AS d (id)
   WHERE d.id IN (v_ho, v_div, v_zone, v_branch, v_branch2);
  IF v_count <> 5 THEN
    RAISE EXCEPTION 't14_tree_funcs failed: office_descendants(HO) contains % of the 5 test-tree offices', v_count;
  END IF;

  SELECT count(*) INTO v_count FROM hr.office_ancestors(v_branch);
  IF v_count <> 4 THEN
    RAISE EXCEPTION 't14_tree_funcs failed: office_ancestors(branch) returned % rows, expected 4', v_count;
  END IF;

  SELECT name_en || ' > T14 Division > T14 Zone > T14 Branch' INTO v_expected
    FROM hr.offices WHERE id = v_ho;
  v_actual := hr.office_path(v_branch);
  IF v_actual IS DISTINCT FROM v_expected THEN
    RAISE EXCEPTION 't14_tree_funcs failed: office_path(branch) = "%", expected "%"', v_actual, v_expected;
  END IF;

  IF hr.office_of_level(v_branch, 'division') IS DISTINCT FROM v_div THEN
    RAISE EXCEPTION 't14_tree_funcs failed: office_of_level(branch, division) did not return the division';
  END IF;
  IF hr.office_of_level(v_branch2, 'division') IS DISTINCT FROM v_div THEN
    RAISE EXCEPTION 't14_tree_funcs failed: office_of_level for a branch directly under a division did not return that division';
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't14_tree_funcs failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't14_tree_funcs failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t14_tree_funcs
