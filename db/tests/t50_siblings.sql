-- t50_siblings: relation 'cousin' fails (23514); linking a sibling to another RAKUB
-- employee works; linking a sibling to the employee themself fails (23514).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't50_siblings';

DO $$
DECLARE
  v_sa    uuid;
  v_dist  uuid;
  v_ho    uuid;
  v_div   uuid;
  v_a     uuid;
  v_b     uuid;
  v_sib   uuid;
  v_state text;
  v_msg   text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't50_siblings failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T50-HO', 'T50 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T50-DV', 'T50 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T50-A', '5001', '1985-01-01', 'ssc', 'male', '2010-01-01', v_div) RETURNING id INTO v_a;
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T50-B', '5001', '1988-01-01', 'ssc', 'female', '2012-01-01', v_div) RETURNING id INTO v_b;

  -- relation 'cousin'.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.employee_siblings (employee_id, name_en, relation)
    VALUES (v_a, 'T50 Cousin', 'cousin');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't50_siblings failed: relation cousin was accepted';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't50_siblings failed: relation cousin expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;

  -- A sibling who also works at RAKUB.
  INSERT INTO hr.employee_siblings (employee_id, name_en, relation, rakub_employee_id)
  VALUES (v_a, 'T50 Sister', 'sister', v_b) RETURNING id INTO v_sib;
  IF v_sib IS NULL THEN
    RAISE EXCEPTION 't50_siblings failed: a sibling linked to another RAKUB employee was not inserted';
  END IF;

  -- A sibling linked to the employee themself.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.employee_siblings (employee_id, name_en, relation, rakub_employee_id)
    VALUES (v_a, 'T50 Self', 'brother', v_a);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't50_siblings failed: a sibling linked to the employee themself was accepted';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't50_siblings failed: sibling linked to self expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't50_siblings failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't50_siblings failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t50_siblings
