-- t39_current_cache: a posting from today sets current office, designation and post;
-- a future-dated posting does not, until refresh_employee_current is called with
-- p_as_of = that date; a 'manager' post at a zone fails (check_violation 23514).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't39_current_cache';

DO $$
DECLARE
  v_sa      uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_zone    uuid;
  v_br1     uuid;
  v_br2     uuid;
  v_emp     uuid;
  v_emp2    uuid;
  v_post1   uuid;
  v_po      uuid;
  v_so      uuid;
  v_manager uuid;
  v_second  uuid;
  v_future  date := current_date + 30;
  v_e       hr.employees%ROWTYPE;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't39_current_cache failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T39-HO', 'T39 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T39-DV', 'T39 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T39-ZN', 'T39 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T39-BR1', 'T39 Branch 1', 'branch', v_zone, v_dist) RETURNING id INTO v_br1;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T39-BR2', 'T39 Branch 2', 'branch', v_zone, v_dist) RETURNING id INTO v_br2;

  SELECT id INTO v_po      FROM hr.designations WHERE desig_code = 'po';
  SELECT id INTO v_so      FROM hr.designations WHERE desig_code = 'so';
  SELECT id INTO v_manager FROM hr.posts WHERE post_code = 'manager';
  SELECT id INTO v_second  FROM hr.posts WHERE post_code = 'second_officer';

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T39-1', '3901', '1980-04-01', 'ssc', 'male', '2005-01-01', v_br1)
  RETURNING id INTO v_emp;

  -- Posting from today.
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  VALUES (v_emp, v_br1, v_po, v_manager, 'appointment', current_date)
  RETURNING id INTO v_post1;
  SELECT * INTO v_e FROM hr.employees WHERE id = v_emp;
  IF v_e.current_office_id IS DISTINCT FROM v_br1
     OR v_e.current_designation_id IS DISTINCT FROM v_po
     OR v_e.current_post_id IS DISTINCT FROM v_manager THEN
    RAISE EXCEPTION 't39_current_cache failed: a posting from today did not set current office, designation and post';
  END IF;

  -- Transfer from today + 30: close the first posting on that day, add the new one.
  UPDATE hr.employee_postings SET effective_to = v_future WHERE id = v_post1;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  VALUES (v_emp, v_br2, v_so, v_second, 'transfer', v_future);
  SELECT * INTO v_e FROM hr.employees WHERE id = v_emp;
  IF v_e.current_office_id IS DISTINCT FROM v_br1 THEN
    RAISE EXCEPTION 't39_current_cache failed: a future-dated posting changed current_office_id early';
  END IF;

  PERFORM hr.refresh_employee_current(v_future, v_emp);
  SELECT * INTO v_e FROM hr.employees WHERE id = v_emp;
  IF v_e.current_office_id IS DISTINCT FROM v_br2
     OR v_e.current_designation_id IS DISTINCT FROM v_so
     OR v_e.current_post_id IS DISTINCT FROM v_second THEN
    RAISE EXCEPTION 't39_current_cache failed: refresh_employee_current(%) did not move current_* to the transfer', v_future;
  END IF;

  -- 'manager' at a zone.
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T39-2', '3902', '1982-06-01', 'ssc', 'female', '2008-01-01', v_zone)
  RETURNING id INTO v_emp2;
  v_state := NULL;
  BEGIN
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    VALUES (v_emp2, v_zone, v_po, v_manager, 'appointment', '2008-01-01');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't39_current_cache failed: a manager post at a zone was accepted';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't39_current_cache failed: manager at a zone expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't39_current_cache failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't39_current_cache failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t39_current_cache
