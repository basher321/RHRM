-- t48_diploma: a duplicate JAIBB part_1 fails (unique_violation 23505); passed_month
-- not on the 1st fails (23514); exam 'other' without a name fails (23514).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't48_diploma';

DO $$
DECLARE
  v_sa    uuid;
  v_dist  uuid;
  v_ho    uuid;
  v_div   uuid;
  v_emp   uuid;
  v_state text;
  v_msg   text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't48_diploma failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T48-HO', 'T48 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T48-DV', 'T48 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T48-1', '4801', '1980-01-01', 'ssc', 'male', '2001-01-01', v_div) RETURNING id INTO v_emp;

  INSERT INTO hr.employee_banking_diplomas (employee_id, exam, part, passed_month)
  VALUES (v_emp, 'jaibb', 'part_1', '2003-06-01');

  -- Duplicate JAIBB part 1.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.employee_banking_diplomas (employee_id, exam, part, passed_month)
    VALUES (v_emp, 'jaibb', 'part_1', '2004-06-01');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't48_diploma failed: a duplicate JAIBB part_1 was accepted';
  ELSIF v_state <> '23505' THEN
    RAISE EXCEPTION 't48_diploma failed: duplicate JAIBB part_1 expected unique_violation (23505), got %: %', v_state, v_msg;
  END IF;

  -- passed_month not on the 1st.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.employee_banking_diplomas (employee_id, exam, part, passed_month)
    VALUES (v_emp, 'daibb', 'part_1', '2003-06-15');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't48_diploma failed: passed_month 2003-06-15 was accepted';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't48_diploma failed: passed_month not on the 1st expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;

  -- exam 'other' without a name.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.employee_banking_diplomas (employee_id, exam, part, passed_month)
    VALUES (v_emp, 'other', 'full', '2005-01-01');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't48_diploma failed: exam other without a name was accepted';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't48_diploma failed: exam other without a name expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't48_diploma failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't48_diploma failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t48_diploma
