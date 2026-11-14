-- t46_education: a valid SSC (GPA 500/500) and a Masters (no board) insert; GPA 550/500
-- fails; SSC without a board fails; a passing year in the future fails (all
-- check_violation 23514).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't46_education';

DO $$
DECLARE
  v_sa      uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_emp     uuid;
  v_ssc     uuid;
  v_hsc     uuid;
  v_msc     uuid;
  v_hons    uuid;
  v_dhaka   uuid;
  v_case    record;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't46_education failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_ssc   FROM hr.exam_levels WHERE level_code = 'ssc';
  SELECT id INTO v_hsc   FROM hr.exam_levels WHERE level_code = 'hsc';
  SELECT id INTO v_msc   FROM hr.exam_levels WHERE level_code = 'masters';
  SELECT id INTO v_hons  FROM hr.exam_levels WHERE level_code = 'bachelor_hons';
  SELECT id INTO v_dhaka FROM hr.education_boards WHERE board_code = 'dhaka';
  IF v_ssc IS NULL OR v_dhaka IS NULL THEN
    RAISE EXCEPTION 't46_education failed: exam levels or boards not found (run migrate.ps1 -Seed)';
  END IF;

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T46-HO', 'T46 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T46-DV', 'T46 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T46-1', '4601', '1990-01-01', 'ssc', 'male', '2015-01-01', v_div)
  RETURNING id INTO v_emp;

  -- Valid SSC with GPA 5.00 of 5 and a board.
  INSERT INTO hr.employee_education (employee_id, exam_level_id, exam_name, institution, board_id,
                                     passing_year, result_type, gpa_x100, gpa_scale_x100)
  VALUES (v_emp, v_ssc, 'SSC', 'T46 High School', v_dhaka, 2006, 'gpa', 500, 500);

  -- Valid Masters without a board.
  INSERT INTO hr.employee_education (employee_id, exam_level_id, exam_name, institution,
                                     university_name, passing_year, result_type, result_text)
  VALUES (v_emp, v_msc, 'M.Sc.', 'T46 University', 'T46 University', 2013, 'class', '1st Class');

  -- Rejected rows.
  FOR v_case IN
    SELECT * FROM (VALUES
      ('GPA 550 of 500',        v_hsc,  'HSC',              v_dhaka, 2008::int,
       'gpa',   NULL::text,  550, 500),
      ('SSC without a board',   v_ssc,  'SSC (Vocational)', NULL::uuid, 2006,
       'gpa',   NULL,        450, 500),
      ('passing year in future', v_hons, 'B.Sc. (Hons)',    NULL::uuid,
       extract(year FROM current_date)::int + 1,
       'class', '1st Class', NULL::int, NULL::int)
    ) AS c (label, level_id, exam_name, board_id, passing_year, result_type, result_text, gpa, scale)
  LOOP
    v_state := NULL;
    BEGIN
      INSERT INTO hr.employee_education (employee_id, exam_level_id, exam_name, institution, board_id,
                                         passing_year, result_type, result_text, gpa_x100, gpa_scale_x100)
      VALUES (v_emp, v_case.level_id, v_case.exam_name, 'T46 Institution', v_case.board_id,
              v_case.passing_year, v_case.result_type, v_case.result_text, v_case.gpa, v_case.scale);
    EXCEPTION WHEN OTHERS THEN
      GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
    END;
    IF v_state IS NULL THEN
      RAISE EXCEPTION 't46_education failed: % was accepted', v_case.label;
    ELSIF v_state <> '23514' THEN
      RAISE EXCEPTION 't46_education failed: % expected check_violation (23514), got %: %', v_case.label, v_state, v_msg;
    END IF;
  END LOOP;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't46_education failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't46_education failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t46_education
