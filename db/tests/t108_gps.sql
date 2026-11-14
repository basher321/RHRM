-- t108_gps: with the office at 24.374500 N, 88.604200 E (radius 300 m), a mobile GPS
-- punch 100 m north (+899 micro-degrees) is valid; one 500 m north (+4497) is invalid
-- with 'outside office radius'; a punch of an employee whose office has no coordinates
-- is invalid with 'no office location'.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't108_gps';

DO $$
DECLARE
  c_lat    constant integer := 24374500;
  c_lon    constant integer := 88604200;
  v_sa     uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone   uuid;
  v_br1    uuid;
  v_br2    uuid;
  v_e1     uuid;
  v_e2     uuid;
  v_import uuid;
  v_valid  boolean;
  v_reason text;
  i        int;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't108_gps failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T108-HO', 'T108 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T108-DV', 'T108 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T108-ZN', 'T108 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id, latitude_e6, longitude_e6)
  VALUES ('T108-B1', 'T108 Branch With Location', 'branch', v_zone, v_dist, c_lat, c_lon) RETURNING id INTO v_br1;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T108-B2', 'T108 Branch No Location', 'branch', v_zone, v_dist) RETURNING id INTO v_br2;

  -- Employee 1 at the branch with a location, employee 2 at the one without.
  FOR i IN 1..2 LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T108-' || i, '108' || i, '1990-01-01', 'ssc', 'male', '2020-01-01',
            CASE i WHEN 1 THEN v_br1 ELSE v_br2 END)
    RETURNING id INTO v_e2;
    IF i = 1 THEN v_e1 := v_e2; END IF;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_e2, CASE i WHEN 1 THEN v_br1 ELSE v_br2 END, d.id, p.id, 'appointment', '2020-01-01'
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_e2, s.id, '2020-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
    INSERT INTO hr.employee_device_ids (employee_id, device_kind, enrol_id, valid_from)
    VALUES (v_e2, 'mobile_gps', 'T108-GPS-' || i, '2026-01-01');
  END LOOP;

  v_import := hr.import_punches('t108', NULL, jsonb_build_array(
    jsonb_build_object('device_kind', 'mobile_gps', 'enrol_id', 'T108-GPS-1', 'punched_at', '2026-11-10 09:00+06',
                       'lat_e6', c_lat + 899,  'lon_e6', c_lon, 'accuracy_m', 10),
    jsonb_build_object('device_kind', 'mobile_gps', 'enrol_id', 'T108-GPS-1', 'punched_at', '2026-11-10 17:00+06',
                       'lat_e6', c_lat + 4497, 'lon_e6', c_lon, 'accuracy_m', 10),
    jsonb_build_object('device_kind', 'mobile_gps', 'enrol_id', 'T108-GPS-2', 'punched_at', '2026-11-10 09:00+06',
                       'lat_e6', c_lat, 'lon_e6', c_lon, 'accuracy_m', 10)));

  SELECT is_valid, invalid_reason INTO v_valid, v_reason FROM hr.attendance_punches
   WHERE import_id = v_import AND enrol_id = 'T108-GPS-1' AND punched_at = '2026-11-10 09:00+06';
  IF v_valid IS DISTINCT FROM true OR v_reason IS NOT NULL THEN
    RAISE EXCEPTION 't108_gps failed: the punch 100 m away is valid=% reason=%, expected valid', v_valid, v_reason;
  END IF;

  SELECT is_valid, invalid_reason INTO v_valid, v_reason FROM hr.attendance_punches
   WHERE import_id = v_import AND enrol_id = 'T108-GPS-1' AND punched_at = '2026-11-10 17:00+06';
  IF v_valid IS DISTINCT FROM false OR v_reason IS DISTINCT FROM 'outside office radius' THEN
    RAISE EXCEPTION 't108_gps failed: the punch 500 m away is valid=% reason=%, expected invalid ''outside office radius''',
      v_valid, v_reason;
  END IF;

  SELECT is_valid, invalid_reason INTO v_valid, v_reason FROM hr.attendance_punches
   WHERE import_id = v_import AND enrol_id = 'T108-GPS-2';
  IF v_valid IS DISTINCT FROM false OR v_reason IS DISTINCT FROM 'no office location' THEN
    RAISE EXCEPTION 't108_gps failed: the punch at an office without a location is valid=% reason=%, expected invalid ''no office location''',
      v_valid, v_reason;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't108_gps failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't108_gps failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t108_gps
