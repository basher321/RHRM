-- t36_file_no: personal_file_no is built as 'YYYY-YYYY-PPPP-NNNN' (DOB year, joining
-- year, file_post_code, running number) and the running number rises by 1 for the
-- next employee.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't36_file_no';

DO $$
DECLARE
  v_sa    uuid;
  v_dist  uuid;
  v_ho    uuid;
  v_div   uuid;
  v_f1    text;
  v_f2    text;
  v_state text;
  v_msg   text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't36_file_no failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T36-HO', 'T36 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T36-DV', 'T36 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T36-1', '3601', '1985-05-10', 'ssc', 'male', '2010-03-01', v_div)
  RETURNING personal_file_no INTO v_f1;
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T36-2', '3602', '1991-08-20', 'nid', 'female', '2016-07-01', v_div)
  RETURNING personal_file_no INTO v_f2;

  IF v_f1 !~ '^[0-9]{4}-[0-9]{4}-[0-9]{4}-[0-9]{4}$' THEN
    RAISE EXCEPTION 't36_file_no failed: personal_file_no % does not look like YYYY-YYYY-PPPP-NNNN', v_f1;
  END IF;
  IF split_part(v_f1, '-', 1) <> '1985' OR split_part(v_f1, '-', 2) <> '2010'
     OR split_part(v_f1, '-', 3) <> '3601' THEN
    RAISE EXCEPTION 't36_file_no failed: personal_file_no % should start 1985-2010-3601', v_f1;
  END IF;
  IF split_part(v_f2, '-', 1) <> '1991' OR split_part(v_f2, '-', 2) <> '2016'
     OR split_part(v_f2, '-', 3) <> '3602' THEN
    RAISE EXCEPTION 't36_file_no failed: personal_file_no % should start 1991-2016-3602', v_f2;
  END IF;
  IF split_part(v_f2, '-', 4) <> lpad(((split_part(v_f1, '-', 4)::int + 1) % 10000)::text, 4, '0') THEN
    RAISE EXCEPTION 't36_file_no failed: running number went from % to %, expected +1',
      split_part(v_f1, '-', 4), split_part(v_f2, '-', 4);
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't36_file_no failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't36_file_no failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t36_file_no
