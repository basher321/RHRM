-- t44_user_link: linking two users to the same employee fails (unique_violation 23505);
-- the FK from app_users.employee_id rejects an unknown id (foreign_key_violation 23503).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't44_user_link';

DO $$
DECLARE
  v_sa    uuid;
  v_dist  uuid;
  v_ho    uuid;
  v_div   uuid;
  v_emp   uuid;
  v_u1    uuid;
  v_u2    uuid;
  v_state text;
  v_msg   text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't44_user_link failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T44-HO', 'T44 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T44-DV', 'T44 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T44-1', '4401', '1987-01-01', 'ssc', 'male', '2012-01-01', v_div) RETURNING id INTO v_emp;

  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t44_user_1', 'T44 User 1', '$argon2id$t44') RETURNING id INTO v_u1;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t44_user_2', 'T44 User 2', '$argon2id$t44') RETURNING id INTO v_u2;

  UPDATE hr.app_users SET employee_id = v_emp WHERE id = v_u1;

  -- Second user linked to the same employee.
  v_state := NULL;
  BEGIN
    UPDATE hr.app_users SET employee_id = v_emp WHERE id = v_u2;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't44_user_link failed: two users were linked to the same employee';
  ELSIF v_state <> '23505' THEN
    RAISE EXCEPTION 't44_user_link failed: second link expected unique_violation (23505), got %: %', v_state, v_msg;
  END IF;

  -- Unknown employee id.
  v_state := NULL;
  BEGIN
    UPDATE hr.app_users SET employee_id = gen_random_uuid() WHERE id = v_u2;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't44_user_link failed: an unknown employee_id was accepted';
  ELSIF v_state <> '23503' THEN
    RAISE EXCEPTION 't44_user_link failed: unknown employee_id expected foreign_key_violation (23503), got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't44_user_link failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't44_user_link failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t44_user_link
