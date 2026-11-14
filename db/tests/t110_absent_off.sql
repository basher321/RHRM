-- t110_absent_off: no punch on Tuesday 2026-11-10 -> absent; Friday 2026-11-13 ->
-- weekly_off; a branch holiday on Tuesday 2026-11-17 -> holiday; Friday with punches
-- 10:00-14:00 -> present, holiday_work, overtime 240; processing the three days again
-- writes 0 rows and leaves every row identical.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't110_absent_off';

DO $$
DECLARE
  v_sa      uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_zone    uuid;
  v_branch  uuid;
  v_idle    uuid;
  v_worker  uuid;
  v_id      uuid;
  v_n       int;
  v_status  text;
  v_day     hr.attendance_days%ROWTYPE;
  v_before  text;
  v_after   text;
  i         int;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't110_absent_off failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T110-HO', 'T110 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T110-DV', 'T110 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T110-ZN', 'T110 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T110-BR', 'T110 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- Employee 1 never punches; employee 2 works on Friday.
  FOR i IN 1..2 LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T110-' || i, '110' || i, '1990-01-01', 'ssc', 'male', '2020-01-01', v_branch) RETURNING id INTO v_id;
    IF i = 1 THEN v_idle := v_id; ELSE v_worker := v_id; END IF;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, v_branch, d.id, p.id, 'appointment', '2020-01-01'
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '2020-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
    INSERT INTO hr.employee_device_ids (employee_id, device_kind, enrol_id, valid_from)
    VALUES (v_id, 'biometric', 'T110-ENR-' || i, '2026-01-01');
  END LOOP;
  PERFORM hr.import_punches('t110', NULL, jsonb_build_array(
    jsonb_build_object('device_kind', 'biometric', 'enrol_id', 'T110-ENR-2', 'punched_at', '2026-11-13 10:00+06'),
    jsonb_build_object('device_kind', 'biometric', 'enrol_id', 'T110-ENR-2', 'punched_at', '2026-11-13 14:00+06')));
  INSERT INTO hr.holidays (holiday_date, name_en, holiday_kind, office_id)
  VALUES ('2026-11-17', 'T110 Branch Holiday', 'special', v_branch);

  PERFORM hr.process_attendance('2026-11-10', v_branch);
  PERFORM hr.process_attendance('2026-11-13', v_branch);
  PERFORM hr.process_attendance('2026-11-17', v_branch);

  SELECT day_status INTO v_status FROM hr.attendance_days WHERE employee_id = v_idle AND att_date = '2026-11-10';
  IF v_status IS DISTINCT FROM 'absent' THEN
    RAISE EXCEPTION 't110_absent_off failed: no punch on Tuesday gave %, expected absent', v_status;
  END IF;
  SELECT day_status INTO v_status FROM hr.attendance_days WHERE employee_id = v_idle AND att_date = '2026-11-13';
  IF v_status IS DISTINCT FROM 'weekly_off' THEN
    RAISE EXCEPTION 't110_absent_off failed: Friday without punches gave %, expected weekly_off', v_status;
  END IF;
  SELECT day_status INTO v_status FROM hr.attendance_days WHERE employee_id = v_idle AND att_date = '2026-11-17';
  IF v_status IS DISTINCT FROM 'holiday' THEN
    RAISE EXCEPTION 't110_absent_off failed: the branch holiday gave %, expected holiday', v_status;
  END IF;

  SELECT * INTO v_day FROM hr.attendance_days WHERE employee_id = v_worker AND att_date = '2026-11-13';
  IF v_day.day_status IS DISTINCT FROM 'present' OR v_day.holiday_work IS DISTINCT FROM true
     OR v_day.overtime_minutes IS DISTINCT FROM 240 OR v_day.worked_minutes IS DISTINCT FROM 240 THEN
    RAISE EXCEPTION 't110_absent_off failed: Friday 10:00-14:00 gave status % holiday_work % overtime % worked %, expected present true 240 240',
      v_day.day_status, v_day.holiday_work, v_day.overtime_minutes, v_day.worked_minutes;
  END IF;

  -- Reprocessing writes nothing and changes nothing.
  SELECT string_agg(d::text, '|' ORDER BY d.employee_id, d.att_date) INTO v_before
    FROM hr.attendance_days d WHERE d.employee_id IN (v_idle, v_worker);
  v_n := hr.process_attendance('2026-11-10', v_branch)
       + hr.process_attendance('2026-11-13', v_branch)
       + hr.process_attendance('2026-11-17', v_branch);
  SELECT string_agg(d::text, '|' ORDER BY d.employee_id, d.att_date) INTO v_after
    FROM hr.attendance_days d WHERE d.employee_id IN (v_idle, v_worker);
  IF v_n <> 0 THEN
    RAISE EXCEPTION 't110_absent_off failed: reprocessing wrote % rows, expected 0', v_n;
  END IF;
  IF v_after IS DISTINCT FROM v_before THEN
    RAISE EXCEPTION 't110_absent_off failed: reprocessing changed the attendance rows';
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't110_absent_off failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't110_absent_off failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t110_absent_off
