-- t204_list_views: five test employees in two divisions (division 1: zone 1 with
-- branches 1 and 2; division 2: zone 2 with branch 3):
--   T204-1  branch 1  male    A+  employed
--   T204-2  branch 1  female  B+  employed
--   T204-3  branch 2  male    A+  employed
--   T204-4  branch 3  female  O+  employed
--   T204-5  branch 3  male    A+  suspended
-- hr.v_employee_lists, restricted to these five, gives: male 3 / female 2; A+ 3, B+ 1,
-- O+ 1; employed 4, suspended 1; division 1: 3, division 2: 2; branch 1: 2, branch 2: 1,
-- branch 3: 2.
-- Employee list as on a date uses history: T204-6 was at branch 1 until 2026-06-01 and at
-- branch 3 from that day; hr.employee_list_as_on('2026-05-31') shows branch 1 and
-- ('2026-06-02') shows branch 3.
-- Needs migration 023.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't204_list_views';

DO $$
DECLARE
  v_sa      uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div1    uuid;
  v_div2    uuid;
  v_zone1   uuid;
  v_zone2   uuid;
  v_br1     uuid;
  v_br2     uuid;
  v_br3     uuid;
  v_id      uuid;
  v_e6      uuid;
  v_officer uuid;
  v_post    uuid;
  v_office  text;
  v_got     integer;
  r         record;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't204_list_views failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T204-HO', 'T204 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T204-DV1', 'T204 Division 1', 'division', v_ho, v_dist) RETURNING id INTO v_div1;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T204-DV2', 'T204 Division 2', 'division', v_ho, v_dist) RETURNING id INTO v_div2;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T204-Z1', 'T204 Zone 1', 'zone', v_div1, v_dist) RETURNING id INTO v_zone1;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T204-Z2', 'T204 Zone 2', 'zone', v_div2, v_dist) RETURNING id INTO v_zone2;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T204-B1', 'T204 Branch 1', 'branch', v_zone1, v_dist) RETURNING id INTO v_br1;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T204-B2', 'T204 Branch 2', 'branch', v_zone1, v_dist) RETURNING id INTO v_br2;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T204-B3', 'T204 Branch 3', 'branch', v_zone2, v_dist) RETURNING id INTO v_br3;

  SELECT id INTO v_officer FROM hr.designations WHERE desig_code = 'officer';
  SELECT id INTO v_post    FROM hr.posts WHERE post_code = 'second_officer';

  FOR r IN SELECT * FROM (VALUES
             ('T204-1', v_br1, 'male',   'A+', 'employed',  1),
             ('T204-2', v_br1, 'female', 'B+', 'employed',  2),
             ('T204-3', v_br2, 'male',   'A+', 'employed',  3),
             ('T204-4', v_br3, 'female', 'O+', 'employed',  4),
             ('T204-5', v_br3, 'male',   'A+', 'suspended', 5)) AS t (no, br, gender, blood, status, n)
           ORDER BY n
  LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender, blood_group,
                              joining_date, appointed_office_id)
    VALUES (r.no, '204' || r.n, '1985-01-01', 'ssc', r.gender, r.blood, '2012-01-01', r.br) RETURNING id INTO v_id;
    INSERT INTO hr.employee_names (employee_id, name_en, father_name_en, mother_name_en, effective_from)
    VALUES (v_id, 'T204 Employee ' || r.n, 'T204 Father', 'T204 Mother', '2012-01-01');
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    VALUES (v_id, r.br, v_officer, v_post, 'appointment', '2012-01-01');
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '2012-01-01' FROM hr.employment_statuses s WHERE s.status_code = r.status;
  END LOOP;

  -- Counts per grouping column.
  FOR r IN SELECT * FROM (VALUES
             ('gender',    'male',            3),
             ('gender',    'female',          2),
             ('blood',     'A+',              3),
             ('blood',     'B+',              1),
             ('blood',     'O+',              1),
             ('status',    'employed',        4),
             ('status',    'suspended',       1),
             ('division',  'T204 Division 1', 3),
             ('division',  'T204 Division 2', 2),
             ('branch',    'T204 Branch 1',   2),
             ('branch',    'T204 Branch 2',   1),
             ('branch',    'T204 Branch 3',   2)) AS t (grp, val, expected)
  LOOP
    SELECT count(*) INTO v_got
      FROM hr.v_employee_lists l
     WHERE l.employee_no IN ('T204-1', 'T204-2', 'T204-3', 'T204-4', 'T204-5')
       AND CASE r.grp WHEN 'gender'   THEN l.gender
                      WHEN 'blood'    THEN l.blood_group
                      WHEN 'status'   THEN l.status_code
                      WHEN 'division' THEN l.division_name_en
                      ELSE l.branch_name_en END = r.val;
    IF v_got <> r.expected THEN
      RAISE EXCEPTION 't204_list_views failed: % = % lists % employee(s), expected %', r.grp, r.val, v_got, r.expected;
    END IF;
  END LOOP;

  -- History: T204-6 at branch 1 until 2026-06-01, then branch 3.
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T204-6', '2046', '1985-01-01', 'ssc', 'male', '2012-01-01', v_br1) RETURNING id INTO v_e6;
  INSERT INTO hr.employee_names (employee_id, name_en, father_name_en, mother_name_en, effective_from)
  VALUES (v_e6, 'T204 Employee 6', 'T204 Father', 'T204 Mother', '2012-01-01');
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from, effective_to)
  VALUES (v_e6, v_br1, v_officer, v_post, 'appointment', '2012-01-01', '2026-06-01');
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  VALUES (v_e6, v_br3, v_officer, v_post, 'correction', '2026-06-01');
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_e6, s.id, '2012-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  SELECT a.office_name_en INTO v_office FROM hr.employee_list_as_on('2026-05-31') a WHERE a.employee_id = v_e6;
  IF v_office IS DISTINCT FROM 'T204 Branch 1' THEN
    RAISE EXCEPTION 't204_list_views failed: on 2026-05-31 T204-6 is listed at %, expected T204 Branch 1', v_office;
  END IF;
  SELECT a.office_name_en INTO v_office FROM hr.employee_list_as_on('2026-06-02') a WHERE a.employee_id = v_e6;
  IF v_office IS DISTINCT FROM 'T204 Branch 3' THEN
    RAISE EXCEPTION 't204_list_views failed: on 2026-06-02 T204-6 is listed at %, expected T204 Branch 3', v_office;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't204_list_views failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't204_list_views failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t204_list_views
