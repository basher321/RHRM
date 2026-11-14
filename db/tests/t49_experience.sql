-- t49_experience: to_date before from_date fails (23514); to_date on the RAKUB joining
-- date fails (23514); duration_between('1996-04-01','1997-12-15') = '1 yr 8 mo'.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't49_experience';

DO $$
DECLARE
  v_sa    uuid;
  v_dist  uuid;
  v_ho    uuid;
  v_div   uuid;
  v_emp   uuid;
  v_text  text;
  v_state text;
  v_msg   text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't49_experience failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T49-HO', 'T49 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T49-DV', 'T49 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T49-1', '4901', '1985-01-01', 'ssc', 'female', '2015-01-01', v_div) RETURNING id INTO v_emp;

  -- to_date before from_date.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.employee_prior_experience (employee_id, organisation, from_date, to_date)
    VALUES (v_emp, 'T49 Organisation', '2010-05-01', '2010-01-01');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't49_experience failed: to_date before from_date was accepted';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't49_experience failed: to_date before from_date expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;

  -- to_date on the joining date.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.employee_prior_experience (employee_id, organisation, from_date, to_date)
    VALUES (v_emp, 'T49 Organisation', '2010-01-01', '2015-01-01');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't49_experience failed: experience ending on the joining date was accepted';
  ELSIF v_state <> '23514' OR position('joining date' IN v_msg) = 0 THEN
    RAISE EXCEPTION 't49_experience failed: experience ending on joining expected 23514 about the joining date, got %: %', v_state, v_msg;
  END IF;

  -- Duration text.
  v_text := hr.duration_between('1996-04-01', '1997-12-15');
  IF v_text IS DISTINCT FROM '1 yr 8 mo' THEN
    RAISE EXCEPTION 't49_experience failed: duration_between returned %, expected 1 yr 8 mo', v_text;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't49_experience failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't49_experience failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t49_experience
