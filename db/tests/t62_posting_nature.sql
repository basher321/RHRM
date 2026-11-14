-- t62_posting_nature: a posting's default nature is 'substantive'; current_charge
-- without charge_of_post_id fails (check_violation 23514); an officiating posting inserts.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't62_posting_nature';

DO $$
DECLARE
  v_sa     uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone   uuid;
  v_branch uuid;
  v_emp1   uuid;
  v_emp2   uuid;
  v_so     uuid;
  v_post   uuid;
  v_nature text;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't62_posting_nature failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T62-HO', 'T62 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T62-DV', 'T62 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T62-ZN', 'T62 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T62-BR', 'T62 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  SELECT id INTO v_so   FROM hr.designations WHERE desig_code = 'so';
  SELECT id INTO v_post FROM hr.posts WHERE post_code = 'second_officer';

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T62-1', '6201', '1985-01-01', 'ssc', 'male', '2010-01-01', v_branch) RETURNING id INTO v_emp1;
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T62-2', '6202', '1986-01-01', 'ssc', 'female', '2011-01-01', v_branch) RETURNING id INTO v_emp2;

  -- Default nature.
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  VALUES (v_emp1, v_branch, v_so, v_post, 'appointment', '2010-01-01')
  RETURNING appointment_nature INTO v_nature;
  IF v_nature IS DISTINCT FROM 'substantive' THEN
    RAISE EXCEPTION 't62_posting_nature failed: default appointment_nature is %, expected substantive', v_nature;
  END IF;

  -- current_charge without charge_of_post_id.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source,
                                      appointment_nature, effective_from)
    VALUES (v_emp2, v_branch, v_so, v_post, 'appointment', 'current_charge', '2011-01-01');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't62_posting_nature failed: current_charge without charge_of_post_id was accepted';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't62_posting_nature failed: current_charge without a post expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;

  -- Officiating posting.
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source,
                                    appointment_nature, effective_from)
  VALUES (v_emp2, v_branch, v_so, v_post, 'appointment', 'officiating', '2011-01-01')
  RETURNING appointment_nature INTO v_nature;
  IF v_nature IS DISTINCT FROM 'officiating' THEN
    RAISE EXCEPTION 't62_posting_nature failed: the officiating posting was not stored as officiating';
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't62_posting_nature failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't62_posting_nature failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t62_posting_nature
