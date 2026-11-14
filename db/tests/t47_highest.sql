-- t47_highest: highest_education returns the Masters row of an employee with SSC, HSC
-- and Masters; v_employee_highest_education shows 'GPA 5.00 of 5' for an employee whose
-- highest row is a GPA result.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't47_highest';

DO $$
DECLARE
  v_sa     uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_emp1   uuid;
  v_emp2   uuid;
  v_ssc    uuid;
  v_hsc    uuid;
  v_msc    uuid;
  v_dhaka  uuid;
  v_row    hr.employee_education%ROWTYPE;
  v_text   text;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't47_highest failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_ssc   FROM hr.exam_levels WHERE level_code = 'ssc';
  SELECT id INTO v_hsc   FROM hr.exam_levels WHERE level_code = 'hsc';
  SELECT id INTO v_msc   FROM hr.exam_levels WHERE level_code = 'masters';
  SELECT id INTO v_dhaka FROM hr.education_boards WHERE board_code = 'dhaka';
  IF v_ssc IS NULL OR v_dhaka IS NULL THEN
    RAISE EXCEPTION 't47_highest failed: exam levels or boards not found (run migrate.ps1 -Seed)';
  END IF;

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T47-HO', 'T47 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T47-DV', 'T47 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T47-1', '4701', '1990-01-01', 'ssc', 'female', '2015-01-01', v_div) RETURNING id INTO v_emp1;
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T47-2', '4702', '1995-01-01', 'ssc', 'male', '2020-01-01', v_div) RETURNING id INTO v_emp2;

  -- Employee 1: SSC, HSC and Masters (Masters inserted first, so order of insert does not matter).
  INSERT INTO hr.employee_education (employee_id, exam_level_id, exam_name, institution,
                                     passing_year, result_type, result_text)
  VALUES (v_emp1, v_msc, 'M.Sc.', 'T47 University', 2013, 'class', '1st Class');
  INSERT INTO hr.employee_education (employee_id, exam_level_id, exam_name, institution, board_id,
                                     passing_year, result_type, gpa_x100, gpa_scale_x100)
  VALUES (v_emp1, v_ssc, 'SSC', 'T47 High School', v_dhaka, 2006, 'gpa', 500, 500),
         (v_emp1, v_hsc, 'HSC', 'T47 College',     v_dhaka, 2008, 'gpa', 480, 500);

  -- Employee 2: only an SSC with GPA 5.00 of 5.
  INSERT INTO hr.employee_education (employee_id, exam_level_id, exam_name, institution, board_id,
                                     passing_year, result_type, gpa_x100, gpa_scale_x100)
  VALUES (v_emp2, v_ssc, 'SSC', 'T47 High School', v_dhaka, 2011, 'gpa', 500, 500);

  v_row := hr.highest_education(v_emp1);
  IF v_row.exam_level_id IS DISTINCT FROM v_msc OR v_row.exam_name IS DISTINCT FROM 'M.Sc.' THEN
    RAISE EXCEPTION 't47_highest failed: highest_education returned %, expected the Masters row', v_row.exam_name;
  END IF;

  SELECT result_display INTO v_text FROM hr.v_employee_highest_education WHERE employee_id = v_emp2;
  IF v_text IS DISTINCT FROM 'GPA 5.00 of 5' THEN
    RAISE EXCEPTION 't47_highest failed: the view shows %, expected GPA 5.00 of 5', v_text;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't47_highest failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't47_highest failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t47_highest
