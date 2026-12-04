-- t224_self_punch: an employee with a mobile_gps ID punches inside the office radius
-- (valid); another punches outside it (invalid with a reason); without an ID it fails;
-- two punches within a minute fail; a computer_login punch is valid.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't224_self_punch';

DO $$
DECLARE
  v_sa     uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_branch uuid;
  v_emp    uuid;
  v_user   uuid;
  v_ok     boolean;
  v_reason text;
  v_state  text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id, latitude_e6, longitude_e6)
  VALUES ('T224-DV', 'T224 Division', 'division', v_ho, v_dist, 24374000, 88600000) RETURNING id INTO v_branch;
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender, joining_date,
                            appointed_office_id)
  VALUES ('T224-1', '2241', '1990-01-01', 'ssc', 'male', '2020-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2020-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'desk_officer';
  INSERT INTO hr.app_users (username, display_name, password_hash, employee_id)
  VALUES ('t224_user', 'T224 User', '$argon2id$t224', v_emp) RETURNING id INTO v_user;

  -- No ID registered yet.
  PERFORM set_config('app.user_id', v_user::text, true);
  v_state := NULL;
  BEGIN
    PERFORM * FROM hr.self_punch('mobile_gps', 24374000, 88600000, 10);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
  END;
  IF v_state IS DISTINCT FROM '23514' THEN
    RAISE EXCEPTION 't224_self_punch failed: a punch without an ID gave %', coalesce(v_state, 'success');
  END IF;

  PERFORM set_config('app.user_id', v_sa::text, true);
  INSERT INTO hr.employee_device_ids (employee_id, device_kind, enrol_id, valid_from)
  VALUES (v_emp, 'mobile_gps', 'T224-GPS', current_date - 1);

  PERFORM set_config('app.user_id', v_user::text, true);
  SELECT s.is_valid, s.invalid_reason INTO v_ok, v_reason FROM hr.self_punch('mobile_gps', 24374100, 88600100, 10) s;
  IF NOT v_ok THEN
    RAISE EXCEPTION 't224_self_punch failed: a punch inside the radius was invalid (%)', v_reason;
  END IF;

  v_state := NULL;
  BEGIN
    PERFORM * FROM hr.self_punch('mobile_gps', 24374100, 88600100, 10);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
  END;
  IF v_state IS DISTINCT FROM '23514' THEN
    RAISE EXCEPTION 't224_self_punch failed: a second punch within a minute gave %', coalesce(v_state, 'success');
  END IF;

  -- A second employee punches outside the radius: stored as invalid with the reason.
  PERFORM set_config('app.user_id', v_sa::text, true);
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender, joining_date,
                            appointed_office_id)
  VALUES ('T224-2', '2242', '1990-01-01', 'ssc', 'male', '2020-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2020-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'desk_officer';
  INSERT INTO hr.employee_device_ids (employee_id, device_kind, enrol_id, valid_from)
  VALUES (v_emp, 'mobile_gps', 'T224-GPS-2', current_date - 1),
         (v_emp, 'computer_login', 'T224-PC-2', current_date - 1);
  INSERT INTO hr.app_users (username, display_name, password_hash, employee_id)
  VALUES ('t224_user2', 'T224 User 2', '$argon2id$t224', v_emp) RETURNING id INTO v_user;
  PERFORM set_config('app.user_id', v_user::text, true);
  SELECT s.is_valid, s.invalid_reason INTO v_ok, v_reason FROM hr.self_punch('mobile_gps', 23000000, 90000000, 10) s;
  IF v_ok OR v_reason IS DISTINCT FROM 'outside office radius' THEN
    RAISE EXCEPTION 't224_self_punch failed: a far punch gave valid=% reason=%', v_ok, v_reason;
  END IF;
  SELECT s.is_valid INTO v_ok FROM hr.self_punch('computer_login', NULL, NULL, NULL) s;
  IF NOT v_ok THEN
    RAISE EXCEPTION 't224_self_punch failed: a computer_login punch was invalid';
  END IF;
  RAISE NOTICE 't224_self_punch passed';
END
$$;

ROLLBACK;
