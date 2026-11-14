-- t37_prl_dates: DOB 1972-02-14 gives prl_start_date 2031-02-14 and retirement_date
-- 2032-02-13 (retirement_age_years 59, prl_months 12); changing the DOB to 1973-03-01
-- recalculates both (2032-03-01 and 2033-02-28).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't37_prl_dates';

DO $$
DECLARE
  v_sa    uuid;
  v_dist  uuid;
  v_ho    uuid;
  v_div   uuid;
  v_emp   uuid;
  v_prl   date;
  v_ret   date;
  v_state text;
  v_msg   text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't37_prl_dates failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T37-HO', 'T37 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T37-DV', 'T37 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T37-1', '3701', '1972-02-14', 'ssc', 'male', '1995-03-01', v_div)
  RETURNING id, prl_start_date, retirement_date INTO v_emp, v_prl, v_ret;
  IF v_prl IS DISTINCT FROM date '2031-02-14' OR v_ret IS DISTINCT FROM date '2032-02-13' THEN
    RAISE EXCEPTION 't37_prl_dates failed: DOB 1972-02-14 gave PRL % and retirement %, expected 2031-02-14 and 2032-02-13', v_prl, v_ret;
  END IF;

  UPDATE hr.employees SET date_of_birth = '1973-03-01' WHERE id = v_emp
  RETURNING prl_start_date, retirement_date INTO v_prl, v_ret;
  IF v_prl IS DISTINCT FROM date '2032-03-01' OR v_ret IS DISTINCT FROM date '2033-02-28' THEN
    RAISE EXCEPTION 't37_prl_dates failed: DOB 1973-03-01 gave PRL % and retirement %, expected 2032-03-01 and 2033-02-28', v_prl, v_ret;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't37_prl_dates failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't37_prl_dates failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t37_prl_dates
