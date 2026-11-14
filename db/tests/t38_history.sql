-- t38_history: overlapping name rows fail (exclusion_violation 23P01); closing the old
-- row and adding a new one works; employee_name_on returns the right name for a past
-- and a current date. Same check for postings, including an overlap of one day.
-- Periods are '[)': effective_to is the first day the row no longer applies.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't38_history';

DO $$
DECLARE
  v_sa     uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone   uuid;
  v_br1    uuid;
  v_br2    uuid;
  v_emp    uuid;
  v_name1  uuid;
  v_post1  uuid;
  v_desig  uuid;
  v_postid uuid;
  v_name   text;
  v_office uuid;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't38_history failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T38-HO', 'T38 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T38-DV', 'T38 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T38-ZN', 'T38 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T38-BR1', 'T38 Branch 1', 'branch', v_zone, v_dist) RETURNING id INTO v_br1;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T38-BR2', 'T38 Branch 2', 'branch', v_zone, v_dist) RETURNING id INTO v_br2;

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T38-1', '3801', '1985-01-01', 'ssc', 'female', '2010-01-01', v_br1)
  RETURNING id INTO v_emp;

  -- Names --------------------------------------------------------------------------
  INSERT INTO hr.employee_names (employee_id, name_en, father_name_en, mother_name_en, effective_from)
  VALUES (v_emp, 'T38 Old Name', 'T38 Father', 'T38 Mother', '1985-01-01')
  RETURNING id INTO v_name1;

  v_state := NULL;
  BEGIN
    INSERT INTO hr.employee_names (employee_id, name_en, father_name_en, mother_name_en, effective_from)
    VALUES (v_emp, 'T38 New Name', 'T38 Father', 'T38 Mother', '2020-01-01');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't38_history failed: an overlapping name row was accepted';
  ELSIF v_state <> '23P01' THEN
    RAISE EXCEPTION 't38_history failed: overlapping name expected exclusion_violation (23P01), got %: %', v_state, v_msg;
  END IF;

  UPDATE hr.employee_names SET effective_to = '2020-01-01' WHERE id = v_name1;
  INSERT INTO hr.employee_names (employee_id, name_en, father_name_en, mother_name_en,
                                 change_reason, effective_from)
  VALUES (v_emp, 'T38 New Name', 'T38 Father', 'T38 Mother', 'T38 name change', '2020-01-01');

  v_name := (hr.employee_name_on(v_emp, '2019-12-31')).name_en;
  IF v_name IS DISTINCT FROM 'T38 Old Name' THEN
    RAISE EXCEPTION 't38_history failed: name on 2019-12-31 is %, expected T38 Old Name', v_name;
  END IF;
  v_name := (hr.employee_name_on(v_emp, current_date)).name_en;
  IF v_name IS DISTINCT FROM 'T38 New Name' THEN
    RAISE EXCEPTION 't38_history failed: name today is %, expected T38 New Name', v_name;
  END IF;

  -- Postings -----------------------------------------------------------------------
  SELECT id INTO v_desig  FROM hr.designations WHERE desig_code = 'so';
  SELECT id INTO v_postid FROM hr.posts WHERE post_code = 'second_officer';

  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  VALUES (v_emp, v_br1, v_desig, v_postid, 'appointment', '2010-01-01')
  RETURNING id INTO v_post1;

  -- Close the first posting on 2021-01-02, then try one from 2021-01-01: one day overlap.
  UPDATE hr.employee_postings SET effective_to = '2021-01-02' WHERE id = v_post1;
  v_state := NULL;
  BEGIN
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    VALUES (v_emp, v_br2, v_desig, v_postid, 'transfer', '2021-01-01');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't38_history failed: postings overlapping by one day were accepted';
  ELSIF v_state <> '23P01' THEN
    RAISE EXCEPTION 't38_history failed: one-day posting overlap expected exclusion_violation (23P01), got %: %', v_state, v_msg;
  END IF;

  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  VALUES (v_emp, v_br2, v_desig, v_postid, 'transfer', '2021-01-02');

  SELECT office_id INTO v_office FROM hr.employee_postings
   WHERE employee_id = v_emp AND effective_from <= date '2020-06-01'
     AND (effective_to IS NULL OR date '2020-06-01' < effective_to);
  IF v_office IS DISTINCT FROM v_br1 THEN
    RAISE EXCEPTION 't38_history failed: posting on 2020-06-01 is not branch 1';
  END IF;
  SELECT office_id INTO v_office FROM hr.employee_postings
   WHERE employee_id = v_emp AND effective_from <= current_date
     AND (effective_to IS NULL OR current_date < effective_to);
  IF v_office IS DISTINCT FROM v_br2 THEN
    RAISE EXCEPTION 't38_history failed: posting today is not branch 2';
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't38_history failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't38_history failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t38_history
