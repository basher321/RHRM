-- t225_link: hr.link_unmatched_punches fills employee_id for the matching unmatched punches
-- only and changes nothing else; rakub_app still cannot UPDATE a punch directly.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't225_link';

DO $$
DECLARE
  v_sa     uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_branch uuid;
  v_emp    uuid;
  v_n      integer;
  v_other  integer;
  v_state  text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T225-DV', 'T225 Division', 'division', v_ho, v_dist) RETURNING id INTO v_branch;
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender, joining_date,
                            appointed_office_id)
  VALUES ('T225-1', '2251', '1990-01-01', 'ssc', 'male', '2020-01-01', v_branch) RETURNING id INTO v_emp;

  PERFORM hr.import_punches('t225', NULL, jsonb_build_array(
    jsonb_build_object('device_kind', 'biometric', 'enrol_id', 'T225-ENR', 'punched_at', '2026-11-10 09:00+06'),
    jsonb_build_object('device_kind', 'biometric', 'enrol_id', 'T225-ENR', 'punched_at', '2026-11-10 17:00+06'),
    jsonb_build_object('device_kind', 'biometric', 'enrol_id', 'T225-OTHER', 'punched_at', '2026-11-10 09:00+06')));

  INSERT INTO hr.employee_device_ids (employee_id, device_kind, enrol_id, valid_from)
  VALUES (v_emp, 'biometric', 'T225-ENR', '2026-01-01');
  v_n := hr.link_unmatched_punches('biometric', 'T225-ENR');
  IF v_n <> 2 THEN
    RAISE EXCEPTION 't225_link failed: linked % punches, expected 2', v_n;
  END IF;
  SELECT count(*) INTO v_other FROM hr.attendance_punches WHERE enrol_id = 'T225-OTHER' AND employee_id IS NULL;
  IF v_other <> 1 THEN
    RAISE EXCEPTION 't225_link failed: an unrelated punch changed';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.attendance_punches WHERE enrol_id = 'T225-ENR' AND employee_id = v_emp
                  AND punched_at = '2026-11-10 09:00+06') THEN
    RAISE EXCEPTION 't225_link failed: punch time or employee wrong after linking';
  END IF;

  v_state := NULL;
  BEGIN
    UPDATE hr.attendance_punches SET punched_at = punched_at + interval '1 hour' WHERE enrol_id = 'T225-ENR';
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
  END;
  IF v_state IS DISTINCT FROM '42501' THEN
    RAISE EXCEPTION 't225_link failed: a direct punch UPDATE gave %', coalesce(v_state, 'success');
  END IF;
  RAISE NOTICE 't225_link passed';
END
$$;

ROLLBACK;
