-- t109_day_rules: on Tuesday 2026-11-10 with shift 'general' (09:00-17:00, grace 15/0):
--   09:10-17:05 present (late 0); 09:20-17:00 late 20; 09:00-16:30 early exit 30;
--   09:00-17:20 overtime 0; 09:00-18:00 overtime 60; a single 09:00 punch missing_out
--   (worked 0, present); 09:00-12:00 half_day.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't109_day_rules';

DO $$
DECLARE
  v_sa     uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone   uuid;
  v_branch uuid;
  v_id     uuid;
  v_emp    uuid[] := '{}';
  v_rows   jsonb := '[]';
  v_n      int;
  v_day    hr.attendance_days%ROWTYPE;
  r        record;
  i        int;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't109_day_rules failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T109-HO', 'T109 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T109-DV', 'T109 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T109-ZN', 'T109 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T109-BR', 'T109 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- Seven employees, each with a biometric enrol ID and that day's punches.
  FOR r IN
    SELECT * FROM (VALUES
      (1, '2026-11-10 09:10+06', '2026-11-10 17:05+06'),
      (2, '2026-11-10 09:20+06', '2026-11-10 17:00+06'),
      (3, '2026-11-10 09:00+06', '2026-11-10 16:30+06'),
      (4, '2026-11-10 09:00+06', '2026-11-10 17:20+06'),
      (5, '2026-11-10 09:00+06', '2026-11-10 18:00+06'),
      (6, '2026-11-10 09:00+06', NULL),
      (7, '2026-11-10 09:00+06', '2026-11-10 12:00+06')
    ) AS t (n, p_in, p_out)
    ORDER BY n
  LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T109-' || r.n, '109' || r.n, '1990-01-01', 'ssc', 'male', '2020-01-01', v_branch) RETURNING id INTO v_id;
    v_emp := v_emp || v_id;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, v_branch, d.id, p.id, 'appointment', '2020-01-01'
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '2020-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
    INSERT INTO hr.employee_device_ids (employee_id, device_kind, enrol_id, valid_from)
    VALUES (v_id, 'biometric', 'T109-ENR-' || r.n, '2026-01-01');
    v_rows := v_rows || jsonb_build_object('device_kind', 'biometric', 'enrol_id', 'T109-ENR-' || r.n,
                                           'punched_at', r.p_in);
    IF r.p_out IS NOT NULL THEN
      v_rows := v_rows || jsonb_build_object('device_kind', 'biometric', 'enrol_id', 'T109-ENR-' || r.n,
                                             'punched_at', r.p_out);
    END IF;
  END LOOP;
  PERFORM hr.import_punches('t109', NULL, v_rows);

  v_n := hr.process_attendance('2026-11-10', v_branch);
  IF v_n <> 7 THEN
    RAISE EXCEPTION 't109_day_rules failed: process_attendance wrote % rows, expected 7', v_n;
  END IF;

  -- Expected: status, late, early, overtime, worked, missing_out.
  FOR r IN
    SELECT * FROM (VALUES
      (1, 'present',  0,  0,  0, 475, false),
      (2, 'late',    20,  0,  0, 460, false),
      (3, 'present',  0, 30,  0, 450, false),
      (4, 'present',  0,  0,  0, 500, false),
      (5, 'present',  0,  0, 60, 540, false),
      (6, 'present',  0,  0,  0,   0, true),
      (7, 'half_day', 0, 300, 0, 180, false)
    ) AS t (n, st, late, early, ot, worked, missing)
    ORDER BY n
  LOOP
    SELECT * INTO v_day FROM hr.attendance_days WHERE employee_id = v_emp[r.n] AND att_date = '2026-11-10';
    IF v_day.day_status IS DISTINCT FROM r.st OR v_day.late_minutes IS DISTINCT FROM r.late
       OR v_day.early_exit_minutes IS DISTINCT FROM r.early OR v_day.overtime_minutes IS DISTINCT FROM r.ot
       OR v_day.worked_minutes IS DISTINCT FROM r.worked OR v_day.missing_out IS DISTINCT FROM r.missing THEN
      RAISE EXCEPTION 't109_day_rules failed: employee % got status % late % early % overtime % worked % missing_out %, expected % % % % % %',
        r.n, v_day.day_status, v_day.late_minutes, v_day.early_exit_minutes, v_day.overtime_minutes,
        v_day.worked_minutes, v_day.missing_out, r.st, r.late, r.early, r.ot, r.worked, r.missing;
    END IF;
  END LOOP;

  -- The single punch: first_in 09:00 local, no last_out.
  SELECT * INTO v_day FROM hr.attendance_days WHERE employee_id = v_emp[6] AND att_date = '2026-11-10';
  IF (v_day.first_in AT TIME ZONE 'Asia/Dhaka')::time IS DISTINCT FROM time '09:00' OR v_day.last_out IS NOT NULL THEN
    RAISE EXCEPTION 't109_day_rules failed: single punch has first_in % and last_out %, expected 09:00 and none',
      v_day.first_in, v_day.last_out;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't109_day_rules failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't109_day_rules failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t109_day_rules
