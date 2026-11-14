-- t35_employee_rules: a valid employee inserts; DOB after joining fails; age 17 at
-- joining fails; blood group 'C+' fails (all check_violation 23514).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't35_employee_rules';

DO $$
DECLARE
  v_sa     uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_emp    uuid;
  v_state  text;
  v_msg    text;
  v_con    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't35_employee_rules failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T35-HO', 'T35 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T35-DV', 'T35 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;

  -- Valid employee.
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T35-OK', '3501', '1990-01-01', 'ssc', 'male', '2015-01-01', v_div)
  RETURNING id INTO v_emp;
  IF v_emp IS NULL THEN
    RAISE EXCEPTION 't35_employee_rules failed: a valid employee was not inserted';
  END IF;

  -- DOB after joining.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T35-DOB', '3501', '2016-01-01', 'ssc', 'male', '2015-01-01', v_div);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't35_employee_rules failed: DOB after joining was accepted';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't35_employee_rules failed: DOB after joining expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;

  -- Age 17 at joining.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T35-AGE', '3501', '1998-01-01', 'ssc', 'female', '2015-06-01', v_div);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_con = CONSTRAINT_NAME;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't35_employee_rules failed: an employee aged 17 at joining was accepted';
  ELSIF v_state <> '23514' OR v_con IS DISTINCT FROM 'employees_min_age_at_joining_ck' THEN
    RAISE EXCEPTION 't35_employee_rules failed: age 17 expected 23514 from employees_min_age_at_joining_ck, got % (%): %', v_state, v_con, v_msg;
  END IF;

  -- Blood group C+.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              blood_group, joining_date, appointed_office_id)
    VALUES ('T35-BLOOD', '3501', '1990-01-01', 'ssc', 'male', 'C+', '2015-01-01', v_div);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't35_employee_rules failed: blood group C+ was accepted';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't35_employee_rules failed: blood group C+ expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't35_employee_rules failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't35_employee_rules failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t35_employee_rules
